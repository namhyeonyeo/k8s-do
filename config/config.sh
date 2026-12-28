#!/usr/bin/env bash

# =========================================================
# k8s-do v4.2.0 configuration
# =========================================================

K8S_DO_USER="vmware-system-user"
KUBECTL_BIN="${KUBECTL_BIN:-kubectl}"
SSH_BIN="${SSH_BIN:-ssh}"
# [개선 v3.2.6 / v4.0.0] 선택 설치 도구. 설치하지 않아도 나머지 명령은 동작한다.
K8S_CHECK_BIN="${K8S_CHECK_BIN:-k8s-check}"
POPEYE_BIN="${POPEYE_BIN:-popeye}"
PREFLIGHT_BIN="${PREFLIGHT_BIN:-preflight}"

# static | supervisor | hybrid
CLUSTER_DISCOVERY_MODE="${CLUSTER_DISCOVERY_MODE:-static}"

KUBECTL_REQUEST_TIMEOUT="5s"
# [개선 v4.2.0] 노드 캐시는 Tab 자동완성에만 쓴다. 다른 명령은 항상 API에서 조회한다.
NODE_CACHE_TTL=20
# 만료된 캐시를 Tab 입력 때 갱신할지 정한다.
#   auto   : exec/auth-provider 인증을 쓰는 kubeconfig만 제외하고 갱신 (기본)
#   always : 모두 갱신. 인증 플러그인이 입력이나 브라우저 없이 동작할 때만 사용 (예: EKS IAM role)
#   never  : 갱신하지 않음
K8S_DO_COMPLETION_REFRESH="${K8S_DO_COMPLETION_REFRESH:-auto}"
K8S_DO_COMPLETION_TIMEOUT=3
CLUSTER_CACHE_TTL=30
ASSET_CACHE_TTL=300

K8S_DO_CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/k8s-do"
K8S_DO_KNOWN_HOSTS="${XDG_STATE_HOME:-$HOME/.local/state}/k8s-do/known_hosts"

K8S_DO_OPTS=(
  -o IdentitiesOnly=yes
  -o PreferredAuthentications=publickey
  -o PasswordAuthentication=no
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=5
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=2
)

# -----------------------------------------------------------------
# Static cluster auto-discovery
# -----------------------------------------------------------------
# Every regular file directly under STATIC_KUBECONFIG_DIR is discovered.
# The CLI cluster name is derived from the filename:
#   dev-workload.conf       -> dev-workload
#   prod-workload.kubeconfig -> prod-workload
#   stage-workload.yaml     -> stage-workload
#   test-workload           -> test-workload
#
# Recommended convention:
#   kubeconfig : <cluster-name>.conf (or .kubeconfig/.yaml/.yml/no extension)
#   private key: <cluster-name>.pem (or .key/no extension)
#
# This removes the need to maintain CLUSTERS=(...) and a case statement
# whenever a new kubeconfig is added.
# [개선 v4.1.0] K8S_DO_DATA_DIR만 바꾸면 kubeconfig와 개인키 경로가 함께 바뀐다.
STATIC_KUBECONFIG_DIR="${K8S_DO_DATA_DIR:-/srv/k8s/file/k8s-do}/kubeconfigs"
STATIC_PRIVATE_KEY_DIR="${K8S_DO_DATA_DIR:-/srv/k8s/file/k8s-do}/privatekey"

# Optional legacy/fallback mapping.
# Keep these functions only when a cluster cannot follow the filename convention.
# get_cluster_kubeconfig() {
#   case "$1" in
#     special-cluster) echo "/some/other/path/special.conf" ;;
#     *) return 1 ;;
#   esac
# }
#
# get_cluster_private_key() {
#   case "$1" in
#     special-cluster) echo "/some/other/path/special.pem" ;;
#     *) return 1 ;;
#   esac
# }

# -----------------------------------------------------------------
# egress-check defaults
# -----------------------------------------------------------------
FIX_TOOL_NAMESPACE="fix-tool"
FIX_TOOL_POD_PREFIX="fix-tool"
EGRESS_CHECK_TIMEOUT=10
K8S_DO_DOCTOR_DIR="/tmp/k8s-do-doctor"
K8S_DO_EGRESS_DIR="/tmp/k8s-do-egress"
# [개선 v3.2.6] false hides tool/version watermark in generated reports by default.
K8S_DO_SHOW_WATERMARK=false

# -----------------------------------------------------------------
# Supervisor API discovery mode
# -----------------------------------------------------------------
SUPERVISOR_KUBECONFIG="/path/to/supervisor-kubeconfig"
SUPERVISOR_CLUSTER_RESOURCE="clusters.cluster.x-k8s.io"

KUBECONFIG_SECRET_SUFFIX="-kubeconfig"
KUBECONFIG_SECRET_KEY="value"
SSH_SECRET_SUFFIX="-ssh"
SSH_SECRET_KEY="ssh-privatekey"

declare -A CLUSTER_ALIASES=(
  # [dev-workload]="dev-namespace/tkg-example-dev-workload-cluster-001"
)
