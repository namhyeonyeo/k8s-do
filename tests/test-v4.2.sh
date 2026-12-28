#!/usr/bin/env bash
# 노드 롤링 업데이트 뒤에 refresh 없이 새 노드가 조회되는지 확인한다.
set -Eeuo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
trap 'echo "FAIL at line $LINENO" >&2' ERR
cli="$root/bin/k8s-do"
mkdir -p "$tmp/kubeconfigs" "$tmp/keys"
touch "$tmp/kubeconfigs/demo.conf" "$tmp/keys/demo.pem"
printf 'users:\n- name: eks\n  user:\n    exec:\n      command: aws\n' >"$tmp/kubeconfigs/eks.conf"
touch "$tmp/keys/eks.pem"

cat >"$tmp/kubectl" <<'MOCK'
#!/usr/bin/env bash
dir=$(dirname "$0")
echo call >>"$dir/calls"
[[ ! -f "$dir/hang" ]] || sleep 30
[[ ! -f "$dir/down" ]] || { echo 'error: You must be logged in to the server (Unauthorized)' >&2; exit 1; }
cat "$dir/nodes.tsv"
MOCK
printf '#!/usr/bin/env bash\necho "SSH ${!#}"\n' >"$tmp/ssh"
chmod +x "$tmp/kubectl" "$tmp/ssh"
cat >"$tmp/config.sh" <<CFG
KUBECTL_BIN="$tmp/kubectl"
SSH_BIN="$tmp/ssh"
STATIC_KUBECONFIG_DIR="$tmp/kubeconfigs"
STATIC_PRIVATE_KEY_DIR="$tmp/keys"
K8S_DO_CACHE_DIR="$tmp/cache"
K8S_DO_KNOWN_HOSTS="$tmp/known_hosts"
K8S_DO_COMPLETION_TIMEOUT=1
CFG
export K8S_DO_CONFIG="$tmp/config.sh"
unset K8S_DO_COMPLETION_REFRESH K8S_DO_ALLOW_STALE

nodes() { : >"$tmp/nodes.tsv"; local n; for n; do printf '%s\t10.0.0.%s\tTrue\tfalse\tv1.33\n' "$n" "${n##*-}" >>"$tmp/nodes.tsv"; done; }
expire() { find "$tmp/cache/nodes" -type f ! -name '*.index' -exec touch -d '1 day ago' {} +; }
fails() { if "$@" >"$tmp/out" 2>&1; then return 1; fi; }

nodes old-1 old-2
"$cli" nodes demo >/dev/null
nodes new-3 new-4

# 캐시 TTL 안에서도 새 노드로 접속하고, 사라진 노드는 접속하지 않는다.
[[ $("$cli" ssh demo new-3 2>/dev/null) == *@10.0.0.3 ]]
fails "$cli" ssh demo old-1
grep -q 'may have been replaced' "$tmp/out"; grep -q new-4 "$tmp/out"; ! grep -q '^SSH' "$tmp/out"
echo '[PASS] ssh uses current nodes within the cache TTL'

# 번호는 마지막으로 본 표 기준이다. 그 노드가 교체됐으면 다른 노드로 가지 않는다.
nodes old-1 old-2; "$cli" nodes demo >/dev/null
nodes old-2 new-3
[[ $("$cli" ssh demo 2 2>/dev/null) == *@10.0.0.2 ]]
fails "$cli" ssh demo 1
! grep -q '^SSH' "$tmp/out"
[[ $("$cli" ssh demo 1 2>/dev/null) == *@10.0.0.2 ]]   # 실패하며 다시 보여 준 표 기준
echo '[PASS] index refers to the last table shown'

# Tab: 만료된 캐시는 자동으로 갱신하고, 만료 전에는 API를 부르지 않는다.
nodes new-3 new-4; expire
[[ $("$cli" __complete node-values demo) == $'new-3\nnew-4' ]]
: >"$tmp/calls"; "$cli" __complete node-values demo >/dev/null
[[ ! -s "$tmp/calls" ]]
echo '[PASS] completion refreshes an expired cache'

# Tab: exec 인증 kubeconfig는 자동 갱신하지 않고, always로 켤 수 있다.
"$cli" nodes eks >/dev/null; nodes new-5; expire; : >"$tmp/calls"
[[ $("$cli" __complete node-values eks) == $'new-3\nnew-4' && ! -s "$tmp/calls" ]]
[[ $(K8S_DO_COMPLETION_REFRESH=always "$cli" __complete node-values eks) == new-5 ]]
echo '[PASS] completion skips exec-auth kubeconfigs by default'

# Tab: API가 응답하지 않아도 제한 시간 뒤 기존 후보를 보여 주고 바로 재시도하지 않는다.
touch "$tmp/hang"; expire; start=$SECONDS
[[ $("$cli" __complete node-values demo) == $'new-3\nnew-4' ]]
: >"$tmp/calls"; "$cli" __complete node-values demo >/dev/null
[[ ! -s "$tmp/calls" ]]; ((SECONDS - start < 10))
rm "$tmp/hang"
echo '[PASS] completion is bounded when the API hangs'

# API 실패: 원래 오류를 보여 주고 중단한다. 명시적으로 허용할 때만 캐시를 쓴다.
touch "$tmp/down"
for command in 'nodes demo' 'ssh demo new-3' 'refresh demo'; do
  # shellcheck disable=SC2086
  fails "$cli" $command
  grep -q Unauthorized "$tmp/out"; ! grep -q '^SSH' "$tmp/out"
done
[[ $(K8S_DO_ALLOW_STALE=true "$cli" ssh demo new-3 2>/dev/null) == *@10.0.0.3 ]]
rm "$tmp/down"
echo '[PASS] API failure is reported, cache only on opt-in'

# refresh는 새 목록까지 받아 온다. 정상 응답한 노드 0개는 옛 노드로 대체하지 않는다.
nodes new-6; "$cli" refresh demo 2>/dev/null
[[ $(K8S_DO_COMPLETION_REFRESH=never "$cli" __complete node-values demo) == new-6 ]]
nodes; "$cli" nodes demo >"$tmp/out" 2>&1
grep -q 'has no nodes' "$tmp/out"; ! grep -q new-6 "$tmp/out"
echo '[PASS] refresh loads current nodes, empty clusters stay empty'
