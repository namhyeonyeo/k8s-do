# shellcheck shell=bash
# [개선 v4.0.0] 노드 상태와 문제 Pod만 먼저 보여 주는 요약.
node_module_summary() {
  echo '## Summary'
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get node "$TARGET_NODE_NAME" -o wide 2>&1 || true
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get pods -A --field-selector "spec.nodeName=$TARGET_NODE_NAME" --no-headers 2>/dev/null | awk '$4!="Running"&&$4!="Completed"&&$4!="Succeeded"' || true
}
