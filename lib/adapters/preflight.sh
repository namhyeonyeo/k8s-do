#!/usr/bin/env bash
# [개선 v4.0.0] Replicated Troubleshoot preflight 선택 연결.
# 환경별 점검 기준은 코드가 아니라 profiles/preflight/*.yaml에 둔다.
run_preflight() {
  local binary="${PREFLIGHT_BIN:-preflight}" profile=common
  while (($#)); do case "$1" in
    --profile) profile="${2:-}"; shift 2 ;; -h|--help) echo 'Usage: k8s-do preflight [--profile common|vks|ako|powerstore] [preflight flags...]'; return 0 ;; *) break ;; esac; done
  case "$profile" in common|vks|ako|powerstore) ;; *) log_error "Unknown preflight profile: $profile"; return 3 ;; esac
  command -v "$binary" >/dev/null 2>&1 || { log_error "Replicated Troubleshoot preflight is optional and was not found: $binary"; log_error "Install it or set PREFLIGHT_BIN."; return 127; }
  "$binary" "$K8S_DO_ROOT/profiles/preflight/$profile.yaml" "$@"
}
