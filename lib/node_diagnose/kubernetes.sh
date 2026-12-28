# shellcheck shell=bash
# [개선 v4.0.0] API에서 보이는 노드 상태, 배치된 Pod, 이벤트.
node_module_kubernetes() {
  echo '## Kubernetes'
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" describe node "$TARGET_NODE_NAME" 2>&1 || true
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get pods -A --field-selector "spec.nodeName=$TARGET_NODE_NAME" -o wide 2>&1 || true
  "$KUBECTL_BIN" --kubeconfig "$KUBECONFIG_PATH" get events -A --field-selector "involvedObject.kind=Node,involvedObject.name=$TARGET_NODE_NAME" --sort-by=.lastTimestamp 2>&1 || true
}
