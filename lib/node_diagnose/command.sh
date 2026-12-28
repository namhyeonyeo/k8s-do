#!/usr/bin/env bash
# [개선 v4.0.0] v3 doctor의 노드 진단을 node-diagnose로 옮기고 범위를 나눴다.
#   v3는 항상 전부 수집했다. 이제 --scope로 필요한 항목만, --since로 필요한 기간만 수집한다.
source "$K8S_DO_ROOT/lib/node_diagnose/summary.sh"
source "$K8S_DO_ROOT/lib/node_diagnose/kubernetes.sh"
source "$K8S_DO_ROOT/lib/node_diagnose/remote.sh"

run_node_diagnose() {
  [[ "${1:-}" == -h || "${1:-}" == --help ]] && { show_node_diagnose_help; return 0; }
  (($# >= 2)) || { show_node_diagnose_help; return 3; }
  local cluster="$1" target="$2" scopes="summary,kubernetes,kubelet" report="" format=text; shift 2
  NODE_DIAGNOSE_SINCE=30m
  while (($#)); do case "$1" in
    --scope) scopes="${2:-}"; shift 2 ;; --since) NODE_DIAGNOSE_SINCE="${2:-}"; shift 2 ;;
    --report|--output) report="${2:-}"; shift 2 ;; -o|--format) format="${2:-}"; shift 2 ;;
    -h|--help) show_node_diagnose_help; return 0 ;; *) log_error "Unknown node-diagnose option: $1"; return 3 ;;
  esac; done
  [[ "$format" == text ]] || { log_error "node-diagnose currently supports only text"; return 3; }
  [[ "$NODE_DIAGNOSE_SINCE" =~ ^[0-9]+(s|m|h|d)$ ]] || { log_error "Invalid --since: $NODE_DIAGNOSE_SINCE"; return 3; }
  [[ "$scopes" == all ]] && scopes=summary,kubernetes,system,network,storage,kubelet,runtime,kernel
  local item; IFS=',' read -ra items <<<"$scopes"
  for item in "${items[@]}"; do [[ "$item" =~ ^(summary|kubernetes|system|network|storage|kubelet|runtime|kernel)$ ]] || { log_error "Invalid scope: $item"; return 3; }; done
  require_core_commands; prepare_connection "$cluster" "$target"
  [[ -n "$report" ]] || report="${K8S_DO_DOCTOR_DIR}/node-diagnose-$(safe_cache_name "$CLUSTER_REF")-$(safe_cache_name "$TARGET_NODE_NAME")-$(date +%Y%m%d-%H%M%S).log"
  mkdir -p "$(dirname "$report")"
  { echo '# k8s-do node-diagnose'; echo "timestamp=$(date -Is)"; echo "cluster=$CLUSTER_REF"; echo "node=$TARGET_NODE_NAME"; echo "ip=$TARGET_NODE_IP"; echo "scopes=$scopes"; echo; for item in "${items[@]}"; do "node_module_$item"; echo; done; } | tee "$report"
  log_info "Node diagnosis report saved: $report"
}
