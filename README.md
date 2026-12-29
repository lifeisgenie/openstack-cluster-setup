# OpenStack Cluster Setup

OpenStack 위에 Engine / Portal 테스트 클러스터용 VM, 포트, 볼륨을 한 번에 만드는 macOS 앱입니다.
서버에 SSH로 접속해 openrc를 적용하고 `openstack` CLI를 실행하므로, Mac에 OpenStack 도구를 설치할 필요가 없습니다.

## 만들어지는 이름

소유자를 `sjhan`으로 입력했을 때:

| | Engine | Portal |
|---|---|---|
| VM | `sjhan-engine1~3` | `sjhan-deploy`, `sjhan-portal1~3` |
| VIP 포트 | `sjhan-vip-port` | `sjhan-portal-vip-port` |
| 포트 | `sjhan-ops-port1~3`, `-ovs-port1~3`, `-ceph-port1~3`(선택) | `sjhan-deploy-port`, `sjhan-portal1~3-port` |
| 서버 그룹 | `sjhan-server-group` | `sjhan-portal-server-group` |
| OS 볼륨 | `sjhan-os-vol1~3` | `sjhan-deploy-os-vol`, `sjhan-portal1~3-os-vol` |
| 데이터 볼륨 | `sjhan-data-vol1~3` | 선택: `sjhan-deploy-data-vol` 등 |

VM당 데이터 볼륨이 2개 이상이면 `sjhan-data-vol1-1`, `sjhan-data-vol1-2`처럼 번호가 붙습니다.

## 기능

- 만들기 전 이름/IP 중복, 서브넷 범위, 쿼터 검사와 실행할 명령 미리보기
- 프로젝트, 이미지(raw/qcow2/iso 표시), 인스턴스 유형, 네트워크, 서브넷, 보안 그룹, 키페어를 검색해서 선택
- VM, 포트, 볼륨을 모두 같은 프로젝트에 생성. 기본은 openrc의 프로젝트이고 화면에서 바꿀 수 있음
- ops 포트(Portal은 portal1~3 포트)에 VIP를 `allowed_address_pairs`로 자동 등록 (끌 수 있음)
- VM 3대를 서로 다른 컴퓨트 호스트에 분산 배치 (Portal은 deploy 제외). 기본은 "가능하면 분산"이고 "반드시 분산"이나 끄기를 고를 수 있음
- ops 포트와 VIP의 고정 IP는 직접 입력이 기본. 자동 할당도 켤 수 있음
- 쓰는 네트워크만 목록에 나오게 줄이기. 적은 이름은 각자의 Mac에만 저장
- ovs 포트는 IP 없이 만들고 port security 해제. Nova Xena 이하에서는 VM을 부팅한 뒤 연결
- 실패하거나 중단하면 이번 실행에서 만든 것만 정리
- 이 앱이 만든 환경만 모아 보고 한 번에 삭제 (`ocs_env` 태그/속성으로 구분)
- Ansible 파일이나 폴더를 끌어다 놓아 VM으로 전송 (물리 서버 경유 가능)

포트 쿼터는 검사하지 않습니다.

## 설치

macOS 14 이상 (Apple Silicon, Intel)

1. [Releases](https://github.com/lifeisgenie/openstack-cluster-setup/releases/latest)에서 DMG를 받아 열고, 앱을 응용 프로그램 폴더로 옮깁니다.
2. Apple 공증을 받지 않은 앱이라 처음에는 경고가 뜹니다. 터미널에서 아래 명령을 한 번 실행합니다.

```bash
xattr -dr com.apple.quarantine "/Applications/OpenStack Cluster Setup.app"
```

새 버전이 나오면 앱 위쪽에 알림이 뜹니다. **지금 업데이트**를 누르면 앱이 새 버전으로 바뀌고 다시 열립니다. 서버 목록과 설정은 유지됩니다.
내려받은 파일은 GitHub에 올라온 체크섬과 비교하고, 다르면 교체하지 않습니다. 0.4.0까지는 이 버튼이 없으므로 DMG를 받아 직접 교체하세요.
알림을 위해 하루 한 번 GitHub의 공개 Releases 정보를 읽으며, 서버나 사용자 정보는 보내지 않습니다.

## 저장되는 정보

- 비밀번호: 저장하지 않습니다. 접속할 때마다 입력합니다. 0.4.0까지 키체인에 저장한 서버 비밀번호는 새 버전을 처음 켤 때 지웁니다.
- 서버 주소, openrc 경로, 마지막 설정: 이 Mac의 앱 환경설정
- 서버 호스트 키: `~/Library/Application Support/OpenStackClusterSetup/known_hosts`. 처음 접속한 키를 저장하고, 바뀌면 접속을 막고 알립니다.

## 개발

```bash
swift build               # Xcode 없이 Command Line Tools만으로 빌드
scripts/test.sh           # Docker로 가짜 서버를 띄워 전체 테스트
scripts/package.sh 0.5.1  # dist/에 DMG 생성
```
