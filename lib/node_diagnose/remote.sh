# shellcheck shell=bash
# [개선 v4.0.0] SSH로 수집하는 항목. 항목별 함수라 --scope로 골라 실행할 수 있다.
node_remote() { "$SSH_BIN" "${SSH_ARGS[@]}" "${K8S_DO_USER}@${TARGET_NODE_IP}" "$1" 2>&1 || true; }
node_module_system() { echo '## System'; node_remote "hostname -f 2>/dev/null || hostname; date -Is; uptime; free -m; cat /proc/pressure/{cpu,memory,io} 2>/dev/null || true"; }
node_module_network() { echo '## Network'; node_remote "ip -br addr; ip route; ip -6 route 2>/dev/null || true; ip neigh; ss -s 2>/dev/null || true"; }
node_module_storage() { echo '## Storage'; node_remote "df -hT; df -ih; lsblk -f 2>/dev/null || true"; }
node_module_kubelet() { echo '## Kubelet'; node_remote "systemctl is-active kubelet 2>/dev/null || true; sudo -n journalctl -u kubelet --since '-$NODE_DIAGNOSE_SINCE' -p warning --no-pager -n 300 2>/dev/null || journalctl -u kubelet --since '-$NODE_DIAGNOSE_SINCE' -p warning --no-pager -n 300 2>/dev/null || true"; }
node_module_runtime() { echo '## Container Runtime'; node_remote "systemctl is-active containerd 2>/dev/null || true; sudo -n crictl info 2>/dev/null | head -n 100 || true; sudo -n crictl ps -a 2>/dev/null | head -n 150 || true"; }
node_module_kernel() { echo '## Kernel'; node_remote "uname -a; sudo -n dmesg --level=err,warn 2>/dev/null | tail -n 200 || dmesg --level=err,warn 2>/dev/null | tail -n 200 || true"; }
