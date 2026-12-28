#!/usr/bin/env bash
# k8s-do 공통 런타임: 설정, 클러스터/노드 조회, SSH, egress-check.
#
# v3.2.5 이후 이 파일의 개선 순서
#   v3.2.6  명령별 도움말, check를 k8s-check에 위임, 위치 인자 SSH 제거,
#           egress-check 인터페이스 fallback, 보고서 watermark 기본 숨김
#   v4.0.0  bin/k8s-do 단일 스크립트에서 분리 (명령 분기는 lib/commands/dispatch.sh)
#   v4.1.0  설정/kubeconfig/개인키 기본 경로를 K8S_DO_DATA_DIR 하나로 통합
#   v4.2.0  노드 롤링 업데이트 후 새 노드를 자동으로 조회 (캐시는 자동완성 전용)

set -Eeuo pipefail

VERSION="4.2.0"
# [개선 v4.1.0] /etc/k8s-do와 자산 디렉터리로 나뉘어 있던 기본 경로를 한곳으로 모았다.
# 환경 변수 하나로 전체 위치를 옮길 수 있다.
K8S_DO_DATA_DIR="${K8S_DO_DATA_DIR:-/srv/k8s/file/k8s-do}"
CONFIG_FILE="${K8S_DO_CONFIG:-$K8S_DO_DATA_DIR/config.sh}"

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "[ERROR] Config file not found: $CONFIG_FILE" >&2
  echo "        Set K8S_DO_CONFIG to the correct config path." >&2
  exit 1
fi

# shellcheck disable=SC1090
source "$CONFIG_FILE"

: "${K8S_DO_USER:=vmware-system-user}"
: "${KUBECTL_BIN:=kubectl}"
: "${SSH_BIN:=ssh}"
# [개선 v3.2.6] check가 위임할 외부 점검 도구.
: "${K8S_CHECK_BIN:=k8s-check}"
: "${CLUSTER_DISCOVERY_MODE:=static}"
: "${SUPERVISOR_CLUSTER_RESOURCE:=clusters.cluster.x-k8s.io}"
: "${KUBECTL_REQUEST_TIMEOUT:=5s}"
: "${NODE_CACHE_TTL:=20}"
: "${K8S_DO_COMPLETION_REFRESH:=auto}"
: "${K8S_DO_COMPLETION_TIMEOUT:=3}"
: "${K8S_DO_ALLOW_STALE:=false}"
: "${CLUSTER_CACHE_TTL:=30}"
: "${ASSET_CACHE_TTL:=300}"
: "${KUBECONFIG_SECRET_SUFFIX:=-kubeconfig}"
: "${KUBECONFIG_SECRET_KEY:=value}"
: "${SSH_SECRET_SUFFIX:=-ssh}"
: "${SSH_SECRET_KEY:=ssh-privatekey}"
: "${K8S_DO_CACHE_DIR:=${XDG_CACHE_HOME:-$HOME/.cache}/k8s-do}"
: "${K8S_DO_KNOWN_HOSTS:=${XDG_STATE_HOME:-$HOME/.local/state}/k8s-do/known_hosts}"
: "${FIX_TOOL_NAMESPACE:=fix-tool}"
: "${FIX_TOOL_POD_PREFIX:=fix-tool}"
: "${EGRESS_CHECK_TIMEOUT:=10}"
: "${K8S_DO_DOCTOR_DIR:=/tmp/k8s-do-doctor}"
: "${K8S_DO_EGRESS_DIR:=/tmp/k8s-do-egress}"
: "${STATIC_KUBECONFIG_DIR:=$K8S_DO_DATA_DIR/kubeconfigs}"
: "${STATIC_PRIVATE_KEY_DIR:=$K8S_DO_DATA_DIR/privatekey}"

if ! declare -p K8S_DO_OPTS >/dev/null 2>&1; then
  K8S_DO_OPTS=(
    -o IdentitiesOnly=yes
    -o PreferredAuthentications=publickey
    -o PasswordAuthentication=no
    -o StrictHostKeyChecking=accept-new
    -o ConnectTimeout=5
  )
fi

mkdir -p "$K8S_DO_CACHE_DIR/nodes" "$K8S_DO_CACHE_DIR/assets"
mkdir -p "$(dirname "$K8S_DO_KNOWN_HOSTS")"
chmod 700 "$K8S_DO_CACHE_DIR" "$K8S_DO_CACHE_DIR/nodes" "$K8S_DO_CACHE_DIR/assets" 2>/dev/null || true
touch "$K8S_DO_KNOWN_HOSTS"
chmod 600 "$K8S_DO_KNOWN_HOSTS" 2>/dev/null || true

RUNTIME_DIR=""
CLUSTER_SOURCE=""
CLUSTER_REF=""
CLUSTER_NAMESPACE=""
CLUSTER_NAME=""
KUBECONFIG_PATH=""
PRIVATE_KEY_PATH=""
NODE_ROWS=()

cleanup() {
  if [[ -n "$RUNTIME_DIR" && -d "$RUNTIME_DIR" ]]; then
    rm -rf "$RUNTIME_DIR"
  fi
}
trap cleanup EXIT

log_info()  { printf '[INFO] %s\n' "$*" >&2; }
log_warn()  { printf '[WARN] %s\n' "$*" >&2; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }

show_usage() {
  cat <<'EOF_USAGE'
Usage:
  k8s-do list
  k8s-do nodes <cluster>
  k8s-do ssh <cluster> <node-name|node-ip|index>
  k8s-do check [k8s-check arguments...]
  k8s-do exec <cluster> <node-name|node-ip|index> -- '<remote command>'
  k8s-do doctor <cluster> <node-name|node-ip|index> [--output <file>]
  k8s-do egress-check <cluster> <node-name|node-ip|index> \
      --egress-ip <ip> --dst <ip> --port <port> \
      [--namespace <ns>] [--pod-prefix <prefix>] [--pod <name>] \
      [--container <name>] [--iface <interface>] [--timeout <seconds>] \
      [--output <file>] [--verbose] [--watermark|--no-watermark]
  k8s-do refresh [cluster]
  k8s-do version
  k8s-do help [command]

Commands:
  list          List discovered clusters.
  nodes         Show Kubernetes node list and refresh node completion cache.
  ssh           SSH into a Kubernetes node. Legacy form 'k8s-do <cluster> <node>' is removed.
  check         Delegate to k8s-check with arguments unchanged.
  exec          Run a remote SSH command on a node.
  doctor        Collect node troubleshooting evidence into /tmp/k8s-do-doctor by default.
  egress-check  Verify Pod -> destination egress SNAT and duplicate Egress IP evidence.
  refresh       Refresh cached cluster/node metadata.

Use command-specific help:
  k8s-do help ssh
  k8s-do help check
  k8s-do help egress-check
  k8s-do egress-check --help
EOF_USAGE
}

# [개선 v3.2.6] 명령마다 도움말을 따로 둔다. 이전에는 어떤 명령이든 전체 사용법만 출력했다.
show_help_list() {
  cat <<'EOF_HELP'
Usage:
  k8s-do list

Description:
  Shows clusters discovered from the configured kubeconfigs directory and optional supervisor mode.
EOF_HELP
}

show_help_nodes() {
  cat <<'EOF_HELP'
Usage:
  k8s-do nodes <cluster>

Description:
  Queries Kubernetes nodes for the cluster and prints INDEX, NODE, INTERNAL-IP, STATUS,
  SCHEDULING, and VERSION. This command also refreshes node completion cache.
  INDEX values given to other commands refer to the last table shown.
EOF_HELP
}

show_help_ssh() {
  cat <<'EOF_HELP'
Usage:
  k8s-do ssh <cluster> <node-name|node-ip|index>

Description:
  SSH into the selected Kubernetes node using the cluster kubeconfig for node resolution and
  the matching private key from the configured privatekey directory.

Examples:
  k8s-do ssh tkg-example-prd-workload-cluster-001 1
  k8s-do ssh tkg-example-prd-workload-cluster-001 tkg-example-prd-workload-cluster-001-md-0-xxxxx
  k8s-do ssh tkg-example-prd-workload-cluster-001 10.50.93.46
EOF_HELP
}

show_help_check() {
  cat <<'EOF_HELP'
Usage:
  k8s-do check [k8s-check arguments...]

Description:
  k8s-do check is a wrapper for k8s-check. All arguments are passed through unchanged.
  This keeps the existing health-check behavior in one command namespace.

Examples:
  k8s-do check
  k8s-do check -c tkg-example-prd-workload-cluster-001
  k8s-do check --help
EOF_HELP
}

show_help_exec() {
  cat <<'EOF_HELP'
Usage:
  k8s-do exec <cluster> <node-name|node-ip|index> -- '<remote command>'

Examples:
  k8s-do exec tkg-example-prd-workload-cluster-001 1 -- 'hostname'
  k8s-do exec tkg-example-prd-workload-cluster-001 1 -- 'sudo journalctl -u kubelet -n 100 --no-pager'
EOF_HELP
}

show_help_doctor() {
  cat <<'EOF_HELP'
Usage:
  k8s-do doctor <cluster> <node-name|node-ip|index> [--output <file>]

Description:
  Collects node-level troubleshooting evidence and writes the report under
  /tmp/k8s-do-doctor by default. Use --output to choose a file.
EOF_HELP
}

show_help_egress_check() {
  cat <<'EOF_HELP'
Usage:
  k8s-do egress-check <cluster> <egress-node-name|node-ip|index>
      --egress-ip <ip> --dst <ip> --port <port>
      [--namespace <ns>] [--pod-prefix <prefix>] [--pod <name>]
      [--container <name>] [--iface <interface>] [--timeout <seconds>]
      [--output <file>] [--verbose] [--watermark|--no-watermark]

Description:
  Verifies whether traffic from a test Pod reaches the destination and whether outbound
  traffic is observed with the specified Egress IP as the source. It also performs a
  duplicate-address-detection ARP probe for the Egress IP when possible.

Key options:
  --egress-ip <ip>     Egress IP expected as the SNAT source.
  --dst <ip>           Destination IP to test.
  --port <port>        Destination TCP port.
  --namespace <ns>     Namespace containing the test Pod. Default: fix-tool.
  --pod-prefix <name>  Auto-select a Running Pod with this prefix. Default: fix-tool.
  --pod <name>         Use an exact Pod name instead of prefix selection.
  --iface <ifname>     Override capture/ARP interface. Example: eth0.
  --timeout <seconds>  Test timeout. Default: config EGRESS_CHECK_TIMEOUT.
  --output <file>      Report path. Default: /tmp/k8s-do-egress/...
  --verbose            Print raw tcpdump/conntrack evidence to terminal.
  --watermark          Include tool/version marker in the report.
  --no-watermark       Hide tool/version marker. This is default.

Examples:
  k8s-do egress-check tkg-example-prd-workload-cluster-001 1     --egress-ip 10.50.93.251 --dst 10.50.91.49 --port 8522
  k8s-do egress-check tkg-example-prd-workload-cluster-001 1     --egress-ip 10.50.93.251 --dst 10.50.91.49 --port 8522 --iface eth0 --verbose
EOF_HELP
}

show_help_refresh() {
  cat <<'EOF_HELP'
Usage:
  k8s-do refresh [cluster]

Description:
  With a cluster, query its current nodes and replace the completion cache.
  Without a cluster, clear all caches. Node commands always query the API, so refresh
  is not needed after a rolling update.
EOF_HELP
}

show_command_help() {
  case "${1:-}" in
    list) show_help_list ;;
    nodes) show_help_nodes ;;
    ssh) show_help_ssh ;;
    check) show_help_check ;;
    exec) show_help_exec ;;
    doctor) show_help_doctor ;;
    egress-check) show_help_egress_check ;;
    refresh) show_help_refresh ;;
    version) echo 'Usage: k8s-do version' ;;
    ''|-h|--help|help) show_usage ;;
    *) log_error "Unknown help topic: $1"; show_usage; return 1 ;;
  esac
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    log_error "Required command not found: $1"
    return 1
  }
}

# [개선 v3.2.6] 시작할 때 무조건 하던 의존성 검사를 필요한 명령에서만 한다.
# version, help는 kubectl이나 ssh가 없어도 동작한다.
require_core_commands() {
  require_command "$KUBECTL_BIN"
  require_command "$SSH_BIN"
  require_command base64
}

mode_has_static() {
  [[ "$CLUSTER_DISCOVERY_MODE" == "static" || "$CLUSTER_DISCOVERY_MODE" == "hybrid" ]]
}

mode_has_supervisor() {
  [[ "$CLUSTER_DISCOVERY_MODE" == "supervisor" || "$CLUSTER_DISCOVERY_MODE" == "hybrid" ]]
}

safe_cache_name() {
  printf '%s' "$1" | tr '/: ' '___' | tr -cd '[:alnum:]_.-'
}

cache_is_fresh() {
  local file="$1"
  local ttl="$2"
  [[ -f "$file" ]] || return 1

  local now mtime
  now=$(date +%s)
  mtime=$(stat -c %Y "$file" 2>/dev/null || stat -f %m "$file" 2>/dev/null || echo 0)
  (( now - mtime < ttl ))
}

kubectl_supervisor() {
  [[ -n "${SUPERVISOR_KUBECONFIG:-}" ]] || {
    log_error "SUPERVISOR_KUBECONFIG is not configured."
    return 1
  }
  [[ -f "$SUPERVISOR_KUBECONFIG" ]] || {
    log_error "Supervisor kubeconfig not found: $SUPERVISOR_KUBECONFIG"
    return 1
  }

  "$KUBECTL_BIN" \
    --kubeconfig "$SUPERVISOR_KUBECONFIG" \
    --request-timeout="$KUBECTL_REQUEST_TIMEOUT" \
    "$@"
}

static_ref_from_filename() {
  local name
  name=$(basename "$1")

  # Convert a kubeconfig filename to the logical cluster name shown by completion.
  # Supported examples:
  #   dev-workload.conf                         -> dev-workload
  #   prod-workload.kubeconfig                  -> prod-workload
  #   stage-workload.yaml                       -> stage-workload
  #   tkg-xxx-workload-cluster-001-kubeconfig   -> tkg-xxx-workload-cluster-001
  #
  # Important: the "*-kubeconfig" form is handled directly, without depending on
  # config.sh. This prevents completion from exposing cluster names as
  # "<cluster>-kubeconfig" when kubeconfig files were exported from Secrets.
  case "$name" in
    *-kubeconfig) name="${name%-kubeconfig}" ;;
    *.kubeconfig) name="${name%.kubeconfig}" ;;
    *.conf)       name="${name%.conf}" ;;
    *.yaml)       name="${name%.yaml}" ;;
    *.yml)        name="${name%.yml}" ;;
  esac

  # Optional fallback for custom suffixes. Keep this after the fixed rules above.
  if [[ -n "${KUBECONFIG_SECRET_SUFFIX:-}" && "$name" == *"$KUBECONFIG_SECRET_SUFFIX" ]]; then
    name="${name%$KUBECONFIG_SECRET_SUFFIX}"
  fi

  printf '%s\n' "$name"
}

discover_static_kubeconfigs() {
  [[ -n "${STATIC_KUBECONFIG_DIR:-}" && -d "$STATIC_KUBECONFIG_DIR" ]] || return 0

  local file ref
  while IFS= read -r -d '' file; do
    ref=$(static_ref_from_filename "$file")
    [[ -n "$ref" ]] && printf '%s\t%s\n' "$ref" "$file"
  done < <(find "$STATIC_KUBECONFIG_DIR" -maxdepth 1 -type f ! -name '.*' -print0 2>/dev/null | sort -z)
}

resolve_discovered_kubeconfig() {
  local cluster="$1"
  local matches=() ref file

  while IFS=$'\t' read -r ref file; do
    [[ -n "$ref" ]] || continue
    if [[ "$cluster" == "$ref" || "$cluster" == "$(basename "$file")" ]]; then
      matches+=("$file")
    fi
  done < <(discover_static_kubeconfigs)

  if ((${#matches[@]} == 1)); then
    printf '%s\n' "${matches[0]}"
    return 0
  fi

  if ((${#matches[@]} > 1)); then
    log_error "Multiple kubeconfig files map to static cluster [$cluster]."
    printf '        Rename files so each cluster has one unique filename.\n' >&2
    printf '        - %s\n' "${matches[@]}" >&2
  fi
  return 1
}

resolve_static_kubeconfig() {
  local cluster="$1"

  if [[ -n "${STATIC_KUBECONFIG_DIR:-}" ]]; then
    resolve_discovered_kubeconfig "$cluster" && return 0
  fi

  if declare -F get_cluster_kubeconfig >/dev/null 2>&1; then
    get_cluster_kubeconfig "$cluster" && return 0
  fi

  return 1
}

resolve_static_private_key() {
  local cluster="$1"

  if [[ -n "${STATIC_PRIVATE_KEY_DIR:-}" && -d "$STATIC_PRIVATE_KEY_DIR" ]]; then
    local candidate
    for candidate in \
      "$STATIC_PRIVATE_KEY_DIR/$cluster" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster.pem" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster.key" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh-privatekey" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh-privatekey.pem" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh-privatekey.key" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh.pem" \
      "$STATIC_PRIVATE_KEY_DIR/$cluster-ssh.key"; do
      if [[ -f "$candidate" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    done
  fi

  if declare -F get_cluster_private_key >/dev/null 2>&1; then
    get_cluster_private_key "$cluster" && return 0
  fi

  return 1
}

list_static_clusters() {
  {
    if [[ -n "${STATIC_KUBECONFIG_DIR:-}" ]]; then
      discover_static_kubeconfigs | cut -f1
    fi
    if declare -p CLUSTERS >/dev/null 2>&1; then
      printf '%s\n' "${CLUSTERS[@]}"
    fi
  } | sed '/^$/d' | sort -u
}

fetch_supervisor_clusters() {
  kubectl_supervisor get "$SUPERVISOR_CLUSTER_RESOURCE" -A \
    -o jsonpath='{range .items[*]}{.metadata.namespace}{"/"}{.metadata.name}{"\t"}{.status.phase}{"\t"}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}'
}

list_supervisor_clusters_tsv() {
  local cache_file="$K8S_DO_CACHE_DIR/clusters.tsv"

  if cache_is_fresh "$cache_file" "$CLUSTER_CACHE_TTL"; then
    cat "$cache_file"
    return 0
  fi

  local tmp
  tmp=$(mktemp "$K8S_DO_CACHE_DIR/.clusters.XXXXXX")

  if fetch_supervisor_clusters >"$tmp" 2>/dev/null; then
    chmod 600 "$tmp"
    mv -f "$tmp" "$cache_file"
    cat "$cache_file"
    return 0
  fi

  rm -f "$tmp"
  if [[ -s "$cache_file" ]]; then
    log_warn "Supervisor API unavailable; using stale cluster cache."
    cat "$cache_file"
    return 0
  fi

  return 1
}

list_all_cluster_refs() {
  {
    if mode_has_static; then
      list_static_clusters
    fi
    if mode_has_supervisor; then
      list_supervisor_clusters_tsv 2>/dev/null | cut -f1
    fi
    if declare -p CLUSTER_ALIASES >/dev/null 2>&1; then
      printf '%s\n' "${!CLUSTER_ALIASES[@]}"
    fi
  } | sed '/^$/d' | sort -u
}

print_cluster_list() {
  printf '%-36s %-12s %-8s %s\n' "CLUSTER" "SOURCE" "READY" "PHASE"
  printf '%-36s %-12s %-8s %s\n' "-------" "------" "-----" "-----"

  if mode_has_static; then
    local c
    while IFS= read -r c; do
      [[ -n "$c" ]] && printf '%-36s %-12s %-8s %s\n' "$c" "static" "-" "-"
    done < <(list_static_clusters)
  fi

  if mode_has_supervisor; then
    local ref phase ready
    while IFS=$'\t' read -r ref phase ready; do
      [[ -n "$ref" ]] || continue
      printf '%-36s %-12s %-8s %s\n' "$ref" "supervisor" "${ready:--}" "${phase:--}"
    done < <(list_supervisor_clusters_tsv)
  fi

  if declare -p CLUSTER_ALIASES >/dev/null 2>&1 && ((${#CLUSTER_ALIASES[@]} > 0)); then
    echo
    echo "Aliases:"
    local alias
    for alias in "${!CLUSTER_ALIASES[@]}"; do
      printf '  %-24s -> %s\n' "$alias" "${CLUSTER_ALIASES[$alias]}"
    done | sort
  fi
}

resolve_alias() {
  local input="$1"
  if declare -p CLUSTER_ALIASES >/dev/null 2>&1 && [[ -n "${CLUSTER_ALIASES[$input]+x}" ]]; then
    printf '%s\n' "${CLUSTER_ALIASES[$input]}"
  else
    printf '%s\n' "$input"
  fi
}

static_cluster_exists() {
  local cluster="$1"
  resolve_static_kubeconfig "$cluster" >/dev/null 2>&1
}

resolve_supervisor_ref() {
  local input="$1"

  if [[ "$input" == */* ]]; then
    local matches
    matches=$(list_supervisor_clusters_tsv | cut -f1 | grep -Fx "$input" || true)
    [[ -n "$matches" ]] || {
      log_error "Supervisor cluster not found: $input"
      return 1
    }
    printf '%s\n' "$input"
    return 0
  fi

  local matches=()
  mapfile -t matches < <(list_supervisor_clusters_tsv | cut -f1 | awk -F/ -v name="$input" '$2 == name')

  if ((${#matches[@]} == 1)); then
    printf '%s\n' "${matches[0]}"
    return 0
  fi

  if ((${#matches[@]} == 0)); then
    log_error "Supervisor cluster not found: $input"
  else
    log_error "Cluster name is ambiguous: $input"
    printf '        Use namespace/cluster-name. Candidates:\n' >&2
    printf '        - %s\n' "${matches[@]}" >&2
  fi
  return 1
}

resolve_cluster() {
  local input
  input=$(resolve_alias "$1")

  if mode_has_static && static_cluster_exists "$input"; then
    CLUSTER_SOURCE="static"
    CLUSTER_REF="$input"
    CLUSTER_NAME="$input"
    CLUSTER_NAMESPACE=""
    return 0
  fi

  if mode_has_supervisor; then
    CLUSTER_REF=$(resolve_supervisor_ref "$input") || return 1
    CLUSTER_SOURCE="supervisor"
    CLUSTER_NAMESPACE="${CLUSTER_REF%%/*}"
    CLUSTER_NAME="${CLUSTER_REF#*/}"
    return 0
  fi

  log_error "Unsupported cluster: $1"
  return 1
}

extract_secret_to_file() {
  local namespace="$1"
  local secret_name="$2"
  local data_key="$3"
  local destination="$4"

  local encoded tmp
  encoded=$(kubectl_supervisor -n "$namespace" get secret "$secret_name" \
    -o go-template="{{index .data \"$data_key\"}}") || return 1

  [[ -n "$encoded" && "$encoded" != "<no value>" ]] || {
    log_error "Secret key not found: ${namespace}/${secret_name} data.${data_key}"
    return 1
  }

  tmp=$(mktemp "${destination}.tmp.XXXXXX")
  umask 077
  if ! printf '%s' "$encoded" | base64 --decode >"$tmp" 2>/dev/null; then
    printf '%s' "$encoded" | base64 -d >"$tmp"
  fi
  chmod 600 "$tmp"
  mv -f "$tmp" "$destination"
}

resolve_cluster_kubeconfig() {
  local requested="$1"
  # [개선 v4.1.0] 조건문 안에서 호출되면 set -e가 꺼지므로 실패를 직접 전달한다.
  resolve_cluster "$requested" || return 1

  if [[ "$CLUSTER_SOURCE" == "static" ]]; then
    KUBECONFIG_PATH=$(resolve_static_kubeconfig "$CLUSTER_REF") || {
      log_error "No kubeconfig mapping for cluster: $CLUSTER_REF"
      return 1
    }
    [[ -f "$KUBECONFIG_PATH" ]] || {
      log_error "kubeconfig not found: $KUBECONFIG_PATH"
      return 1
    }
    return 0
  fi

  local safe cache_file
  safe=$(safe_cache_name "$CLUSTER_REF")
  cache_file="$K8S_DO_CACHE_DIR/assets/${safe}.kubeconfig"

  if ! cache_is_fresh "$cache_file" "$ASSET_CACHE_TTL"; then
    extract_secret_to_file \
      "$CLUSTER_NAMESPACE" \
      "${CLUSTER_NAME}${KUBECONFIG_SECRET_SUFFIX}" \
      "$KUBECONFIG_SECRET_KEY" \
      "$cache_file" || return 1
  fi

  KUBECONFIG_PATH="$cache_file"
}

resolve_private_key() {
  if [[ "$CLUSTER_SOURCE" == "static" ]]; then
    PRIVATE_KEY_PATH=$(resolve_static_private_key "$CLUSTER_REF") || {
      log_error "No private key mapping for cluster: $CLUSTER_REF"
      return 1
    }
    [[ -f "$PRIVATE_KEY_PATH" ]] || {
      log_error "Private key not found: $PRIVATE_KEY_PATH"
      return 1
    }
    return 0
  fi

  if [[ -z "$RUNTIME_DIR" ]]; then
    RUNTIME_DIR=$(mktemp -d "${TMPDIR:-/tmp}/k8s-do.XXXXXX")
    chmod 700 "$RUNTIME_DIR"
  fi

  PRIVATE_KEY_PATH="$RUNTIME_DIR/${CLUSTER_NAME}.key"
  extract_secret_to_file \
    "$CLUSTER_NAMESPACE" \
    "${CLUSTER_NAME}${SSH_SECRET_SUFFIX}" \
    "$SSH_SECRET_KEY" \
    "$PRIVATE_KEY_PATH"
}

node_cache_file() {
  local cluster="$1"
  printf '%s/nodes/%s.tsv\n' "$K8S_DO_CACHE_DIR" "$(safe_cache_name "$cluster")"
}

NODE_ROWS_TEMPLATE='{{range .items}}{{$ip := "-"}}{{$ready := "Unknown"}}{{range .status.addresses}}{{if eq .type "InternalIP"}}{{$ip = .address}}{{end}}{{end}}{{range .status.conditions}}{{if eq .type "Ready"}}{{$ready = .status}}{{end}}{{end}}{{.metadata.name}}{{"\t"}}{{$ip}}{{"\t"}}{{$ready}}{{"\t"}}{{if .spec.unschedulable}}true{{else}}false{{end}}{{"\t"}}{{.status.nodeInfo.kubeletVersion}}{{"\n"}}{{end}}'

fetch_node_rows() {
  "$KUBECTL_BIN" \
    --kubeconfig "$KUBECONFIG_PATH" \
    --request-timeout="$KUBECTL_REQUEST_TIMEOUT" \
    get nodes -o go-template="$NODE_ROWS_TEMPLATE"
}

# [개선 v4.2.0] 노드 목록은 항상 API에서 새로 조회한다.
# 이전에는 20초 캐시를 먼저 썼고, 조회에 실패하면 오래된 캐시로 조용히 넘어갔다.
# 그래서 롤링 업데이트로 사라진 노드가 계속 조회되거나 그 IP로 접속을 시도했다.
# 이제 캐시는 Tab 자동완성에만 쓰고, 조회 실패는 kubectl 오류와 함께 실패로 처리한다.
# API 장애 중에 노드로 들어가야 할 때만 K8S_DO_ALLOW_STALE=true로 캐시를 허용한다.
load_node_rows() {
  local requested="$1"
  resolve_cluster_kubeconfig "$requested" || return 1

  local cache_file tmp
  cache_file=$(node_cache_file "$CLUSTER_REF")
  tmp=$(mktemp "$K8S_DO_CACHE_DIR/nodes/.nodes.XXXXXX")

  if fetch_node_rows >"$tmp" 2>"$tmp.err"; then
    rm -f "$tmp.err"
    store_node_cache "$tmp" "$cache_file"
    mapfile -t NODE_ROWS <"$cache_file"
    ((${#NODE_ROWS[@]} > 0)) || log_warn "Cluster has no nodes: $CLUSTER_REF"
    return 0
  fi

  log_error "Could not retrieve current nodes from cluster: $CLUSTER_REF"
  sed 's/^/        /' "$tmp.err" >&2
  rm -f "$tmp" "$tmp.err"

  [[ -s "$cache_file" ]] || return 1
  local cached_at
  cached_at=$(date -r "$cache_file" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo unknown)
  if [[ "$K8S_DO_ALLOW_STALE" == "true" ]]; then
    log_warn "Using node list cached at $cached_at. Nodes may have been replaced since then."
    mapfile -t NODE_ROWS <"$cache_file"
    return 0
  fi
  log_error "A node list cached at $cached_at exists but may be outdated. Set K8S_DO_ALLOW_STALE=true to use it."
  return 1
}

store_node_cache() {
  chmod 600 "$1"
  mv -f "$1" "$2"
}

# [개선 v4.2.0] Tab에서도 새 노드가 자동으로 보이도록 만료된 캐시를 갱신한다.
# v3.2.5에서 없앤 로그인 프롬프트가 되살아나지 않도록 다음을 지킨다.
#   - exec/auth-provider 인증을 쓰는 kubeconfig(EKS, SSO 등)는 기본값 auto에서 제외한다
#   - 터미널과 분리해(setsid, stdin 없음) 실행하므로 입력을 요구할 수 없다
#   - 짧은 시간 제한을 두고, 실패하면 TTL 동안 다시 시도하지 않는다
refresh_node_cache_for_completion() {
  local cache_file="$1" tmp
  case "$K8S_DO_COMPLETION_REFRESH" in
    always) ;;
    auto)
      ! grep -Eq '(^|[[:space:]{,"-])(exec|auth-provider)"?[[:space:]]*:' "$KUBECONFIG_PATH" || return 0
      ;;
    *) return 0 ;;
  esac
  command -v setsid >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1 || return 0
  cache_is_fresh "$cache_file" "$NODE_CACHE_TTL" && return 0
  cache_is_fresh "$cache_file.attempt" "$NODE_CACHE_TTL" && return 0
  touch "$cache_file.attempt"

  tmp=$(mktemp "$K8S_DO_CACHE_DIR/nodes/.nodes.XXXXXX") || return 0
  if setsid -w timeout "$K8S_DO_COMPLETION_TIMEOUT" "$KUBECTL_BIN" \
      --kubeconfig "$KUBECONFIG_PATH" get nodes -o go-template="$NODE_ROWS_TEMPLATE" \
      </dev/null >"$tmp" 2>/dev/null; then
    store_node_cache "$tmp" "$cache_file"
    rm -f "$cache_file.attempt"
  else
    rm -f "$tmp"
  fi
}

load_node_rows_cache_only() {
  local requested="$1"
  [[ -n "$requested" ]] || return 1

  # Completion must never open an interactive prompt. See
  # refresh_node_cache_for_completion for when it may query the API.
  resolve_cluster_kubeconfig "$requested" >/dev/null 2>&1 || return 1

  local cache_file
  cache_file=$(node_cache_file "$CLUSTER_REF")
  refresh_node_cache_for_completion "$cache_file"
  [[ -s "$cache_file" ]] || return 1

  mapfile -t NODE_ROWS <"$cache_file"
  return 0
}

# [개선 v4.2.0] 번호는 사용자가 마지막으로 본 표를 기준으로 해석한다.
# 매번 새로 조회하면 표를 본 뒤 노드가 교체되어 같은 번호가 다른 노드를 가리킬 수 있다.
# 표에 있던 노드가 사라졌다면 다른 노드로 접속하지 않고 현재 표를 다시 보여 준다.
save_node_index() {
  local row
  for row in "${NODE_ROWS[@]}"; do printf '%s\n' "${row%%$'\t'*}"; done \
    >"$(node_cache_file "$CLUSTER_REF").index"
}

node_name_from_index() {
  local index_file
  index_file="$(node_cache_file "$CLUSTER_REF").index"
  if [[ -s "$index_file" ]]; then
    sed -n "${1}p" "$index_file"
  elif (($1 >= 1 && $1 <= ${#NODE_ROWS[@]})); then
    printf '%s\n' "${NODE_ROWS[$1-1]%%$'\t'*}"
  fi
}

print_nodes_table() {
  local i=0 name ip ready unsched version scheduling status

  printf '%-5s %-55s %-16s %-10s %-12s %s\n' "INDEX" "NODE" "INTERNAL-IP" "STATUS" "SCHEDULING" "VERSION"
  printf '%-5s %-55s %-16s %-10s %-12s %s\n' "-----" "----" "-----------" "------" "----------" "-------"

  local row
  for row in "${NODE_ROWS[@]}"; do
    IFS=$'\t' read -r name ip ready unsched version <<<"$row"
    ((i += 1))
    [[ "$ready" == "True" ]] && status="Ready" || status="NotReady"
    [[ "$unsched" == "true" ]] && scheduling="Disabled" || scheduling="Enabled"
    printf '%-5s %-55s %-16s %-10s %-12s %s\n' \
      "$i" "$name" "${ip:--}" "$status" "$scheduling" "$version"
  done
}

resolve_node_target() {
  local target="$1"
  local i=0 name ip ready unsched version
  local matches=()

  if [[ "$target" =~ ^[1-9][0-9]{0,5}$ ]]; then
    local indexed
    indexed=$(node_name_from_index "$target")
    if [[ -n "$indexed" ]]; then
      log_info "Index $target -> $indexed"
      target="$indexed"
    fi
  fi

  local row
  for row in "${NODE_ROWS[@]}"; do
    IFS=$'\t' read -r name ip ready unsched version <<<"$row"
    ((i += 1))
    if [[ "$target" == "$name" || "$target" == "$ip" ]]; then
      matches+=("$name"$'\t'"$ip")
    fi
  done

  if ((${#matches[@]} == 1)); then
    printf '%s\n' "${matches[0]}"
    return 0
  fi

  log_error "Node is not in cluster [$CLUSTER_REF] now: $target. It may have been replaced. Current nodes:"
  print_nodes_table >&2
  save_node_index
  return 1
}

select_node_interactively() {
  print_nodes_table >&2

  [[ -t 0 && -t 1 ]] || {
    log_error "Interactive node selection requires a TTY. Specify node name, IP, or index."
    return 2
  }

  local selected
  if command -v fzf >/dev/null 2>&1; then
    local menu=() row name ip ready unsched version i=0 status scheduling
    for row in "${NODE_ROWS[@]}"; do
      IFS=$'\t' read -r name ip ready unsched version <<<"$row"
      ((i += 1))
      [[ "$ready" == "True" ]] && status="Ready" || status="NotReady"
      [[ "$unsched" == "true" ]] && scheduling="Disabled" || scheduling="Enabled"
      menu+=("$(printf '%s\t%s\t%s\t%s\t%s' "$i" "$name" "$ip" "$status" "$scheduling")")
    done
    selected=$(printf '%s\n' "${menu[@]}" | fzf --delimiter=$'\t' --with-nth=1,2,3,4,5 --header=$'INDEX\tNODE\tIP\tSTATUS\tSCHEDULING') || return 1
    printf '%s\n' "$selected" | cut -f1
    return 0
  fi

  printf '\nSelect node by INDEX, NODE, or IP: ' >&2
  IFS= read -r selected
  [[ -n "$selected" ]] || return 1
  printf '%s\n' "$selected"
}

ssh_base_args() {
  SSH_ARGS=(
    -i "$PRIVATE_KEY_PATH"
    -o UserKnownHostsFile="$K8S_DO_KNOWN_HOSTS"
    "${K8S_DO_OPTS[@]}"
  )
}

prepare_connection() {
  local cluster="$1"
  local target="$2"
  load_node_rows "$cluster" || return 1
  resolve_private_key || return 1

  local resolved
  resolved=$(resolve_node_target "$target") || return 1
  TARGET_NODE_NAME="${resolved%%$'\t'*}"
  TARGET_NODE_IP="${resolved#*$'\t'}"

  [[ -n "$TARGET_NODE_IP" && "$TARGET_NODE_IP" != "-" ]] || {
    log_error "Node has no InternalIP: $TARGET_NODE_NAME"
    return 1
  }

  ssh_base_args
}

run_ssh() {
  local cluster="$1"
  local target="$2"
  prepare_connection "$cluster" "$target"

  log_info "Cluster : $CLUSTER_REF"
  log_info "Node    : $TARGET_NODE_NAME"
  log_info "IP      : $TARGET_NODE_IP"
  log_info "User    : $K8S_DO_USER"

  local rc=0
  if "$SSH_BIN" "${SSH_ARGS[@]}" "${K8S_DO_USER}@${TARGET_NODE_IP}"; then
    rc=0
  else
    rc=$?
  fi

  if ((rc == 255)); then
    log_error "SSH connection/authentication failed. Verify route, host key, user, and private key."
  elif ((rc != 0)); then
    log_warn "SSH session ended with remote exit code: $rc"
  fi
  return "$rc"
}

# [개선 v3.2.6] SSH 접속 확인만 하던 check를 k8s-check 위임으로 바꿨다. 인자는 그대로 넘긴다.
run_check() {
  if ! command -v "$K8S_CHECK_BIN" >/dev/null 2>&1; then
    log_error "k8s-check command not found: $K8S_CHECK_BIN"
    log_error "Install k8s-check or set K8S_CHECK_BIN=/path/to/k8s-check."
    return 127
  fi
  "$K8S_CHECK_BIN" "$@"
}

run_exec() {
  local cluster="$1"
  local target="$2"
  shift 2
  [[ "${1:-}" == "--" ]] && shift
  (($# > 0)) || {
    log_error "Remote command is required."
    return 1
  }

  prepare_connection "$cluster" "$target"

  local remote_command
  remote_command="$*"
  local quoted
  printf -v quoted '%q' "$remote_command"

  "$SSH_BIN" "${SSH_ARGS[@]}" \
    "${K8S_DO_USER}@${TARGET_NODE_IP}" \
    "bash -lc $quoted"
}

# v3 노드 진단. v4.0.0에서 node-diagnose(lib/node_diagnose)로 옮겨졌고 이 함수는 호출되지 않는다.
run_doctor() {
  local cluster="$1"
  local target="$2"
  shift 2

  local output_file=""
  while (($#)); do
    case "$1" in
      --output)
        output_file="${2:-}"
        [[ -n "$output_file" ]] || { log_error "--output requires a file path"; return 1; }
        shift 2
        ;;
      *) log_error "Unknown doctor option: $1"; return 1 ;;
    esac
  done

  prepare_connection "$cluster" "$target"
  if [[ -z "$output_file" ]]; then
    mkdir -p "$K8S_DO_DOCTOR_DIR"
    chmod 700 "$K8S_DO_DOCTOR_DIR" 2>/dev/null || true
    output_file="$K8S_DO_DOCTOR_DIR/k8s-do-doctor-$(safe_cache_name "$CLUSTER_REF")-$(safe_cache_name "$TARGET_NODE_NAME")-$(date +%Y%m%d-%H%M%S).log"
  else
    mkdir -p "$(dirname "$output_file")" 2>/dev/null || true
  fi

  {
    echo "# k8s-do doctor"
    echo "timestamp=$(date -Is)"
    echo "cluster=$CLUSTER_REF"
    echo "node=$TARGET_NODE_NAME"
    echo "ip=$TARGET_NODE_IP"
    echo

    echo "## Quick Diagnosis Summary"
    node_ready="$($KUBECTL_BIN --kubeconfig "$KUBECONFIG_PATH" get node "$TARGET_NODE_NAME" -o go-template='{{range .status.conditions}}{{if eq .type "Ready"}}{{.status}}{{"\t"}}{{.reason}}{{"\t"}}{{.message}}{{end}}{{end}}' 2>/dev/null || true)"
    unsched="$($KUBECTL_BIN --kubeconfig "$KUBECONFIG_PATH" get node "$TARGET_NODE_NAME" -o go-template='{{.spec.unschedulable}}' 2>/dev/null || true)"
    problem_pods="$($KUBECTL_BIN --kubeconfig "$KUBECONFIG_PATH" get pods -A --field-selector "spec.nodeName=$TARGET_NODE_NAME" --no-headers 2>/dev/null | awk '$4 != "Running" && $4 != "Completed" && $4 != "Succeeded" {c++} END{print c+0}' || true)"
    warning_events="$($KUBECTL_BIN --kubeconfig "$KUBECONFIG_PATH" get events -A --field-selector "involvedObject.kind=Node,involvedObject.name=$TARGET_NODE_NAME,type=Warning" --no-headers 2>/dev/null | wc -l | tr -d ' ' || true)"
    printf 'node_ready=%s
' "${node_ready:-unknown}"
    printf 'scheduling=%s
' "$([[ "$unsched" == "true" ]] && echo Disabled || echo Enabled)"
    printf 'problem_pods_on_node=%s
' "${problem_pods:-unknown}"
    printf 'node_warning_events=%s
' "${warning_events:-unknown}"
    if [[ "$node_ready" == True* && "${problem_pods:-0}" == "0" ]]; then
      echo '[INFO] Basic Kubernetes signals look healthy. Review remote sections for OS/kubelet details.'
    else
      echo '[WARN] One or more Kubernetes signals need review. Check Node description, pod list, events, and kubelet warnings below.'
    fi
    echo

    echo "## Kubernetes Node"
    "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" describe node "$TARGET_NODE_NAME" 2>&1 || true
    echo

    echo "## Pods on Node"
    "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get pods -A \
      --field-selector "spec.nodeName=$TARGET_NODE_NAME" -o wide 2>&1 || true
    echo

    echo "## Node Events"
    "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get events -A \
      --field-selector "involvedObject.kind=Node,involvedObject.name=$TARGET_NODE_NAME" \
      --sort-by='.lastTimestamp' 2>&1 || true
    echo

    echo "## Remote Node Checks"
    "$SSH_BIN" "${SSH_ARGS[@]}" "${K8S_DO_USER}@${TARGET_NODE_IP}" 'bash -s' <<'REMOTE_DOCTOR' 2>&1 || true
set +e
section() { printf '\n### %s\n' "$1"; }

section "Identity and Uptime"
hostname -f 2>/dev/null || hostname
date -Is
uptime

section "Addresses"
ip -br addr

section "Routes"
ip route
ip -6 route 2>/dev/null || true

section "Neighbors"
ip neigh

section "Sockets Summary"
ss -s 2>/dev/null || true

section "Filesystem"
df -hT
df -ih

section "Memory"
free -m

section "Pressure"
cat /proc/pressure/cpu 2>/dev/null || true
cat /proc/pressure/memory 2>/dev/null || true
cat /proc/pressure/io 2>/dev/null || true

section "Services"
for svc in kubelet containerd; do
  printf '%-12s ' "$svc"
  sudo -n systemctl is-active "$svc" 2>/dev/null || systemctl is-active "$svc" 2>/dev/null || true
done

section "Kubelet Warnings - Last 30 Minutes"
sudo -n journalctl -u kubelet --since '-30 min' -p warning --no-pager -n 200 2>/dev/null || \
  journalctl -u kubelet --since '-30 min' -p warning --no-pager -n 200 2>/dev/null || true

section "Container Runtime"
sudo -n crictl info 2>/dev/null | head -n 80 || true
sudo -n crictl ps -a 2>/dev/null | head -n 100 || true

section "Kernel Warnings"
sudo -n dmesg --level=err,warn 2>/dev/null | tail -n 120 || true
REMOTE_DOCTOR
  } | tee "$output_file"

  log_info "Doctor report saved: $output_file"
}

validate_ipv4_or_ipv6() {
  [[ "$1" =~ ^[0-9A-Fa-f:.]+$ ]]
}

run_egress_check() {
  local cluster="$1"
  local target="$2"
  shift 2

  local egress_ip="" dst="" port="" iface=""
  local namespace="$FIX_TOOL_NAMESPACE"
  local pod_prefix="$FIX_TOOL_POD_PREFIX"
  local pod_name="" container_name=""
  local timeout_seconds="$EGRESS_CHECK_TIMEOUT"
  local capture_seconds=""
  local output_file=""
  local verbose=false
  # [개선 v3.2.6] 공유하는 보고서에 도구/버전 표시를 기본으로 넣지 않는다.
  local show_watermark="${K8S_DO_SHOW_WATERMARK:-false}"

  while (($#)); do
    case "$1" in
      --egress-ip)  egress_ip="${2:-}"; shift 2 ;;
      --dst)        dst="${2:-}"; shift 2 ;;
      --port)       port="${2:-}"; shift 2 ;;
      --iface)      iface="${2:-}"; shift 2 ;;
      --namespace)  namespace="${2:-}"; shift 2 ;;
      --pod-prefix) pod_prefix="${2:-}"; shift 2 ;;
      --pod)        pod_name="${2:-}"; shift 2 ;;
      --container)  container_name="${2:-}"; shift 2 ;;
      --timeout)    timeout_seconds="${2:-}"; shift 2 ;;
      --output)     output_file="${2:-}"; shift 2 ;;
      --verbose)    verbose=true; shift ;;
      --watermark)   show_watermark=true; shift ;;
      --no-watermark) show_watermark=false; shift ;;
      --help|-h)     show_help_egress_check; return 0 ;;
      *) log_error "Unknown egress-check option: $1"; return 1 ;;
    esac
  done

  [[ -n "$egress_ip" ]] || { log_error "--egress-ip is required"; return 1; }
  [[ -n "$dst" ]]       || { log_error "--dst is required"; return 1; }
  [[ -n "$port" ]]      || { log_error "--port is required"; return 1; }
  validate_ipv4_or_ipv6 "$egress_ip" || { log_error "Invalid egress IP: $egress_ip"; return 1; }
  validate_ipv4_or_ipv6 "$dst" || { log_error "Invalid destination IP: $dst"; return 1; }
  [[ "$port" =~ ^[0-9]+$ ]] && ((port >= 1 && port <= 65535)) || { log_error "Invalid port: $port"; return 1; }
  [[ "$timeout_seconds" =~ ^[0-9]+$ ]] && ((timeout_seconds >= 3 && timeout_seconds <= 120)) || { log_error "--timeout must be between 3 and 120 seconds"; return 1; }
  capture_seconds=$((timeout_seconds + 5))
  [[ "$namespace" =~ ^[[:alnum:]_.-]+$ ]] || { log_error "Invalid namespace: $namespace"; return 1; }
  [[ "$pod_prefix" =~ ^[[:alnum:]_.-]+$ ]] || { log_error "Invalid pod prefix: $pod_prefix"; return 1; }
  [[ -z "$pod_name" || "$pod_name" =~ ^[[:alnum:]_.-]+$ ]] || { log_error "Invalid pod name: $pod_name"; return 1; }
  [[ -z "$container_name" || "$container_name" =~ ^[[:alnum:]_.-]+$ ]] || { log_error "Invalid container name: $container_name"; return 1; }
  [[ -z "$iface" || "$iface" =~ ^[[:alnum:]_.:@-]+$ ]] || { log_error "Invalid interface: $iface"; return 1; }

  prepare_connection "$cluster" "$target"

  local pod_rows=()
  if [[ -z "$pod_name" ]]; then
    mapfile -t pod_rows < <(
      "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" --request-timeout="$KUBECTL_REQUEST_TIMEOUT" \
        -n "$namespace" get pods --field-selector=status.phase=Running \
        -o go-template='{{range .items}}{{.metadata.name}}{{"\t"}}{{.status.podIP}}{{"\t"}}{{.spec.nodeName}}{{"\n"}}{{end}}' 2>/dev/null |
      awk -F '\t' -v p="$pod_prefix" 'index($1,p)==1'
    )

    if ((${#pod_rows[@]} == 0)); then
      log_error "No Running Pod with prefix '$pod_prefix' found in namespace '$namespace'."
      return 1
    elif ((${#pod_rows[@]} > 1)); then
      log_error "Multiple Running Pods matched prefix '$pod_prefix' in namespace '$namespace'."
      printf '        - %s\n' "${pod_rows[@]%%$'\t'*}" >&2
      log_error "Specify one with --pod <pod-name>."
      return 1
    fi
    pod_name="${pod_rows[0]%%$'\t'*}"
  fi

  local pod_info pod_ip pod_node pod_phase
  pod_info=$("$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" --request-timeout="$KUBECTL_REQUEST_TIMEOUT" \
    -n "$namespace" get pod "$pod_name" \
    -o go-template='{{.status.phase}}{{"\t"}}{{.status.podIP}}{{"\t"}}{{.spec.nodeName}}' 2>/dev/null) || {
      log_error "Pod not found or unreadable: ${namespace}/${pod_name}"
      return 1
    }
  IFS=$'\t' read -r pod_phase pod_ip pod_node <<<"$pod_info"
  [[ "$pod_phase" == "Running" ]] || { log_error "Pod is not Running: ${namespace}/${pod_name} phase=$pod_phase"; return 1; }
  [[ -n "$pod_ip" ]] || { log_error "Pod has no IP: ${namespace}/${pod_name}"; return 1; }

  local exec_container_args=()
  if [[ -n "$container_name" ]]; then
    exec_container_args=(-c "$container_name")
  fi

  if [[ -z "$output_file" ]]; then
    mkdir -p "$K8S_DO_EGRESS_DIR"
    chmod 700 "$K8S_DO_EGRESS_DIR" 2>/dev/null || true
    output_file="$K8S_DO_EGRESS_DIR/k8s-do-egress-$(safe_cache_name "$CLUSTER_REF")-$(date +%Y%m%d-%H%M%S).log"
  else
    mkdir -p "$(dirname "$output_file")" 2>/dev/null || true
  fi
  local work_dir
  work_dir=$(mktemp -d "${TMPDIR:-/tmp}/k8s-do-egress.XXXXXX")
  chmod 700 "$work_dir"
  local remote_output="$work_dir/remote.log"
  local pod_output="$work_dir/pod.log"

  {
    [[ "$show_watermark" == "true" ]] && echo "# k8s-do egress-check v$VERSION"
    echo "timestamp=$(date -Is)"
    echo "cluster=$CLUSTER_REF"
    echo "egress_node=$TARGET_NODE_NAME"
    echo "egress_node_ip=$TARGET_NODE_IP"
    echo "namespace=$namespace"
    echo "pod=$pod_name"
    echo "pod_ip=$pod_ip"
    echo "pod_node=$pod_node"
    echo "same_node=$([[ "$pod_node" == "$TARGET_NODE_NAME" ]] && echo true || echo false)"
    echo "egress_ip=$egress_ip"
    echo "destination=$dst"
    echo "port=$port"
    echo "timeout=$timeout_seconds"
    echo "watermark=$show_watermark"
    echo
  } | tee "$output_file"

  "$SSH_BIN" "${SSH_ARGS[@]}" "${K8S_DO_USER}@${TARGET_NODE_IP}" \
    bash -s -- "$egress_ip" "$dst" "$port" "$iface" "$pod_ip" "$capture_seconds" >"$remote_output" 2>&1 <<'REMOTE_EGRESS_V3' &
set -u
EGRESS_IP="$1"
DST="$2"
PORT="$3"
IFACE_OVERRIDE="${4:-}"
POD_IP="$5"
CAPTURE_SECONDS="${6:-10}"

section() { printf '\n## %s\n' "$1"; }
TMP_REMOTE=$(mktemp -d /tmp/k8s-do-egress.XXXXXX)
cleanup() { rm -rf "$TMP_REMOTE"; }
trap cleanup EXIT

if sudo -n true >/dev/null 2>&1; then
  PRIV=(sudo -n)
else
  PRIV=()
fi

is_netdev() {
  [[ -n "${1:-}" && -d "/sys/class/net/$1" ]]
}

get_route_value() {
  local key="$1"
  awk -v key="$key" '{
    for (i=1; i<=NF; i++) {
      if ($i == key && (i+1) <= NF) {
        print $(i+1)
        exit
      }
    }
  }'
}

OWNER_IF=$(ip -o -4 addr show 2>/dev/null | awk -v ip="$EGRESS_IP" '$0 ~ ("inet " ip "/") {print $2; exit}')
ROUTE_LINE=$(ip route get "$DST" 2>/dev/null | head -1 || true)
ROUTE_IF=$(printf '%s\n' "$ROUTE_LINE" | get_route_value dev || true)
ROUTE_GW=$(printf '%s\n' "$ROUTE_LINE" | get_route_value via || true)
ROUTE_SRC=$(printf '%s\n' "$ROUTE_LINE" | get_route_value src || true)
# [개선 v3.2.6] ip route get 결과에 유효한 인터페이스가 없으면 default route로 대체한다.
# 이전에는 빈 값이 되어 ARP 중복 검사를 하지 못했다.
DEFAULT_ROUTE_LINE=$(ip route show default 2>/dev/null | head -1 || true)
DEFAULT_ROUTE_IF=$(printf '%s\n' "$DEFAULT_ROUTE_LINE" | get_route_value dev || true)

if ! is_netdev "$ROUTE_IF"; then
  ROUTE_IF_WARNING="invalid_or_not_found:${ROUTE_IF:-none}"
  if is_netdev "$DEFAULT_ROUTE_IF"; then
    ROUTE_IF="$DEFAULT_ROUTE_IF"
    ROUTE_IF_WARNING="$ROUTE_IF_WARNING;fallback=default_route:$DEFAULT_ROUTE_IF"
  else
    ROUTE_IF=""
  fi
else
  ROUTE_IF_WARNING=""
fi

# OWNER_IF is where the Egress IP is assigned, e.g. antrea-egress0.
# ARP duplicate probing and external tcpdump should use the real L2 egress
# interface, usually the route interface such as eth0/ens*.  --iface overrides
# auto-detection when the operator knows the correct interface.
if [[ -n "$IFACE_OVERRIDE" ]]; then
  CAPTURE_IF="$IFACE_OVERRIDE"
  ARP_IF="$IFACE_OVERRIDE"
else
  CAPTURE_IF="$ROUTE_IF"
  ARP_IF="$ROUTE_IF"
fi

if ! is_netdev "$CAPTURE_IF"; then
  CAPTURE_IF_WARNING="invalid_or_not_found:${CAPTURE_IF:-none};fallback=any"
  CAPTURE_IF="any"
else
  CAPTURE_IF_WARNING=""
fi

if ! is_netdev "$ARP_IF"; then
  ARP_IF_WARNING="invalid_or_not_found:${ARP_IF:-none}"
  ARP_IF=""
else
  ARP_IF_WARNING=""
fi

section "Node and Route Metadata"
printf 'host=%s\n' "$(hostname)"
printf 'owner_interface=%s\n' "${OWNER_IF:--}"
printf 'route_interface=%s\n' "${ROUTE_IF:--}"
printf 'route_gateway=%s\n' "${ROUTE_GW:--}"
printf 'route_source=%s\n' "${ROUTE_SRC:--}"
printf 'capture_interface=%s\n' "${CAPTURE_IF:--}"
printf 'arp_interface=%s\n' "${ARP_IF:--}"
[[ -z "$ROUTE_IF_WARNING" ]] || printf 'route_interface_warning=%s\n' "$ROUTE_IF_WARNING"
[[ -z "$CAPTURE_IF_WARNING" ]] || printf 'capture_interface_warning=%s\n' "$CAPTURE_IF_WARNING"
[[ -z "$ARP_IF_WARNING" ]] || printf 'arp_interface_warning=%s\n' "$ARP_IF_WARNING"
printf 'egress_ip_present=%s\n' "$([[ -n "$OWNER_IF" ]] && echo true || echo false)"
printf 'route_line=%s\n' "${ROUTE_LINE:--}"
printf 'default_route_line=%s\n' "${DEFAULT_ROUTE_LINE:--}"
ip -br addr 2>/dev/null | grep -F "$EGRESS_IP" || true

section "Neighbor and Duplicate-IP Probe"
[[ -n "$ARP_IF" ]] && ip neigh show dev "$ARP_IF" 2>/dev/null | grep -F "$EGRESS_IP" || true
if [[ -n "$ARP_IF" && "$EGRESS_IP" != *:* ]] && command -v arping >/dev/null 2>&1; then
  ARP_IF_MAC=$(cat "/sys/class/net/$ARP_IF/address" 2>/dev/null || true)
  printf 'arp_interface_mac=%s\n' "${ARP_IF_MAC:--}"
  echo 'arp_probe_mode=duplicate-address-detection'
  echo "arp_probe_command=arping -D -I $ARP_IF -c 5 -w 5 $EGRESS_IP"
  ARP_OUTPUT=$("${PRIV[@]}" arping -D -I "$ARP_IF" -c 5 -w 5 "$EGRESS_IP" 2>&1 || true)
  printf '%s\n' "$ARP_OUTPUT"
  MACS=$(printf '%s\n' "$ARP_OUTPUT" | grep -Eio '([0-9a-f]{2}:){5}[0-9a-f]{2}' | tr '[:upper:]' '[:lower:]' | sort -u || true)
  MAC_COUNT=$(printf '%s\n' "$MACS" | sed '/^$/d' | wc -l | tr -d ' ')
  printf 'arp_unique_response_macs=%s\n' "$MAC_COUNT"
  printf 'arp_response_macs=%s\n' "$(printf '%s' "$MACS" | paste -sd, -)"
elif [[ "$EGRESS_IP" == *:* ]]; then
  echo 'arp_probe_status=skipped_ipv6'
else
  echo 'arp_probe_status=unavailable'
fi
TCPDUMP_ANY="$TMP_REMOTE/tcpdump-any.log"
TCPDUMP_EXT="$TMP_REMOTE/tcpdump-external.log"
CONNTRACK_EVT="$TMP_REMOTE/conntrack-events.log"

section "Capture Capability"
if command -v tcpdump >/dev/null 2>&1; then
  echo 'tcpdump_available=true'
  "${PRIV[@]}" timeout "$CAPTURE_SECONDS" tcpdump -nn -l -i any \
    "(host $POD_IP or host $EGRESS_IP or host $DST) and port $PORT" >"$TCPDUMP_ANY" 2>&1 &
  PID_ANY=$!
  "${PRIV[@]}" timeout "$CAPTURE_SECONDS" tcpdump -nn -l -i "$CAPTURE_IF" \
    "host $DST and port $PORT" >"$TCPDUMP_EXT" 2>&1 &
  PID_EXT=$!
else
  echo 'tcpdump_available=false'
  PID_ANY=''
  PID_EXT=''
fi

if command -v conntrack >/dev/null 2>&1; then
  echo 'conntrack_available=true'
  "${PRIV[@]}" timeout "$CAPTURE_SECONDS" conntrack -E -p tcp >"$CONNTRACK_EVT" 2>&1 &
  PID_CT=$!
else
  echo 'conntrack_available=false'
  PID_CT=''
fi

echo 'capture_ready=true'
# Give the caller enough time to observe readiness and generate Pod traffic.
sleep "$CAPTURE_SECONDS"

[[ -z "$PID_ANY" ]] || wait "$PID_ANY" 2>/dev/null || true
[[ -z "$PID_EXT" ]] || wait "$PID_EXT" 2>/dev/null || true
[[ -z "$PID_CT" ]] || wait "$PID_CT" 2>/dev/null || true

section "Tcpdump Any"
cat "$TCPDUMP_ANY" 2>/dev/null || true
section "Tcpdump External"
cat "$TCPDUMP_EXT" 2>/dev/null || true
section "Conntrack Events"
grep -E "$POD_IP|$EGRESS_IP|$DST" "$CONNTRACK_EVT" 2>/dev/null | tail -n 200 || true
section "Conntrack Snapshot"
if command -v conntrack >/dev/null 2>&1; then
  "${PRIV[@]}" conntrack -L -p tcp 2>/dev/null | grep -E "$POD_IP|$EGRESS_IP|$DST" | tail -n 200 || true
fi
REMOTE_EGRESS_V3
  local remote_pid=$!

  # Wait until ARP probing has finished and packet capture is ready.
  local ready=false
  local wait_i
  for ((wait_i=0; wait_i<20; wait_i++)); do
    if grep -q '^capture_ready=true$' "$remote_output" 2>/dev/null; then
      ready=true
      break
    fi
    if ! kill -0 "$remote_pid" 2>/dev/null; then
      break
    fi
    sleep 1
  done
  if [[ "$ready" != true ]]; then
    log_error "Remote capture did not become ready on node $TARGET_NODE_NAME."
    wait "$remote_pid" || true
    cat "$remote_output" | tee -a "$output_file"
    rm -rf "$work_dir"
    return 1
  fi

  local pod_rc=0
  set +e
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" --request-timeout="$KUBECTL_REQUEST_TIMEOUT" \
    -n "$namespace" exec "$pod_name" "${exec_container_args[@]}" -- \
    sh -c '
      DST="$1"; PORT="$2"; WAIT="$3"
      echo "test_destination=${DST}:${PORT}"
      if command -v nc >/dev/null 2>&1; then
        echo "test_method=nc"
        nc -vz -w "$WAIT" "$DST" "$PORT"
      elif command -v curl >/dev/null 2>&1; then
        echo "test_method=curl-telnet"
        curl -v --connect-timeout "$WAIT" "telnet://${DST}:${PORT}"
      elif command -v timeout >/dev/null 2>&1 && command -v bash >/dev/null 2>&1; then
        echo "test_method=bash-dev-tcp"
        timeout "$WAIT" bash -c "</dev/tcp/${DST}/${PORT}"
      else
        echo "test_method=unavailable"
        echo "No supported test tool found: nc, curl, or bash+timeout is required." >&2
        exit 127
      fi
    ' sh "$dst" "$port" "$timeout_seconds" >"$pod_output" 2>&1
  pod_rc=$?
  set -e

  wait "$remote_pid" || true

  # Always save the full raw evidence to the report file.  The terminal output is
  # concise by default so operators can decide quickly.  Use --verbose when the
  # full tcpdump/conntrack evidence should also be printed to the terminal.
  {
    echo "## Pod Connectivity"
    cat "$pod_output"
    echo "pod_test_rc=$pod_rc"
    echo
    echo "## Remote Evidence"
    cat "$remote_output"
  } >>"$output_file"

  {
    echo "## Pod Connectivity"
    cat "$pod_output"
    echo "pod_test_rc=$pod_rc"
    echo
    echo "## Key Evidence"
    grep -E '^(host|owner_interface|route_interface|route_gateway|route_source|capture_interface|arp_interface|egress_ip_present|route_line|arp_probe_mode|arp_probe_command|arp_unique_response_macs|arp_response_macs|tcpdump_available|conntrack_available|capture_ready)=' "$remote_output" || true
    if [[ "$verbose" == true ]]; then
      echo
      echo "## Full Remote Evidence"
      cat "$remote_output"
    else
      echo
      echo "[INFO] Full tcpdump/conntrack evidence is saved in: $output_file"
      echo "[INFO] Re-run with --verbose to print full evidence to the terminal."
    fi
    echo
    echo "## Automated Verdict"
  } | tee -a "$output_file"

  local egress_present=false pod_seen=false snat_seen=false synack_seen=false
  local arp_count="" tcpdump_available=false conntrack_available=false
  grep -q '^egress_ip_present=true$' "$remote_output" && egress_present=true
  grep -q '^tcpdump_available=true$' "$remote_output" && tcpdump_available=true
  grep -q '^conntrack_available=true$' "$remote_output" && conntrack_available=true
  arp_count=$(awk -F= '/^arp_unique_response_macs=/{print $2; exit}' "$remote_output")

  if grep -E "${pod_ip//./\\.}([.:][0-9]+)?[[:space:]]*>[[:space:]]*${dst//./\\.}[.:]${port}" "$remote_output" >/dev/null 2>&1; then
    pod_seen=true
  fi
  if grep -E "${egress_ip//./\\.}[.:][0-9]+[[:space:]]*>[[:space:]]*${dst//./\\.}[.:]${port}" "$remote_output" >/dev/null 2>&1; then
    snat_seen=true
  fi
  if grep -E "${dst//./\\.}[.:]${port}[[:space:]]*>[[:space:]]*${egress_ip//./\\.}[.:][0-9]+.*Flags[[:space:]]*\[S\.\]" "$remote_output" >/dev/null 2>&1; then
    synack_seen=true
  elif grep -E "src=${dst//./\\.}.*dst=${egress_ip//./\\.}" "$remote_output" >/dev/null 2>&1; then
    synack_seen=true
  fi

  {
    [[ "$egress_present" == true ]] && echo "[PASS] Egress IP is present on the selected Egress Node." || echo "[FAIL] Egress IP is not present on the selected Egress Node."

    if [[ -n "$arp_count" && "$arp_count" =~ ^[0-9]+$ && "$arp_count" -ge 1 ]]; then
      echo "[CRITICAL] ARP DAD probe received response MAC(s) for the Egress IP. Duplicate ownership or proxy-ARP response is strongly suspected."
    elif [[ -n "$arp_count" && "$arp_count" =~ ^[0-9]+$ && "$arp_count" -eq 0 ]]; then
      echo "[INFO] ARP DAD duplicate probe received 0 response MACs. No duplicate ARP evidence was observed, but ARP alone cannot prove absence of duplication in overlay/proxy-ARP environments."
    elif [[ -n "$arp_count" ]]; then
      echo "[WARN] ARP duplicate probe result could not be classified cleanly: arp_unique_response_macs=$arp_count"
    else
      echo "[WARN] Duplicate-IP ARP evidence was unavailable."
    fi

    if ((pod_rc == 0)); then
      echo "[PASS] TCP connectivity from ${namespace}/${pod_name} to ${dst}:${port} succeeded."
    else
      echo "[FAIL] TCP connectivity from ${namespace}/${pod_name} to ${dst}:${port} failed (rc=$pod_rc)."
    fi

    if [[ "$tcpdump_available" == true ]]; then
      [[ "$pod_seen" == true ]] && echo "[PASS] Pod-originated traffic was observed on the Egress Node." || echo "[WARN] The Pod IP was not observed in tcpdump; local CNI/NAT processing may hide it or traffic may use a different Egress Node."
      [[ "$snat_seen" == true ]] && echo "[PASS] Outbound traffic with source Egress IP ${egress_ip} was observed." || echo "[FAIL] Expected SNAT source ${egress_ip} was not observed on the external interface."
      [[ "$synack_seen" == true ]] && echo "[PASS] Return traffic to Egress IP ${egress_ip} was observed." || echo "[WARN] Return traffic to Egress IP ${egress_ip} was not positively identified."
    else
      echo "[WARN] tcpdump evidence unavailable; SNAT and return-path verification could not be completed."
    fi

    [[ "$conntrack_available" == true ]] || echo "[WARN] conntrack evidence unavailable; the CNI may use another dataplane or the command/permission is missing."
    echo "[INFO] Evidence report: $output_file"
  } | tee -a "$output_file"

  rm -rf "$work_dir"

  if ((pod_rc != 0)) || [[ "$egress_present" != true ]] || [[ "$snat_seen" != true ]]; then
    return 2
  fi
  if [[ -n "$arp_count" && "$arp_count" =~ ^[0-9]+$ && "$arp_count" -ge 1 ]]; then
    return 3
  fi
  return 0
}

run_refresh() {
  local requested="${1:-}"
  if [[ -z "$requested" ]]; then
    rm -rf "$K8S_DO_CACHE_DIR/nodes" "$K8S_DO_CACHE_DIR/assets" "$K8S_DO_CACHE_DIR/clusters.tsv"
    mkdir -p "$K8S_DO_CACHE_DIR/nodes" "$K8S_DO_CACHE_DIR/assets"
    chmod 700 "$K8S_DO_CACHE_DIR/nodes" "$K8S_DO_CACHE_DIR/assets" 2>/dev/null || true
    log_info "All k8s-do caches were cleared."
    return 0
  fi

  # [개선 v4.2.0] 캐시를 지우기만 하지 않고 새 목록까지 받아 온다.
  # 이전에는 refresh 직후 Tab 후보가 비어 있었다. 조회에 실패하면 기존 캐시를 남긴다.
  resolve_cluster "$requested" || return 1
  local asset
  asset="$K8S_DO_CACHE_DIR/assets/$(safe_cache_name "$CLUSTER_REF").kubeconfig"
  [[ ! -f "$asset" ]] || touch -t 197001020000 "$asset"   # 만료로 표시해 다시 받게 한다
  K8S_DO_ALLOW_STALE=false
  load_node_rows "$requested" || return 1
  log_info "Refreshed $CLUSTER_REF: ${#NODE_ROWS[@]} node(s)."
}

run_nodes() {
  load_node_rows "$1" || return 1
  echo "Cluster: $CLUSTER_REF"
  print_nodes_table
  save_node_index
}

run_interactive_cluster() {
  local cluster="$1"
  load_node_rows "$cluster"
  local selected
  selected=$(select_node_interactively) || return $?
  run_ssh "$cluster" "$selected"
}

completion_clusters() {
  list_all_cluster_refs
}

completion_node_values() {
  local cluster="$1"
  load_node_rows_cache_only "$cluster" 2>/dev/null || return 0
  local row name ip ready unsched version
  for row in "${NODE_ROWS[@]}"; do
    IFS=$'\t' read -r name ip ready unsched version <<<"$row"
    # Bash completion inserts only node names by default.
    # Direct IP input is still supported by resolve_node_target(), but IPs are not
    # emitted as separate completion candidates because long node names and IPs
    # mixed together make completion noisy.
    [[ -n "$name" ]] && printf '%s\n' "$name"
  done | sort -u
}

completion_nodes_plain() {
  local cluster="$1"
  [[ -n "$cluster" ]] || return 0

  load_node_rows_cache_only "$cluster" 2>/dev/null || return 0

  local row name ip ready unsched version
  for row in "${NODE_ROWS[@]}"; do
    IFS=$'\t' read -r name ip ready unsched version <<<"$row"
    [[ -n "$name" && "$name" != "NODE" ]] && printf '%s\n' "$name"
  done | sort -u
}

completion_nodes_table() {
  local cluster="$1"
  [[ -n "$cluster" ]] || return 0

  load_node_rows "$cluster" 2>/dev/null || return 0
  save_node_index

  local row name ip ready unsched version status scheduling
  printf '%-5s %-55s %-16s %-10s %-12s %s\n' "INDEX" "NODE" "INTERNAL-IP" "STATUS" "SCHEDULING" "VERSION"
  printf '%-5s %-55s %-16s %-10s %-12s %s\n' "-----" "----" "-----------" "------" "----------" "-------"

  local i=0
  for row in "${NODE_ROWS[@]}"; do
    IFS=$'\t' read -r name ip ready unsched version <<<"$row"
    ((i += 1))
    [[ "$ready" == "True" ]] && status="Ready" || status="NotReady"
    [[ "$unsched" == "true" ]] && scheduling="Disabled" || scheduling="Enabled"
    printf '%-5s %-55s %-16s %-10s %-12s %s\n' \
      "$i" "$name" "${ip:--}" "$status" "$scheduling" "$version"
  done
}

# Backward-compatible name. In v3.2.2, __complete nodes is machine-readable.
completion_nodes() {
  completion_nodes_plain "$@"
}

# v3 명령 분기. v4.0.0부터 lib/commands/dispatch.sh가 대신하며 이 함수는 호출되지 않는다.
main() {
  (($# > 0)) || { show_usage; return 1; }

  case "$1" in
    list)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_list; return 0; fi
      (($# == 1)) || { show_help_list; return 1; }
      require_core_commands
      print_cluster_list
      ;;
    nodes)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_nodes; return 0; fi
      (($# == 2)) || { show_help_nodes; return 1; }
      require_core_commands
      run_nodes "$2"
      ;;
    ssh)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_ssh; return 0; fi
      (($# == 3)) || { show_help_ssh; return 1; }
      require_core_commands
      run_ssh "$2" "$3"
      ;;
    check)
      shift
      if [[ "${1:-}" == "--help" || "${1:-}" == "-h" || "${1:-}" == "help" ]]; then
        if command -v "$K8S_CHECK_BIN" >/dev/null 2>&1; then
          "$K8S_CHECK_BIN" --help
        else
          show_help_check
        fi
        return 0
      fi
      run_check "$@"
      ;;
    exec)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_exec; return 0; fi
      (($# >= 5)) || { show_help_exec; return 1; }
      require_core_commands
      run_exec "$2" "$3" "${@:4}"
      ;;
    doctor)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_doctor; return 0; fi
      (($# >= 3)) || { show_help_doctor; return 1; }
      require_core_commands
      run_doctor "$2" "$3" "${@:4}"
      ;;
    egress-check)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then
        show_help_egress_check
        return 0
      fi
      (($# >= 5)) || { show_help_egress_check; return 1; }
      require_core_commands
      run_egress_check "$2" "$3" "${@:4}"
      ;;
    refresh)
      if [[ "${2:-}" == "--help" || "${2:-}" == "-h" || "${2:-}" == "help" ]]; then show_help_refresh; return 0; fi
      (($# <= 2)) || { show_help_refresh; return 1; }
      require_core_commands
      run_refresh "${2:-}"
      ;;
    version)
      echo "k8s-do $VERSION"
      ;;
    -h|--help|help)
      show_command_help "${2:-}"
      ;;
    __complete)
      case "${2:-}" in
        clusters) completion_clusters ;;
        # Machine-readable values used by Bash completion insertion.
        nodes) [[ -n "${3:-}" ]] && completion_nodes_plain "$3" ;;
        node-values) [[ -n "${3:-}" ]] && completion_node_values "$3" ;;
        # Human-readable helper table. The completion wrapper prints this to /dev/tty.
        node-table) [[ -n "${3:-}" ]] && completion_nodes_table "$3" ;;
      esac
      ;;
    *)
      log_error "Unknown command or removed legacy SSH form: $1"
      log_error "Use: k8s-do ssh <cluster> <node-name|node-ip|index>"
      show_usage
      return 1
      ;;
  esac
}

# Sourced by the modular v4 entrypoint. Do not dispatch from this compatibility runtime.
