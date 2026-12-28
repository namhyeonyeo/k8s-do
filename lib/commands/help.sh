#!/usr/bin/env bash
# [개선 v4.0.0] v4에서 의미가 바뀐 명령의 도움말을 따로 관리한다.
show_v4_usage() {
  cat <<'EOF'
Usage:
  k8s-do list
  k8s-do nodes <cluster>
  k8s-do ssh <cluster> <node-name|node-ip|index>
  k8s-do check [k8s-check arguments...]
  k8s-do doctor [-n namespace|-A] [-o text|yaml|json] [--report file]
  k8s-do certs <cluster> [--node target] [--warn-days N] [--critical-days N] [--format text|csv] [--report file]
  k8s-do node-diagnose <cluster> <node> [--scope list] [--since duration] [--report file]
  k8s-do popeye [popeye arguments...]
  k8s-do preflight [--profile common|vks|ako|powerstore] [arguments...]
  k8s-do exec <cluster> <node> -- '<remote command>'
  k8s-do egress-check <cluster> <node> [options]
  k8s-do refresh [cluster]
  k8s-do version

Node login is available only through `k8s-do ssh`. The removed
`k8s-do <cluster> <node>` form is rejected.
EOF
}
show_v4_doctor_help() {
  cat <<'EOF'
Usage: k8s-do doctor [-n namespace | -A] [-o text|yaml|json] [--report file]

Read-only scan of the active kube-context. Checks nodes, pods, controllers,
Jobs, PVCs, Services/EndpointSlices and Warning events. It never performs SSH
or mutating API calls. Exit: 0 healthy/info, 1 warnings, 2 errors, 3 usage.
EOF
}
show_node_diagnose_help() {
  cat <<'EOF'
Usage: k8s-do node-diagnose <cluster> <node> [options]

  --scope LIST   Default: summary,kubernetes,kubelet
                 summary,kubernetes,system,network,storage,kubelet,
                 runtime,kernel,all
  --since VALUE  Journal lookback (default: 30m)
  --report FILE  Report file (alias: --output)
  -o FORMAT      text (node reports)
EOF
}
