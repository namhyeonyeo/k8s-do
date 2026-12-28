#!/usr/bin/env bash
# [개선 v4.1.0] 설치 스크립트를 다시 썼다.
#   - 기존 config.sh를 보존한다. v3.2.5는 백업 후 기본값으로 교체했다
#   - 설치 전에 경로 충돌(파일 자리에 디렉터리, 심볼릭 링크)을 검사하고 충돌하면 아무것도 바꾸지 않는다
#   - DESTDIR로 임시 경로에 설치해 볼 수 있다
#   - 공개 저장소의 bin/, completion/, config/ 구조에서 바로 설치된다 (v3.2.5는 경로가 맞지 않아 실패했다)
set -euo pipefail

src="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stage="${DESTDIR:-}"
[[ -z "$stage" || ( "$stage" == /* && -d "$stage" && "$stage" != / ) ]] || {
  echo '[ERROR] DESTDIR must be an existing absolute staging directory other than /' >&2
  exit 1
}
if [[ -z "$stage" && $EUID != 0 ]]; then
  echo '[ERROR] Run sudo ./install.sh for system installation.' >&2
  exit 1
fi
share="$stage/usr/local/share/k8s-do"
bin="$stage/usr/local/bin/k8s-do"
completion="$stage/etc/bash_completion.d/k8s-do"
data_dir="${K8S_DO_DATA_DIR:-/srv/k8s/file/k8s-do}"
[[ "$data_dir" == /* && "$data_dir" != / ]] || {
  echo '[ERROR] K8S_DO_DATA_DIR must be an absolute path other than /' >&2
  exit 1
}
data="$stage$data_dir"
config="$data/config.sh"

# Check before changing any installed component. Do not move an existing
# directory automatically: its contents may be site-managed.
for file in "$completion" "$bin" "$share/k8s-do" "$config"; do
  if [[ -d "$file" ]]; then
    printf '[ERROR] Expected a file, found a directory: %s\n' "$file" >&2
    echo '[ERROR] Inspect and back it up outside the installation directory, then retry.' >&2
    exit 1
  fi
done
if [[ -L "$completion" || -L "$config" ]]; then
  echo '[ERROR] Completion and config destinations must not be symlinks.' >&2
  exit 1
fi
bash -n "$src/completion/k8s-do.completion"

# Existing data directories and config are deliberately left untouched.
for directory in "$data" "$data/kubeconfigs" "$data/privatekey"; do
  if [[ -L "$directory" ]]; then
    printf '[ERROR] Data directory must not be a symlink: %s\n' "$directory" >&2
    exit 1
  elif [[ ! -d "$directory" ]]; then
    install -d -m 0700 -- "$directory"
  fi
done
if [[ -f "$config" ]]; then
  bash -n "$config"
  printf '[INFO] Preserved existing config: %s\n' "$config"
elif [[ -e "$config" ]]; then
  printf '[ERROR] Not a regular config file: %s\n' "$config" >&2
  exit 1
else
  install -T -m 0600 -- "$src/config/config.sh" "$config"
  printf '[INFO] Created config template: %s\n' "$config"
fi
if [[ -f "$stage/etc/k8s-do/config.sh" ]]; then
  echo '[INFO] Legacy /etc/k8s-do/config.sh was not modified. See docs/INSTALL.md for migration.'
fi

for directory in "$share" "$(dirname "$bin")" "$(dirname "$completion")"; do
  [[ -d "$directory" ]] || install -d -m 0755 -- "$directory"
done
cp -R -- "$src/lib" "$src/profiles" "$share/"
install -T -m 0755 -- "$src/bin/k8s-do" "$share/k8s-do"
install -T -m 0644 -- "$src/completion/k8s-do.completion" "$completion"
ln -sfnT -- ../share/k8s-do/k8s-do "$bin"
printf '[OK] Installed k8s-do v4.1.0. Config: %s\n' "$config"
if [[ "$data_dir" != /srv/k8s/file/k8s-do ]]; then
  printf 'Non-default data directory. Add to your shell profile: export K8S_DO_DATA_DIR=%q\n' "$data_dir"
fi
printf 'Current Bash session: source %q\n' "$completion"
echo 'Then verify: k8s-do version; declare -F _k8s_do_completion; complete -p k8s-do'
