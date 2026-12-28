#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat >"$TMP/config.sh" <<EOF
K8S_CHECK_BIN="$TMP/k8s-check"
KUBECTL_BIN="$TMP/kubectl"
STATIC_KUBECONFIG_DIR="$TMP/kubeconfigs"
STATIC_PRIVATE_KEY_DIR="$TMP/keys"
K8S_DO_CACHE_DIR="$TMP/cache"
K8S_DO_KNOWN_HOSTS="$TMP/known_hosts"
EOF
mkdir -p "$TMP/kubeconfigs" "$TMP/keys"
cat >"$TMP/k8s-check" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@"
EOF
chmod +x "$TMP/k8s-check"
cat >"$TMP/kubectl" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"config current-context"* ]]; then echo mock-context; exit 0; fi
if [[ "$*" == *"get "* ]]; then echo '{"items":[]}'; exit 0; fi
exit 1
EOF
chmod +x "$TMP/kubectl"
export K8S_DO_CONFIG="$TMP/config.sh"
[[ $($ROOT/bin/k8s-do version) == 'k8s-do 4.1.0' ]]
mapfile -t args < <("$ROOT/bin/k8s-do" check --cluster demo --format json)
[[ ${args[0]} == --cluster && ${args[1]} == demo && ${args[2]} == --format && ${args[3]} == json ]]
if "$ROOT/bin/k8s-do" demo node-1 2>"$TMP/error"; then echo 'legacy SSH syntax unexpectedly succeeded' >&2; exit 1; fi
grep -q 'removed legacy SSH form' "$TMP/error"
"$ROOT/bin/k8s-do" help doctor | grep -q 'Read-only scan'
"$ROOT/bin/k8s-do" help node-diagnose | grep -q 'summary,kubernetes,kubelet'
"$ROOT/bin/k8s-do" doctor -o json >"$TMP/doctor.json"
jq -e '.kind=="DoctorReport" and .metadata.context=="mock-context" and .summary.pass==1' "$TMP/doctor.json" >/dev/null
echo 'v4 dispatch tests: PASS'
