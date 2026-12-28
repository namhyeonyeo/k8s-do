# k8s-do v4.2.0 — Bastion 설치·업그레이드 가이드

v4.2.0은 노드가 교체되어도 새 노드를 자동으로 조회한다. v4.1.0에서 올릴 때는 `install.sh`만 다시 실행하면 되고 기존 config는 그대로 쓸 수 있다. 데이터 디렉터리가 기본값(`/srv/k8s/file/k8s-do`)과 다르면 4장의 `K8S_DO_DATA_DIR`를 먼저 지정한다.

v4.1.0은 VKS Guest 컨트롤플레인 인증서 조회 명령 `certs`를 추가하고, 설정·kubeconfig·SSH 키의 기본 경로를 통합한다. 설치는 에어갭 환경에서 인터넷 없이 가능하다. 번들에 실제 kubeconfig, SSH 키, 외부 CLI 바이너리는 들어 있지 않다.

## 1. 설치 구조와 사전 확인

| 경로 | 내용 |
|---|---|
| `/usr/local/bin/k8s-do` | 설치된 실행 파일로 연결되는 심볼릭 링크 |
| `/usr/local/share/k8s-do/` | 실행 파일, Bash 모듈, Preflight 프로필 |
| `/etc/bash_completion.d/k8s-do` | Bash 자동완성 **파일** |
| `/srv/k8s/file/k8s-do/config.sh` | Bash 설정 파일 |
| `/srv/k8s/file/k8s-do/kubeconfigs/` | 클러스터별 kubeconfig |
| `/srv/k8s/file/k8s-do/privatekey/` | 클러스터별 SSH 키 |

Bastion에는 Bash, GNU coreutils(`install`, `date`, `timeout`, `readlink`, `base64`), `kubectl`, OpenSSH 클라이언트와 KST 시간대 데이터가 필요하다. `doctor`에는 `jq`가 추가로 필요하다. `check`, `popeye`, `preflight`는 각 외부 실행 파일을 별도 반입해야 한다. `certs` 대상 노드에는 `kubeadm`과 해당 조회를 허용하는 비대화형 sudo 권한이 필요하다.

`config.sh`는 Bash가 실행하는 파일이다. root로 `k8s-do`를 실행한다면 **상위 경로까지 비신뢰 계정이 수정할 수 없어야 한다.** 공유 NFS에서 root-squash 또는 경로 권한으로 설치가 실패하면 권한을 풀거나 우회하지 말고 스토리지 관리자와 승인된 소유권을 확인한다. 새 데이터 디렉터리는 0700, 새 config는 0600으로 만들며 기존 디렉터리·파일의 권한은 자동 변경하지 않는다. 예제는 root 운영 기준이고, 일반 운영 계정으로 실행할 경우 해당 계정의 승인된 접근권한을 별도로 구성한다.

## 2. 번들 반입 및 기존 설치 확인

```bash
git clone https://github.com/namhyeonyeo/k8s-do.git   # 에어갭 환경은 외부에서 받아 압축본으로 반입
cd k8s-do
type -a k8s-do
ls -ld /etc/bash_completion.d/k8s-do /srv/k8s/file/k8s-do
```

신규 설치에서 마지막 두 경로가 없는 것은 정상이다. 기존 설치라면 이전 번들과 현재 설정 파일을 보관한다. 기존 설정은 기본적으로 `/etc/k8s-do/config.sh`에 있지만, 운영 셸에 `K8S_DO_CONFIG`를 지정했다면 그 파일이 실제 설정이다. 키와 kubeconfig 내용을 화면에 출력하거나 전달할 필요는 없다.

## 3. 자동완성 경로 충돌 확인 및 설치

`ls -ld /etc/bash_completion.d/k8s-do`의 첫 글자가 `d`라면 설치 전에 처리한다. 내부를 확인하고, k8s-do의 이전 설치가 만든 디렉터리임을 확인한 경우에만 자동완성 디렉터리 밖으로 이동한다. 아래 예제는 root에서 실행한다.

```bash
find /etc/bash_completion.d/k8s-do -maxdepth 2 -type f -print
completion_backup=$(mktemp -d /root/k8s-do-completion-backup.XXXXXX)
mv -T -- /etc/bash_completion.d/k8s-do "$completion_backup/k8s-do"
```

경로가 없거나 일반 파일이면 위 이동 작업은 건너뛴다. 다음을 실행한다.

```bash
sudo ./install.sh
```

이미 root라면 `./install.sh`만 실행한다. 설치기는 자동완성 목적지에 디렉터리가 있으면 복사 전에 실패하고, 실제 복사에도 `install -T`를 사용한다. 기존 새 경로의 `config.sh`는 보존한다. 이전 `/etc/k8s-do/config.sh`와 기존 자산은 자동 이동·수정·삭제하지 않는다. 재설치해도 현재 설정이 초기화되지 않는다.

## 4. 기존 kubeconfig·키 이전 및 설정 병합

신규 설치는 각 자산을 해당 하위 디렉터리에 배치하면 된다. 업그레이드는 이전 설정에서 사용하던 **실제** 경로를 확인한 뒤 복사한다. 아래는 이전 기본 경로를 사용했던 경우의 **클러스터 한 개** 예시다. root에서 실제 파일명으로 바꾸어 실행한다.

```bash
old=/srv/k8s/file/ssh
new=/srv/k8s/file/k8s-do
cp -n -- "$old/kubeconfigs/dev-workload.conf" "$new/kubeconfigs/"
cp -n -- "$old/privatekey/dev-workload.pem" "$new/privatekey/"
chmod 0600 -- "$new/kubeconfigs/dev-workload.conf" "$new/privatekey/dev-workload.pem"
```

대상 파일이 이미 있으면 `cp -n`은 덮어쓰지 않는다. 기존 대상의 소유권·권한을 먼저 확인한다. kubeconfig가 상대 경로로 외부 CA·인증서·키를 참조하면, 파일 이동 후에도 그 참조가 유효해야 한다. 클러스터 파일명과 키 이름 규칙은 그대로다(예: `dev-workload.conf` ↔ `dev-workload.pem`).

새 `config.sh`에 기존 `CLUSTER_ALIASES`, SSH 사용자·옵션, discovery mode, Supervisor kubeconfig 경로, 외부 도구 경로와 필요한 커스텀 매핑만 병합한다. 기존 설정 파일을 통째로 덮어쓰면 이전 자산 경로를 그대로 참조할 수 있다.

```bash
bash -n /srv/k8s/file/k8s-do/config.sh
printf 'K8S_DO_CONFIG=%s\n' "${K8S_DO_CONFIG:-<default>}"
printf 'K8S_DO_DATA_DIR=%s\n' "${K8S_DO_DATA_DIR:-<default>}"
k8s-do version
k8s-do list
k8s-do nodes dev-workload
```

`K8S_DO_CONFIG`가 여전히 이전 파일을 가리키면 새 파일을 사용하도록 로그인 설정을 정리하고 현재 셸에서도 해당 변수를 해제하거나 새 경로로 바꾼다. 기본 경로가 아닌 곳에 설치하려면 `sudo K8S_DO_DATA_DIR=/your/path ./install.sh`로 실행하고, 운영 셸에도 같은 값을 export한다. `doctor`의 현재 kube-context 동작이나 외부 도구의 kubeconfig 선택은 이 변경으로 자동 전환되지 않는다.

## 5. Bash 자동완성 적용 및 재접속 검증

```bash
source /etc/bash_completion.d/k8s-do
declare -F _k8s_do_completion
complete -p k8s-do
k8s-do __complete clusters
```

현재 셸에서 `k8s-do ce` 뒤 Tab을 누르면 `certs`로 완성되어야 한다. `k8s-do certs ` 뒤 Tab 두 번으로 클러스터 목록도 확인한다. `--node`의 후보에는 워커도 보일 수 있다. 실행 시에는 컨트롤플레인 노드만 허용한다. 노드 후보가 없다면 먼저 `k8s-do nodes dev-workload`를 실행한다.

Bastion에 **새로 SSH 접속**해서 `source` 없이 동일하게 테스트한다. 이미 자동완성이 된다면 `.bashrc`는 수정하지 않는다. 현재 셸만 된다면 실제 사용하는 계정의 `~/.bashrc`에 아래를 추가하고, 로그인 시작 파일에서 `.bashrc`를 읽는지 확인한다.

```bash
if [[ -f /etc/bash_completion.d/k8s-do && -r /etc/bash_completion.d/k8s-do ]]; then
    source /etc/bash_completion.d/k8s-do
fi
```

`complete -p`만 성공해도 함수가 로드됐다는 뜻은 아니다. `declare -F`와 실제 Tab 동작까지 확인한다.

## 6. 인증서 점검 실행

```bash
# 개발 클러스터에서 먼저 단일 노드 검증
k8s-do certs dev-workload --node <control-plane-node-name>

# 클러스터 내 모든 컨트롤플레인 노드 점검
k8s-do certs dev-workload

# CSV 파일 저장: 이미 존재하는 파일은 덮어쓰지 않음
k8s-do certs dev-workload --warn-days 30 --critical-days 7 \
  --format csv --report "./dev-workload-certs-$(date +%Y%m%d-%H%M%S).csv"
```

첫 예시의 꺾쇠 포함 자리표시자는 실제 노드명으로 교체한다. `--node`는 이름, InternalIP, 마지막으로 출력한 노드 표의 인덱스를 받는다. IP를 지정해도 현재 버전은 Kubernetes API로 노드를 확인한다. API가 내려간 상황의 직접 IP 점검은 지원하지 않는다.

노드 라벨 `node-role.kubernetes.io/control-plane` 또는 `node-role.kubernetes.io/master`로 대상을 선정한다. Bastion에서 대상 노드마다 45초 제한으로 `sudo -n env LC_ALL=C TZ=UTC kubeadm certs check-expiration`을 실행한다. sudo 정책은 실제 실행 명령을 허용해야 하며, 권한이 부족하더라도 비밀번호 입력을 요구하거나 인증서를 변경하지 않는다. 결과에는 KST 만료일, 잔여일, 외부 관리 여부가 포함된다. 판정은 표시상 정수 일수가 아닌 실제 남은 시간 기준이다. `--format`의 별칭은 `-o`다. 보고서는 기존 경로를 덮어쓰지 않고 0600으로 생성하며, 상위 폴더는 미리 존재해야 한다.

| 종료 코드 | 해석 |
|---:|---|
| 0 | 확인된 항목이 모두 정상 |
| 1 | 30일 이내 만료 경고(기본) |
| 2 | 7일 이내 만료 또는 이미 만료(기본) |
| 3 | 결과 불완전: 노드 조회·SSH·sudo/kubeadm·파싱·보고서 저장 실패 또는 인증서 누락 |
| 64 | 옵션 사용 오류 |

코드 3이 우선이므로 **일부 실패와 만료가 동시에 있으면 코드 3**이 반환되지만 보고서에는 두 종류의 결과가 모두 남는다. 필수 클라이언트 도구 부족 등 시작 단계 오류는 stderr를 확인한다.

점검 대상은 Guest 노드의 **로컬 kubeadm PKI**다. CA, apiserver·etcd 관련 인증서와 kubeadm이 보고하는 kubeconfig 내장 인증서가 포함될 수 있다. Supervisor CPVM, ESXi spherelet, kubelet 회전 인증서, Bastion 자체 kubeconfig, Ingress TLS 또는 VIP가 실제로 제공하는 서버 인증서는 별도 점검 대상이다. [Kubernetes 공식 kubeadm 인증서 문서](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/) 참조.

## 7. 문제 해결과 롤백

| 증상 | 확인 순서 |
|---|---|
| 설치 중 `Expected a file, found a directory` | 해당 경로 확인 → 필요한 파일을 백업 → 경로 충돌 해결 후 재실행 |
| 재접속 후만 Tab 실패 | 해당 계정의 Bash 로그인 시작 파일과 `.bashrc` 확인 |
| Tab에서 클러스터만 비어 있음 | 같은 계정에서 `k8s-do __complete clusters`, `k8s-do list`, 새 config·kubeconfig 경로 및 읽기 권한 확인 |
| 예상과 다른 버전 | `type -a k8s-do`, `hash -r`, `readlink -f /usr/local/bin/k8s-do` 확인 |
| `Could not retrieve current nodes` | 바로 아래에 나온 kubectl 오류로 인증 만료, 네트워크, 권한을 확인. 장애 중 접속은 `K8S_DO_ALLOW_STALE=true k8s-do ssh <cluster> <node>` |
| Tab에 교체 전 노드가 보임 | kubeconfig가 exec 인증이면 `k8s-do nodes <cluster>` 실행 또는 `K8S_DO_COMPLETION_REFRESH=always` 설정 |
| `UNCHECKED` | stderr에서 SSH 인증, sudo 권한, kubeadm 유무, 노드의 실제 출력 형식 확인 |
| `MISSING` | 출력이 누락을 뜻함. 해당 노드의 구성과 외부 CA/etcd 여부를 확인하고 도구가 자동 복구한다고 가정하지 않음 |

롤백이 필요하면 보관한 v4.0.0 번들을 **별도 디렉터리에서** 먼저 검증한다. v4.0.0 설치기는 기존 설정을 교체할 수 있으므로 실행 전에 기존 config를 백업하고, `/usr/local/bin/k8s-do`가 v4.1의 심볼릭 링크라면 링크 자체를 별도 보관 경로로 이동한 뒤 구 버전 설치기를 실행한다. 이전 설정과 자산은 v4.1 설치기가 수정하지 않는다.

## 8. 오프라인 테스트

```bash
for t in tests/*.sh; do bash "$t"; done
```

테스트는 임시 설치 경로와 모의 kubectl/SSH를 사용한다. 실제 Bastion과 Guest 노드 권한 및 kubeadm 출력은 개발 환경 단일 노드에서 최종 검증한다.
