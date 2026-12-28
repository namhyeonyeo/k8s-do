#!/usr/bin/env bash
# [개선 v4.0.0] doctor를 노드 증거 수집에서 클러스터 상태 점검으로 다시 만들었다.
#   - 현재 kube-context를 kubectl get으로만 조회한다 (SSH와 변경 작업 없음)
#   - 결과를 공통 형식(심각도/분류/대상/원인/권장 조치)으로 모아 text, yaml, json으로 출력한다
#   - 종료 코드: 0 정상, 1 경고, 2 오류, 3 사용법 오류

doctor_add() {
  local severity="$1" category="$2" namespace="$3" kind="$4" name="$5" reason="$6" message="$7" recommendation="$8"
  message=${message//$'\t'/ }; message=${message//$'\n'/ }
  recommendation=${recommendation//$'\t'/ }; recommendation=${recommendation//$'\n'/ }
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$severity" "$category" "${namespace:--}" "$kind" "$name" "$reason" "$message" "$recommendation" >>"$DOCTOR_FINDINGS"
}

# 권한이 없는 리소스는 점검 전체를 중단하지 않고 SKIP으로 남긴다.
doctor_get() {
  local category="$1" resource="$2" output="$3"; shift 3
  if ! "$KUBECTL_BIN" "$@" get "$resource" -o json --request-timeout="${KUBECTL_REQUEST_TIMEOUT:-10s}" >"$output" 2>"$output.err"; then
    doctor_add SKIP "$category" - API "$resource" AccessFailed "$(<"$output.err")" "Verify RBAC and API availability"
    return 1
  fi
}

doctor_scan_nodes() {
  local f="$DOCTOR_TMP/nodes.json"; doctor_get node nodes "$f" || return 0
  while IFS=$'\t' read -r sev name reason msg; do doctor_add "$sev" node - Node "$name" "$reason" "$msg" "Inspect node conditions and kubelet"; done < <(
    jq -r '.items[] | . as $n | ([.status.conditions[]? | select((.type=="Ready" and .status!="True") or (.type!="Ready" and .status=="True"))] | .[]) as $c | [if $c.type=="Ready" then "ERROR" else "WARN" end,$n.metadata.name,($c.type+":"+$c.reason),$c.message] | @tsv' "$f")
}

doctor_scan_pods() {
  local f="$DOCTOR_TMP/pods.json"; doctor_get pod pods "$f" "${DOCTOR_SCOPE[@]}" || return 0
  while IFS=$'\t' read -r sev ns name reason msg; do doctor_add "$sev" pod "$ns" Pod "$name" "$reason" "$msg" "Inspect pod describe, events and logs"; done < <(
    jq -r '.items[] | select(.status.phase!="Succeeded") | . as $p |
      ([.status.containerStatuses[]?,.status.initContainerStatuses[]?] | map(select(.state.waiting.reason? or .state.terminated.reason?)) | .[0]) as $c |
      (($c.state.waiting.reason // $c.state.terminated.reason // (if .status.phase=="Pending" then "Pending" elif .status.phase=="Failed" then "Failed" else empty end))) as $r |
      select($r != null and $r != "Completed") |
      [if ($r=="CrashLoopBackOff" or $r=="ImagePullBackOff" or $r=="ErrImagePull" or $p.status.phase=="Failed") then "ERROR" else "WARN" end,
       $p.metadata.namespace,$p.metadata.name,$r,(($c.state.waiting.message // $c.state.terminated.message // ("phase="+$p.status.phase))|tostring)] | @tsv' "$f")
}

doctor_scan_workloads() {
  local kind desired available f
  for kind in deployment replicaset statefulset daemonset; do
    f="$DOCTOR_TMP/$kind.json"; doctor_get workload "$kind" "$f" "${DOCTOR_SCOPE[@]}" || continue
    while IFS=$'\t' read -r ns name want have; do
      doctor_add WARN workload "$ns" "$kind" "$name" ReplicasUnavailable "desired=$want available=$have" "Inspect rollout, pods and events"
    done < <(jq -r --arg k "$kind" '.items[] | (if $k=="daemonset" then (.status.desiredNumberScheduled//0) else (.spec.replicas//1) end) as $w | (if $k=="statefulset" then (.status.readyReplicas//0) elif $k=="daemonset" then (.status.numberAvailable//0) else (.status.availableReplicas//0) end) as $h | select($h<$w) | [.metadata.namespace,.metadata.name,$w,$h]|@tsv' "$f")
  done
  f="$DOCTOR_TMP/jobs.json"; doctor_get workload jobs "$f" "${DOCTOR_SCOPE[@]}" || return 0
  while IFS=$'\t' read -r ns name failed; do doctor_add ERROR workload "$ns" Job "$name" JobFailed "failed pods=$failed" "Inspect Job pods and logs"; done < <(jq -r '.items[]|select((.status.failed//0)>0)|[.metadata.namespace,.metadata.name,.status.failed]|@tsv' "$f")
}

doctor_scan_storage() {
  local f="$DOCTOR_TMP/pvc.json"; doctor_get storage pvc "$f" "${DOCTOR_SCOPE[@]}" || return 0
  while IFS=$'\t' read -r ns name sc; do doctor_add WARN storage "$ns" PVC "$name" Pending "storageClass=${sc:--}" "Check StorageClass binding mode, provisioner and consumer Pod"; done < <(jq -r '.items[]|select(.status.phase!="Bound")|[.metadata.namespace,.metadata.name,(.spec.storageClassName//"-")]|@tsv' "$f")
}

# selector가 있는데 준비된 EndpointSlice 주소가 없는 Service를 찾는다.
doctor_scan_services() {
  local sf="$DOCTOR_TMP/services.json" ef="$DOCTOR_TMP/endpointslices.json"
  doctor_get network services "$sf" "${DOCTOR_SCOPE[@]}" || return 0
  doctor_get network endpointslices.discovery.k8s.io "$ef" "${DOCTOR_SCOPE[@]}" || return 0
  while IFS=$'\t' read -r ns name; do doctor_add WARN network "$ns" Service "$name" NoReadyEndpoints "selector-based Service has no ready EndpointSlice address" "Check selector, pod readiness and EndpointSlices"; done < <(
    jq -nr --slurpfile s "$sf" --slurpfile e "$ef" '$s[0].items[] | select((.spec.selector//{}|length)>0) | . as $svc | [$e[0].items[] | select(.metadata.namespace==$svc.metadata.namespace and .metadata.labels["kubernetes.io/service-name"]==$svc.metadata.name) | .endpoints[]? | select(.conditions.ready != false) | .addresses[]?] as $a | select(($a|length)==0) | [$svc.metadata.namespace,$svc.metadata.name]|@tsv')
}

doctor_scan_events() {
  local f="$DOCTOR_TMP/events.json"; doctor_get event events "$f" "${DOCTOR_SCOPE[@]}" || return 0
  while IFS=$'\t' read -r ns kind name reason count msg; do doctor_add WARN event "$ns" "$kind" "$name" "$reason" "count=$count $msg" "Inspect the involved resource"; done < <(jq -r '.items[]|select(.type=="Warning")|[.metadata.namespace,(.involvedObject.kind//"Object"),(.involvedObject.name//"-"),(.reason//"Warning"),(.count//1),(.message//"")]|@tsv' "$f")
}

doctor_render() {
  local format="$1" destination="$2" context="$3" generated="$4" json="$DOCTOR_TMP/report.json"
  jq -Rn --arg context "$context" --arg generated "$generated" '[inputs|split("\t")|{severity:.[0],category:.[1],namespace:.[2],kind:.[3],name:.[4],reason:.[5],message:.[6],recommendation:.[7]}] as $f | {apiVersion:"k8s-do/v1",kind:"DoctorReport",metadata:{context:$context,generatedAt:$generated},summary:{pass:([$f[]|select(.severity=="PASS")]|length),info:([$f[]|select(.severity=="INFO")]|length),warn:([$f[]|select(.severity=="WARN")]|length),error:([$f[]|select(.severity=="ERROR")]|length),skip:([$f[]|select(.severity=="SKIP")]|length)},findings:$f}' "$DOCTOR_FINDINGS" >"$json"
  case "$format" in
    json) jq . "$json" >"$destination" ;;
    yaml) if command -v yq >/dev/null 2>&1; then yq -P '.' "$json" >"$destination"; else { echo '# JSON is valid YAML 1.2; install yq for block-style YAML.'; jq . "$json"; } >"$destination"; fi ;;
    text)
      { echo "k8s-do doctor | context=$context | generated=$generated"; printf '%-6s %-10s %-18s %-16s %s\n' STATUS CATEGORY NAMESPACE RESOURCE REASON; printf '%s\n' '------ ---------- ------------------ ---------------- --------------------------------'; awk -F '\t' '{printf "%-6s %-10s %-18s %-16s %s/%s: %s\n",$1,$2,$3,$4,$5,$6,$7}' "$DOCTOR_FINDINGS"; echo; jq -r '"Summary: PASS=\(.summary.pass) INFO=\(.summary.info) WARN=\(.summary.warn) ERROR=\(.summary.error) SKIP=\(.summary.skip)"' "$json"; } >"$destination" ;;
  esac
}

run_cluster_doctor() {
  local namespace="" all=false format=text report=""; DOCTOR_SCOPE=()
  while (($#)); do case "$1" in
    -n|--namespace) namespace="${2:-}"; [[ -n "$namespace" ]] || return 3; shift 2 ;;
    -A|--all-namespaces) all=true; shift ;;
    -o|--output) format="${2:-}"; shift 2 ;;
    --report) report="${2:-}"; shift 2 ;;
    -h|--help) show_v4_doctor_help; return 0 ;;
    *) log_error "Unknown doctor option: $1"; return 3 ;;
  esac; done
  [[ "$format" =~ ^(text|yaml|json)$ ]] || { log_error "Output must be text, yaml or json"; return 3; }
  [[ -z "$namespace" || "$all" == false ]] || { log_error "Use either --namespace or --all-namespaces"; return 3; }
  command -v "$KUBECTL_BIN" >/dev/null || { log_error "kubectl not found"; return 127; }
  command -v jq >/dev/null || { log_error "jq is required"; return 127; }
  [[ -n "$namespace" ]] && DOCTOR_SCOPE=(-n "$namespace") || DOCTOR_SCOPE=(-A)
  DOCTOR_TMP=$(mktemp -d "${TMPDIR:-/tmp}/k8s-do-doctor.XXXXXX"); DOCTOR_FINDINGS="$DOCTOR_TMP/findings.tsv"; : >"$DOCTOR_FINDINGS"
  local context generated target
  context=$($KUBECTL_BIN config current-context 2>/dev/null || echo unknown); generated=$(date -Is)
  doctor_scan_nodes; doctor_scan_pods; doctor_scan_workloads; doctor_scan_storage; doctor_scan_services; doctor_scan_events
  [[ -s "$DOCTOR_FINDINGS" ]] || doctor_add PASS summary - Cluster "$context" Healthy "No anomalies detected" "No action required"
  target=${report:-$DOCTOR_TMP/stdout}; doctor_render "$format" "$target" "$context" "$generated"
  [[ -n "$report" ]] && { cat "$report"; log_info "Doctor report saved: $report"; } || cat "$target"
  local errors warnings; errors=$(awk -F '\t' '$1=="ERROR"{n++}END{print n+0}' "$DOCTOR_FINDINGS"); warnings=$(awk -F '\t' '$1=="WARN"{n++}END{print n+0}' "$DOCTOR_FINDINGS")
  ((errors>0)) && return 2; ((warnings>0)) && return 1; return 0
}
