# OpenStack Cluster Setup

OpenStack 위에 Engine / Portal 테스트 클러스터용 VM, 포트, 볼륨을 한 번에 만드는 macOS 앱입니다.
서버에 SSH로 접속해 openrc를 적용하고 `openstack` CLI를 실행하므로, Mac에 OpenStack 도구를 설치할 필요가 없습니다.

## 만들어지는 이름

소유자를 `sjhan`으로 입력했을 때:

| | Engine | Portal |
|---|---|---|
| VM | `sjhan-engine-vm1~3` | `sjhan-deploy`, `sjhan-master1~3` |
| VIP 포트 | `sjhan-engine-vip-port` | `sjhan-portal-vip-port` |
| 포트 | `sjhan-engine-ops-port1~3`, `-ovs-port1~3`, `-ceph-port1~3`(선택) | `sjhan-deploy-port`, `sjhan-master1~3-port` |
| OS 볼륨 | `sjhan-engine-os-vol1~3` | `sjhan-deploy-os-vol`, `sjhan-master1~3-os-vol` |
| 데이터 볼륨 | `sjhan-engine-data-vol1~3` | 선택: `sjhan-deploy-data-vol` 등 |

VM당 데이터 볼륨이 2개 이상이면 `sjhan-engine-data-vol1-1`, `sjhan-engine-data-vol1-2`처럼 번호가 붙습니다.

## 기능

- 만들기 전 이름/IP 중복, 서브넷 범위, 쿼터 검사와 실행할 명령 미리보기
- VIP를 ops 포트(Portal은 master 포트)의 허용 주소로 자동 등록, ovs 포트는 port security 해제(변경 가능)
- 실패하거나 중단하면 이번 실행에서 만든 것만 정리
- 이 앱이 만든 환경만 모아 보고 한 번에 삭제 (`ocs_env` 태그/속성으로 구분)
- Ansible 파일이나 폴더를 끌어다 놓아 VM으로 전송 (물리 서버 경유 가능)

포트 쿼터는 검사하지 않습니다.

## 설치

macOS 14 이상 (Apple Silicon, Intel)

1. `scripts/package.sh`로 DMG를 만들고(Command Line Tools 필요), 열어서 앱을 응용 프로그램 폴더로 옮깁니다.
2. Apple 공증을 받지 않은 앱이라 처음에는 경고가 뜹니다. 터미널에서 아래 명령을 한 번 실행합니다.

```bash
xattr -dr com.apple.quarantine "/Applications/OpenStack Cluster Setup.app"
```

## 저장되는 정보

- 비밀번호: 이 Mac의 키체인 (끌 수 있음). VM 초기 비밀번호는 저장하지 않습니다.
- 서버 주소, openrc 경로, 마지막 설정: 이 Mac의 앱 환경설정
- 서버 호스트 키: `~/Library/Application Support/OpenStackClusterSetup/known_hosts`. 처음 접속한 키를 저장하고, 바뀌면 접속을 막고 알립니다.

## 개발

```bash
swift build               # Xcode 없이 Command Line Tools만으로 빌드
scripts/test.sh           # Docker로 가짜 서버를 띄워 전체 테스트
scripts/package.sh 0.1.0  # dist/에 DMG 생성
```
