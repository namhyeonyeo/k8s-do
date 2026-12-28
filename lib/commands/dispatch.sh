#!/usr/bin/env bash
# [개선 v4.0.0] 명령 분기를 런타임에서 분리했다. 새 명령은 여기에 한 줄로 등록한다.
#   doctor는 클러스터 전체 점검, node-diagnose는 노드 한 대 진단으로 역할을 나눴다.
#   `k8s-do <cluster> <node>` 형식은 명령 이름과 혼동되어 거부한다.
# [개선 v4.1.0] certs 추가.
k8s_do_dispatch() {
  (($#)) || { show_v4_usage; return 1; }
  local command="$1"; shift
  case "$command" in
    list) (($# == 0)) || return 2; require_core_commands; print_cluster_list ;;
    nodes) (($# == 1)) || { show_help_nodes; return 2; }; require_core_commands; run_nodes "$1" ;;
    ssh) (($# == 2)) || { show_help_ssh; return 2; }; require_core_commands; run_ssh "$1" "$2" ;;
    check) run_check "$@" ;;
    doctor) run_cluster_doctor "$@" ;;
    certs) run_certs "$@" ;;
    node-diagnose) run_node_diagnose "$@" ;;
    popeye) run_popeye "$@" ;;
    preflight) run_preflight "$@" ;;
    exec) (($# >= 4)) || { show_help_exec; return 2; }; require_core_commands; run_exec "$@" ;;
    egress-check) (($# >= 4)) || { show_help_egress_check; return 2; }; require_core_commands; run_egress_check "$@" ;;
    refresh) (($# <= 1)) || return 2; require_core_commands; run_refresh "${1:-}" ;;
    version) echo "k8s-do $VERSION" ;;
    help|-h|--help)
      case "${1:-}" in
        doctor) show_v4_doctor_help ;; node-diagnose) show_node_diagnose_help ;; certs) show_certs_help ;;
        ssh) show_help_ssh ;; check) show_help_check ;; egress-check) show_help_egress_check ;;
        *) show_v4_usage ;;
      esac ;;
    __complete)
      case "${1:-}" in
        clusters) completion_clusters ;; nodes) [[ -n "${2:-}" ]] && completion_nodes_plain "$2" ;;
        node-values) [[ -n "${2:-}" ]] && completion_node_values "$2" ;;
        node-table) [[ -n "${2:-}" ]] && completion_nodes_table "$2" ;;
      esac ;;
    *) log_error "Unknown command or removed legacy SSH form: $command"; log_error "Use: k8s-do ssh <cluster> <node>"; return 2 ;;
  esac
}
