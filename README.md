# k8s-do

VMware Tanzu / vSphere Kubernetes Service(VKS) Workload Cluster 운영용 Bash CLI.
**노드 SSH 접속, 클러스터·노드 진단, 인증서 만료 점검, 원격 명령 실행, Egress 통신 검증**을
하나의 명령 체계로 묶었다.

여러 클러스터의 kubeconfig / private key 경로를 외우고, 노드 IP를 매번
`kubectl get nodes -o wide`에서 찾아 복사하던 작업을 없애는 것에서 시작해,
운영 중 실제로 필요했던 진단 기능을 하나씩 붙여 온 도구다.
그래서 이름도 `cluster-ssh`에서 `k8s-do`로 바뀌었다.

필수 의존성은 `bash`, GNU coreutils, `kubectl`, `ssh`다. `doctor`에는 `jq`가 더 필요하다.
`arping`, `tcpdump`, `conntrack`은 노드에 있으면 사용하고, `k8s-check`, `popeye`, `preflight`는 해당 명령을 쓸 때만 필요하다.

> 문서와 설정에 나오는 클러스터명, IP, 파일 경로는 모두 예시 값으로 바꿔 둔 것이다.
> 실제 운영 환경의 값이 아니다.

## 명령

```text
k8s-do list                                        클러스터 목록
k8s-do nodes <cluster>                             현재 노드 표 출력
k8s-do ssh <cluster> <node|ip|index>               노드 SSH 접속
k8s-do exec <cluster> <node> -- '<command>'        원격 명령 실행 (읽기 전용 용도)
k8s-do doctor [-n <ns>|-A] [-o text|yaml|json]     현재 kube-context의 클러스터 상태 점검
k8s-do node-diagnose <cluster> <node> \            노드 한 대 진단
    [--scope <list>] [--since 30m] [--report <file>]
k8s-do certs <cluster> [--node <node>] \           컨트롤플레인 인증서 만료일 점검
    [--warn-days 30] [--critical-days 7] [--format text|csv] [--report <file>]
k8s-do egress-check <cluster> <egress-node> \      Egress 통신 증거 수집
    --egress-ip <ip> --dst <ip> --port <port> [--verbose]
k8s-do check [k8s-check 인자...]                   k8s-check에 그대로 위임
k8s-do popeye [popeye 인자...]                     Popeye 실행 (선택 설치)
k8s-do preflight [--profile common|vks|ako|powerstore]   Troubleshoot preflight 실행 (선택 설치)
k8s-do refresh [cluster]                           캐시 갱신 (cluster 생략 시 전체 삭제)
k8s-do help [command]
k8s-do version
```

클러스터 지정 형식:

```text
static mode     : dev-workload
supervisor mode : <namespace>/<cluster-name>
alias           : dev-workload -> <namespace>/<cluster-name>
```

## 주요 기능

### 노드 접근

노드 이름 / InternalIP / 목록 INDEX 중 무엇으로도 접속한다.

노드 목록은 명령을 실행할 때마다 API에서 새로 조회한다. 노드가 롤링 업데이트로 교체되어도
`refresh` 없이 새 노드가 조회되고, 사라진 노드로는 접속하지 않는다.

| 상황 | 동작 |
|---|---|
| INDEX로 지정 | 마지막으로 화면에 나온 표를 기준으로 해석한다. 그 노드가 없어졌으면 중단하고 현재 표를 보여 준다 |
| API 조회 실패 | kubectl 오류를 보여 주고 중단한다. 장애 중 접속이 필요하면 `K8S_DO_ALLOW_STALE=true`로 마지막 캐시를 쓴다 |
| Tab 자동완성 | 캐시가 20초를 넘었으면 최대 3초 안에서 갱신한다 |
| Tab + exec 인증 kubeconfig (EKS, SSO 등) | 로그인 창이 뜨지 않도록 갱신하지 않는다. `K8S_DO_COMPLETION_REFRESH=always`로 켤 수 있다 |

```text
INDEX NODE                                     INTERNAL-IP    STATUS  SCHEDULING  VERSION
1     tkg-example-prd-...-md-0-a1b2c-d3e4f-k6ncv  10.50.93.46    Ready   Enabled     v1.33.1+vmware.1-fips
2     tkg-example-prd-...-md-0-a1b2c-d3e4f-psqfs  10.50.93.47    Ready   Enabled     v1.33.1+vmware.1-fips
```

### Discovery 모드

| 모드 | 동작 |
|---|---|
| `static` | config의 파일 경로 매핑에서 kubeconfig / private key를 찾는다 |
| `supervisor` | Supervisor API에서 Cluster API 객체와 `-kubeconfig` / `-ssh` Secret을 조회한다 |
| `hybrid` | static을 우선 사용하고, 없으면 Supervisor API로 조회한다 |

Supervisor 모드에서 SSH private key는 **SSH 직전에** Secret에서 꺼내
실행 중 임시 디렉터리에만 생성하고 종료 시 삭제한다.

### doctor

현재 kube-context의 클러스터를 `kubectl get`으로만 점검한다. SSH 접속과 변경 작업은 하지 않는다.
Node 상태, Pod, 워크로드 복제본, Job, PVC, 준비된 endpoint가 없는 Service, Warning 이벤트를 확인하고
text / yaml / json으로 출력한다. 종료 코드는 0 정상, 1 경고, 2 오류, 3 사용법 오류다.

### node-diagnose

노드 한 대의 증거를 수집한다. v3의 `doctor`가 하던 일이다. `--scope`로 범위를 고른다.

`summary`, `kubernetes`, `system`, `network`, `storage`, `kubelet`, `runtime`, `kernel`, `all`
(기본값 `summary,kubernetes,kubelet`)

### certs

컨트롤플레인 노드에서 `kubeadm certs check-expiration`을 실행해 만료일(KST)과 남은 일수를 보여 준다.
조회만 하고 갱신하지 않는다. 노드에 `kubeadm`과 비대화형 sudo 권한이 필요하므로,
컨트롤플레인 노드에 접속할 수 없는 관리형 서비스(EKS 등)에서는 쓸 수 없다.
종료 코드는 0 정상, 1 경고, 2 임박/만료, 3 일부 미확인, 64 사용법 오류다.

### egress-check

Antrea Egress 환경에서 "Egress IP로 나가야 할 트래픽이 실제로 그렇게 나가는가"를
추측이 아니라 패킷 증거로 판정한다.

1. 클러스터 kubeconfig 해석
2. `fix-tool` Namespace의 Running 테스트 Pod 자동 탐색 (2개 이상이면 실패, `--pod`로 지정)
3. Egress Node에 SSH 접속해 Egress IP 소유 인터페이스와 실제 route interface 확인
4. `arping -D`(DAD)로 Egress IP 중복 응답 MAC 검사
5. tcpdump / conntrack 감시 시작
6. Pod 내부에서 목적지로 TCP 연결 발생 (`nc` → `curl telnet://` → `bash /dev/tcp` 순)
7. Pod 트래픽 / Egress IP SNAT / return traffic 관측 여부로 PASS·WARN·FAIL 판정

인터페이스 의미를 분리해서 출력한다.

| 항목 | 의미 |
|---|---|
| `owner_interface` | Egress IP가 할당된 인터페이스 (보통 `antrea-egress0`) |
| `route_interface` | 목적지로 갈 때 커널이 고른 인터페이스 (보통 `eth0`) |
| `capture_interface` | tcpdump 대상. 기본 `route_interface`, `--iface`로 override |
| `arp_interface` | 중복 IP 검사용 L2 인터페이스 |

Exit code:

| Code | 의미 |
|---:|---|
| 0 | Egress IP 존재, Pod 테스트 성공, SNAT 증거 확인 |
| 1 | 입력 / 설정 / Pod 탐색 / SSH / capture 준비 오류 |
| 2 | Pod 연결 실패, Egress IP 미소유 또는 SNAT 증거 미확인 |
| 3 | ARP 응답 MAC 관측 (중복 소유 또는 proxy-ARP 가능성) |

**모든 동작은 읽기 전용이다.** Egress IP 해제, conntrack 삭제, iptables/nftables 변경,
interface 변경, cordon/drain, service restart는 하지 않는다.

ARP 결과는 동일 L2 구간에서만 유효하다. overlay / proxy ARP / 라우터 경유 환경에서는
보조 증거로만 쓴다.

### 보안

- private key를 공용 디렉터리에 영구 저장하지 않는다
- `StrictHostKeyChecking=no`를 쓰지 않고, 전용 known_hosts 파일을 사용한다
- Supervisor kubeconfig에는 최소 권한만 부여한다 (`clusters.cluster.x-k8s.io` get/list, 해당 Secret get)
- 진단 기본값은 읽기 전용. drain / restart / delete 같은 변경 작업은 포함하지 않는다

## 구성

```text
bin/k8s-do                    진입점. 모듈을 불러와 명령을 분기한다
lib/core/runtime.sh           설정, 클러스터/노드 조회, SSH, egress-check
lib/commands/                 명령 분기, 도움말, certs
lib/doctor/                   클러스터 상태 점검
lib/node_diagnose/            노드 진단 (범위별 모듈)
lib/adapters/                 Popeye, Preflight 연결
profiles/preflight/           환경별 Preflight 기준 (common, vks, ako, powerstore)
completion/k8s-do.completion  Bash completion
config/config.sh              클러스터 매핑, 경로, 캐시 설정
install.sh                    설치 스크립트 (기존 config 보존)
docs/INSTALL.md               설치, 업그레이드, 인증서 점검 안내
docs/releases/                버전별 변경 내역
docs/egress-runbook.md        Egress 진단 결과 해석 Runbook
docs/feature-guide.md         v3.2 기준 기능 정리
docs/INSTALL-v3.md            v3.2 기준 이전 설치 문서
tests/                        동작 검증 스크립트
```

코드에는 바뀐 지점마다 `[개선 v4.0.0]`처럼 버전과 이유를 주석으로 남겼다.
`grep -rn '개선 v' bin lib completion config install.sh`로 모아 볼 수 있다.

## 설치

```bash
sudo ./install.sh
complete -r k8s-do 2>/dev/null
source /etc/bash_completion.d/k8s-do
hash -r
```

설정, kubeconfig, 개인키의 기본 위치는 `/srv/k8s/file/k8s-do`다. 다른 경로를 쓰면 설치할 때 지정하고,
실행 환경에도 같은 값을 둔다.

```bash
sudo K8S_DO_DATA_DIR=/your/path/k8s-do ./install.sh
export K8S_DO_DATA_DIR=/your/path/k8s-do   # 셸 프로필에 추가
```

v3.2.5에서 올릴 때는 `/etc/k8s-do/config.sh`와 kubeconfig, 개인키를 새 위치로 옮겨야 한다.
순서는 [docs/INSTALL.md](docs/INSTALL.md)에 있다.

확인:

```bash
k8s-do version
k8s-do list
k8s-do nodes <cluster>
```

## 버전 기록

| 버전 | 날짜 | 내용 |
|---|---|---|
| v2.0.0 | 2026-07-06 | 노드 선택 UX, completion 위임, static/supervisor/hybrid discovery, doctor/exec 추가 |
| v3.0.0 | 2026-09-07 | egress-check를 Pod→Node→외부 전 경로 증거 수집으로 재작성, exit code 판정 |
| v3.2   | 2026-09-10 | `cluster-ssh` → `k8s-do` 개명, 기본 경로 `/srv/k8s` 이전 |
| v3.2.2 | 2026-09-15 | 운영 파일명 suffix 자동 인식, completion 출력 분리, 설치 스크립트 |
| v3.2.5 | 2026-09-18 | `ssh` 서브커맨드, completion 부작용 제거, ARP DAD 검사, 출력 요약화 |
| v3.2.6 | 2026-09-18 | 명령별 도움말, `check`를 `k8s-check`에 위임, 위치 인자 SSH 제거, egress 인터페이스 fallback |
| v4.0.0 | 2026-10-07 | 단일 스크립트를 모듈로 분리, 클러스터 `doctor` 신설, `node-diagnose` 분리, Popeye/Preflight 연결 |
| v4.1.0 | 2026-11-12 | `certs` 인증서 점검, 데이터 경로 통합, config를 보존하는 설치 스크립트 |
| v4.2.0 | 2026-12-28 | 노드 롤링 업데이트 후 새 노드 자동 조회, 조회 실패 시 옛 캐시로 진행하지 않음 |

상세 내역은 [CHANGELOG.md](CHANGELOG.md) 참고.

### v3.2.5에서 무엇이 어떤 순서로 바뀌었나

| 순서 | 버전 | v3.2.5의 문제 | 개선 |
|---:|---|---|---|
| 1 | v3.2.6 | 어떤 명령이든 전체 사용법만 출력 | `help <command>`와 명령별 `--help` |
| 2 | v3.2.6 | `<cluster> <node>` 형식이 명령 이름과 혼동됨 | `ssh` 서브커맨드만 허용 |
| 3 | v3.2.6 | route 인터페이스를 못 찾으면 ARP 검사를 하지 못함 | default route 인터페이스로 대체 |
| 4 | v4.0.0 | 1,440줄 단일 파일이라 기능 추가 범위를 나누기 어려움 | `lib/` 모듈과 명령 분기 분리 |
| 5 | v4.0.0 | `doctor`가 노드 한 대만, 항상 전 항목 수집 | 클러스터 `doctor`와 범위를 고르는 `node-diagnose` |
| 6 | v4.1.0 | 인증서 만료를 노드마다 직접 확인 | `certs`로 컨트롤플레인 전체 점검 |
| 7 | v4.1.0 | 재설치하면 config가 기본값으로 교체됨 | 기존 config 보존, 설치 전 충돌 검사 |
| 8 | v4.2.0 | 교체된 옛 노드가 조회됨 | 실시간 조회, Tab 캐시 자동 갱신 |

### 호환되지 않는 변경

- `k8s-do <cluster>`와 `k8s-do <cluster> <node>`는 없어졌다. `nodes`와 `ssh`를 쓴다.
- `check <cluster> <node>`는 SSH 확인이 아니라 `k8s-check` 위임이다.
- 노드 진단은 `doctor`가 아니라 `node-diagnose`다.
- API 조회에 실패하면 옛 캐시로 계속하지 않고 중단한다 (v4.2.0).

## 테스트

```bash
for t in tests/*.sh; do bash "$t"; done
```

## 진행 중

실 운영에 쓰면서 계속 수정하고 있다. 현재 보고 있는 항목:

- EKS와 네이티브 Kubernetes에서도 쓸 수 있도록 접속 방식과 클러스터 탐색 확장
- 새 노드가 옛 노드의 IP를 재사용할 때 생기는 known_hosts 충돌 처리
- doctor 결과의 자동 판정 항목 확대
- egress-check의 CNI dataplane별 판정 분기 (Antrea 외 환경)
- supervisor 모드에서 Secret 접근 권한을 namespace/name 단위로 좁히는 Role 예시 정리
