#!/usr/bin/env bash
# [개선 v4.0.0] Popeye가 설치된 환경에서만 쓰는 선택 연결. 없으면 설치 안내 후 127로 끝난다.
run_popeye() {
  local binary="${POPEYE_BIN:-popeye}"
  command -v "$binary" >/dev/null 2>&1 || { log_error "Popeye is optional and was not found: $binary"; log_error "Install Popeye or set POPEYE_BIN."; return 127; }
  "$binary" "$@"
}
