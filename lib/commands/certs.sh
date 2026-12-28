#!/usr/bin/env bash
# [개선 v4.1.0] 컨트롤플레인 노드의 kubeadm 인증서 만료일 조회 명령을 추가했다.
#   - 노드 캐시를 쓰지 않고 실행할 때마다 API에서 컨트롤플레인 노드를 찾는다
#   - 조회만 하며 인증서를 갱신하지 않는다
#   - 일부 노드라도 확인하지 못하면 정상으로 보고하지 않는다 (종료 코드 3)

show_certs_help() {
  printf '%s\n' 'Usage: k8s-do certs <cluster> [--node name|InternalIP|index]' \
    '       [--warn-days N] [--critical-days N] [-o|--format text|csv] [--report FILE]' \
    'Defaults: all control-plane nodes, WARN <=30 days, CRITICAL <=7 days, text.' \
    'Reads local kubeadm PKI via SSH and non-interactive sudo; no renewal.' \
    'Exit: 0 OK, 1 WARN, 2 CRITICAL/EXPIRED, 3 incomplete/error, 64 invalid usage.'
}

# kubeadm text output is supported across the target versions. Reject an
# unknown table or malformed row rather than reporting a false healthy result.
certs_parse() {
  local line name expiry epoch state delta days kst manager section="" seen_cert=0 seen_ca=0 count=0
  local row_re='^([[:alnum:]_.-]+)[[:space:]]+([A-Za-z]{3} +[0-9]{1,2}, +[0-9]{4} +[0-9]{2}:[0-9]{2} +UTC)[[:space:]]+.*[[:space:]](yes|no)[[:space:]]*$'
  while IFS= read -r line; do
    line=${line%$'\r'}
    case "$line" in
      'CERTIFICATE AUTHORITY'*'EXPIRES'*) section=ca; seen_ca=1; continue ;;
      'CERTIFICATE '*EXPIRES*) section=cert; seen_cert=1; continue ;;
    esac
    [[ -z "${line//[[:space:]]/}" || -z "$section" ]] && continue
    if [[ "$line" =~ ^!MISSING![[:space:]]+([[:alnum:]_.-]+)[[:space:]]*$ ]]; then
      certs_row "$1" "${BASH_REMATCH[1]}" "$section" "-" "-" MISSING "-" "Reported missing by kubeadm"
    elif [[ "$line" =~ $row_re ]]; then
      name=${BASH_REMATCH[1]} expiry=${BASH_REMATCH[2]} manager=${BASH_REMATCH[3]}
      epoch=$(LC_ALL=C date -u -d "$expiry" +%s) || return 1
      kst=$(TZ=Asia/Seoul date -d "@$epoch" '+%Y-%m-%d %H:%M KST') || return 1
      delta=$((epoch - certs_now))
      days=$((delta / 86400))
      state=OK
      if ((delta <= 0)); then state=EXPIRED
      elif ((delta <= critical * 86400)); then state=CRITICAL
      elif ((delta <= warn * 86400)); then state=WARN
      fi
      certs_row "$1" "$name" "$section" "$kst" "$days" "$state" "$manager" "-"
    else
      return 1
    fi
    ((count += 1))
  done
  ((seen_cert && seen_ca && count > 0))
}

# text와 CSV 출력을 한 곳에서 만든다. CSV는 필드 안의 큰따옴표를 이스케이프한다.
certs_row() {
  if [[ "$format" == csv ]]; then
    local field sep=""
    for field; do
      printf '%s"%s"' "$sep" "${field//\"/\"\"}"
      sep=,
    done
    printf '\n'
  else
    printf '%-30s %-26s %-6s %-21s %8s %-11s %-8s %s\n' "$@"
  fi
}

run_certs() {
  local cluster="" target="" warn=30 critical=7 format=text report="" value
  if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then show_certs_help; return 0; fi
  [[ ${1:-} && $1 != -* ]] || { show_certs_help >&2; return 64; }
  cluster=$1; shift
  while (($#)); do
    case "$1" in
      --help|-h) show_certs_help; return 0 ;;
      --node|--warn-days|--critical-days|--format|-o|--report)
        [[ ${2:-} && $2 != -* ]] || { log_error "$1 requires a value"; return 64; }
        value=$2
        case "$1" in
          --node) target=$value ;; --warn-days) warn=$value ;; --critical-days) critical=$value ;;
          --format|-o) format=$value ;; --report) report=$value ;;
        esac
        shift 2 ;;
      *) log_error "Unknown certs option: $1"; return 64 ;;
    esac
  done
  [[ "$warn" =~ ^(0|[1-9][0-9]{0,3})$ && "$critical" =~ ^(0|[1-9][0-9]{0,3})$ ]] &&
    ((critical <= warn)) && [[ "$format" == text || "$format" == csv ]] ||
    { log_error 'Use text/csv and 0 <= critical-days <= warn-days <= 9999'; return 64; }
  require_core_commands || return 3
  require_command timeout || return 3
  resolve_cluster_kubeconfig "$cluster" || return 3
  resolve_private_key || return 3
  ssh_base_args

  # [개선 v4.2.0] 번호는 다른 명령과 같이 마지막으로 본 노드 표를 기준으로 해석한다.
  if [[ "$target" =~ ^[1-9][0-9]{0,5}$ ]]; then
    value=$(node_name_from_index "$target")
    [[ -z "$value" ]] || target=$value
  fi

  local inventory node ip role index=0 found=0 selected=0 completed=0 certs_now
  local -a names=() ips=()
  inventory=$("$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" --request-timeout="$KUBECTL_REQUEST_TIMEOUT" get nodes \
    -o go-template='{{range .items}}{{.metadata.name}}{{"\t"}}{{ $ip := "-" }}{{range .status.addresses}}{{if and (eq .type "InternalIP") (eq $ip "-")}}{{ $ip = .address }}{{end}}{{end}}{{$ip}}{{"\t"}}{{range $k,$v := .metadata.labels}}{{if or (eq $k "node-role.kubernetes.io/control-plane") (eq $k "node-role.kubernetes.io/master")}}C{{end}}{{end}}{{"\n"}}{{end}}') || return 3
  while IFS=$'\t' read -r node ip role; do
    [[ -n "$node" ]] || continue
    ((index += 1))
    [[ -z "$target" || "$target" == "$node" || "$target" == "$ip" || "$target" == "$index" ]] || continue
    ((found += 1))
    [[ -n "$role" ]] || continue
    names+=("$node"); ips+=("$ip")
  done <<<"$inventory"
  if (("${#names[@]}" == 0 || (found > 1 && ${#target} > 0))); then
    log_error 'No unique matching control-plane node; check labels or use an exact node name'
    return 3
  fi

  certs_now=$(date +%s)
  local raw parsed rc=0 node_rc=0 remote_rc status
  local -a rows=()
  rows+=("$(certs_row NODE CERTIFICATE TYPE EXPIRES DAYS STATUS EXTERNAL DETAIL)")
  for index in "${!names[@]}"; do
    node=${names[index]} ip=${ips[index]}
    ((selected += 1))
    if [[ ! "$ip" =~ ^[0-9A-Fa-f:.]+$ || ( "$ip" != *.* && "$ip" != *:* ) ]]; then
      rows+=("$(certs_row "$node" - node - - UNCHECKED - 'No valid InternalIP')")
      rc=3; continue
    fi
    remote_rc=0
    # 응답 없는 노드 한 대가 전체 점검을 막지 않도록 노드마다 시간을 제한한다.
    raw=$(timeout 45s "$SSH_BIN" "${SSH_ARGS[@]}" -o BatchMode=yes \
      "${K8S_DO_USER}@${ip}" 'sudo -n env LC_ALL=C TZ=UTC kubeadm certs check-expiration') || remote_rc=$?
    if ((remote_rc)); then
      case "$remote_rc" in
        124) status="Timeout (45s)" ;; 255) status="SSH failed" ;;
        *) status="Remote sudo/kubeadm failed (exit $remote_rc); see stderr" ;;
      esac
      rows+=("$(certs_row "$node" - node - - UNCHECKED - "$status")")
      rc=3; continue
    fi
    if ! parsed=$(certs_parse "$node" <<<"$raw"); then
      rows+=("$(certs_row "$node" - node - - UNCHECKED - 'Unexpected kubeadm output')")
      rc=3; continue
    fi
    rows+=("$parsed")
    ((completed += 1))
    # Match the normalized status column only (never free-text details).
    if [[ "$format" == csv ]]; then
      node_rc=$(awk -F '","' '$6=="MISSING"{x=3} $6~/^(EXPIRED|CRITICAL)$/ && x<2{x=2} $6=="WARN" && x<1{x=1} END{print x+0}' <<<"$parsed")
    else
      node_rc=$(awk '$8=="MISSING"{x=3} $8~/^(EXPIRED|CRITICAL)$/ && x<2{x=2} $8=="WARN" && x<1{x=1} $6=="MISSING"{x=3} END{print x+0}' <<<"$parsed")
    fi
    if ((node_rc > rc)); then rc=$node_rc; fi
  done
  if [[ -n "$report" ]]; then
    # 보고서는 0600으로 만들고 기존 파일은 덮어쓰지 않는다.
    (umask 077; set -o noclobber; printf '%s\n' "${rows[@]}" >"$report") || { log_error "Cannot create report: $report"; return 3; }
  fi
  printf '%s\n' "${rows[@]}"
  log_info "Certificate collection: $completed/$selected nodes returned a parsed report; result=$rc"
  return "$rc"
}
