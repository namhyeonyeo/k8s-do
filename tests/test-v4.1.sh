#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
stage="$tmp/stage"
mkdir -p "$stage/etc/bash_completion.d/k8s-do"
if env -u K8S_DO_DATA_DIR DESTDIR="$stage" bash "$root/install.sh" >"$tmp/install.log" 2>&1; then exit 1; fi
grep -q 'Expected a file, found a directory' "$tmp/install.log"
[[ ! -e "$stage/usr/local/bin/k8s-do" ]]
mv -T -- "$stage/etc/bash_completion.d/k8s-do" "$tmp/completion-backup"
env -u K8S_DO_DATA_DIR DESTDIR="$stage" bash "$root/install.sh"
data="$stage/srv/k8s/file/k8s-do"
cli="$stage/usr/local/bin/k8s-do"
[[ $(stat -c %a "$data/config.sh") == 600 && $(stat -c %a "$data/privatekey") == 700 ]]
export K8S_DO_DATA_DIR="$data" XDG_CACHE_HOME="$tmp/cache" XDG_STATE_HOME="$tmp/state"
printf '\n# preserve-me\n' >>"$data/config.sh"
env -u K8S_DO_DATA_DIR DESTDIR="$stage" bash "$root/install.sh"
grep -q preserve-me "$data/config.sh"
[[ $("$cli" version) == 'k8s-do 4.2.0' ]]
source "$stage/etc/bash_completion.d/k8s-do"
declare -F _k8s_do_completion >/dev/null
COMP_WORDS=(k8s-do ce); COMP_CWORD=1; _k8s_do_completion
[[ ${COMPREPLY[0]} == certs ]]

install -m 0600 /dev/null "$data/kubeconfigs/demo.conf"
install -m 0600 /dev/null "$data/privatekey/demo.pem"
cp "$root/tests/fixtures/"{mock-kubectl,mock-ssh} "$tmp/"
chmod +x "$tmp/"{mock-kubectl,mock-ssh}
export KUBECTL_BIN="$tmp/mock-kubectl" SSH_BIN="$tmp/mock-ssh"
"$cli" certs --help >/dev/null
run_expect() {
  local expected=$1 actual=0; shift
  "$cli" certs "$@" >"$tmp/result" || actual=$?
  [[ "$actual" == "$expected" ]]
}
run_expect 3 demo --format csv --report "$tmp/report.csv"
grep -q '"cp-1","apiserver","cert",.*"EXPIRED"' "$tmp/result"
grep -q '"cp-2","-","node","-","-","UNCHECKED"' "$tmp/result"
! grep -q worker "$tmp/result"
cmp "$tmp/result" "$tmp/report.csv"
[[ $(stat -c %a "$tmp/report.csv") == 600 ]]
run_expect 2 demo --node 2
grep -q EXPIRED "$tmp/result"
run_expect 3 demo --node worker
run_expect 64 demo --warn-days 3 --critical-days 7
run_expect 3 demo --node cp-1 --report "$tmp/report.csv"
MOCK_CERT_MODE=missing run_expect 3 demo --node cp-1
grep -q MISSING "$tmp/result"
MOCK_CERT_MODE=invalid run_expect 3 demo --node cp-1
grep -q UNCHECKED "$tmp/result"
MOCK_CERT_MODE=warn run_expect 1 demo --node cp-1 --format csv
grep -q '"WARN"' "$tmp/result"
MOCK_CERT_MODE=critical run_expect 2 demo --node cp-1
grep -q CRITICAL "$tmp/result"
MOCK_CERT_MODE=ok run_expect 0 demo --node cp-1
grep -q ' KST ' "$tmp/result"
echo 'v4.1 installer, completion and certs tests: PASS'
