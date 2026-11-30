# 통합 컨트롤러 사용 가이드

사용자는 DU 호스트에서 `./run.sh`로 시작한다. 내부 CLI인 `tools/ctl.sh`는 각 공격 모듈의 기존 빌드기·runner·판정기와 공통 detector 도구를 호출한다. E2E 토폴로지, `same-cell` 생명주기, 합격 조건은 [E2E 실행 가이드](E2E-EXECUTION-GUIDE.md)를 따른다.

## 사용자 화면

`./run.sh`는 **환경 → 공격 → 작업** 순서로 진행한다. 공격 목록은 L3 7종과 상향 식별자 노출(AN-02) 8개다. 가상 환경에서는 `same-cell doctor`, 정상 대조, 공격 phase, 그리고 통합 캠페인 두 묶음(`l3-live`, `eval-live`)을 실행한다. 실장비 환경에서는 USRP ↔ gNB 공격 모션만 제공하며 OTA 실행 adapter는 준비 중이다. 모션은 동작 설명이고 실측 결과가 아니다.

`RUN_ID`·`CAMPAIGN_ID`는 UTC 시각과 난수 접미사로 자동 생성한다. 작업 선택이 실행 요청이며 `ENABLE`을 다시 입력하지 않는다. 내부 CLI의 active 실행에는 화면이 `--enable`을 전달한다. 실제 실행에서는 준비 점검, 정상 UE 기준선 대기, phase 경과, 결과 수집 상태를 출력한다. `Ctrl-C`를 누르면 중단 접수를 즉시 표시하고 runner 정리 절차를 진행한다. 반복 입력으로 정리 절차를 끊지 않으며 UE·CU 수집기 정리를 위해 강제 종료 상한은 120초다.

프로필 선택 화면은 없으며 DU에 준비한 설정을 아래 순서로 사용한다. `RAN_REPRO_PROFILE_DIR`로 설정 디렉터리를 바꿀 수 있다.

1. `RAN_REPRO_PROFILE_ID`로 지정한 설정 이름 또는 경로
2. 설정 디렉터리의 `du.json`
3. `.example.json`을 제외하고 `configured=true`, `backend=p5`인 유일한 설정

선택된 설정은 기존 profile 검증을 거친다. 설정이 없거나 후보가 여러 개면 실행 메뉴로 넘어가지 않는다. `profiles/du.json`을 사용할 때도 내부 `id`와 `environment`의 설정·바이너리 경로는 실제 DU에 맞춰 작성한다. 빌드는 설치 시 `tools/ctl.sh setup/build`로 먼저 완료해야 한다.

`--dry-run`은 run·campaign의 명령만 출력하고 doctor도 생략한다. `--no-anim`은 애니메이션을 끄며, 실장비 메뉴에서는 정지 화면을 표시한다. 비터미널·`NO_COLOR` 환경에서도 번호 입력으로 조작할 수 있다. `--frames <DIR>`은 장비 연결 없이 양쪽 환경의 프레임을 저장한다.

## 내부 CLI

인자 없이 `./tools/ctl.sh`를 실행하면 14개 대상(L3 7종 + 레거시 `uplink-dos` + 라이브 `AN-02` + AN 회귀 fixture 5종) 중 하나를 골라 `상태점검`·`환경준비_및_빌드`·`정상대조`·`attack|emulation`·`3세트_캠페인`을 실행한다. active 실행과 캠페인은 메뉴에서 `ENABLE` 입력, CLI에서 `--enable` 플래그를 요구한다(`control`에 `--enable`을 붙이면 실패한다).

```bash
./tools/ctl.sh list
./tools/ctl.sh coverage
./tools/ctl.sh validate
./tools/ctl.sh doctor [ID|all] --profile p5
./tools/ctl.sh setup <ID|all> --profile p5
./tools/ctl.sh build <ID|all> --profile p5
./tools/ctl.sh run <ID> control|attack|emulation <RUN_ID> --profile p5 [--enable] [--dry-run]
./tools/ctl.sh campaign <ID> [CAMPAIGN_ID] --profile p5 --enable [--dry-run]
./tools/ctl.sh same-cell doctor --profile p5
./tools/ctl.sh same-cell run <ID> --profile p5 --mode control|attack|emulation [--run-id ID] [--enable] [--dry-run]
./tools/ctl.sh same-cell campaign l3-live|eval-live --profile p5 --sets 3 --enable [--dry-run]
./tools/ctl.sh same-cell doctor|run --profile p5 ... --du-only    # DU 단독. CU 에 접속하지 않음
./tools/ctl.sh cell up --profile p5 --du-only
./tools/ctl.sh replay <RUN_ID> --profile p5
./tools/ctl.sh report <RUN_ID> [--profile p5]
./tools/ctl.sh verify <RUN_ID> [--profile p5]
```

`--dry-run`은 실제 실행 없이 위임할 명령과 환경변수만 출력한다. `campaign`의 `CAMPAIGN_ID`를 생략하면 묶음 접두사와 UTC 타임스탬프로 생성한다(`l3-live`는 `l3-...`, `eval-live`는 `eval-...`). `same-cell campaign`의 묶음은 `l3-live`(L3 7종 회귀)와 `eval-live`(최종 평가 7종, L3-14 대신 AN-02) 둘이다.


## 단일 테스트베드 설정 (`ran-testbed.conf`)

사람이 고치는 설정은 한 파일이다. 가입자와 호스트 주소와 호스트 경로를 거기 적고,
나머지는 전부 생성한다. 같은 파일을 DU 와 CU 에 같은 경로로 두고, 각 호스트가 자기 몫만 읽는다.

```
conf/testbed.conf.example  ->  /root/ran-testbed.conf   (0600, Git 밖, 두 호스트 동일)
         |
         |  DU 에서  sudo python3 tools/testbed-render /root/ran-testbed.conf
         +---->  <UE_CONF_DIR>/normal-<N>.conf           정상 단말 N 대 (N=NORMAL_UE_COUNT)
         +---->  <UE_CONF_DIR>/attack-<A>.conf           공격 단말 A 대 (A=SUBSCRIBER_COUNT-N)
         +---->  <UE_CONF_DIR>/attack-first-half.conf    인증고착 프로세스 1
         +---->  <UE_CONF_DIR>/attack-second-half.conf   인증고착 프로세스 2
         +---->  <UE_CONF_DIR>/attack-process-list.txt   위 둘의 목록
         +---->  <UE_CONF_DIR>/single.conf               단말 1대를 쓰는 공격
         +---->  <UE_CONF_DIR>/blind-victim.conf         blind-dos 피해자
         +---->  <UE_CONF_DIR>/blind-attacker.conf       blind-dos 공격자
         +---->  <UE_CONF_DIR>/invalid.conf              코어에 없는 IMSI
         +---->  <UE_CONF_DIR>/wrong-key.conf            등록된 IMSI + 틀린 키(자격 플러드)
         +---->  <UE_CONF_DIR>/profile-<PROFILE_ID>.conf 정상 단말 풀 프로필
         +---->  <UE_CONF_DIR>/core-subscribers.csv      코어 등록용
         +---->  <OCUDU_CONFIG_DIR>/du-broker-default.yaml
         +---->  <OCUDU_CONFIG_DIR>/du-2cell-zmq.yaml
         |
         |  CU 에서  sudo bash tools/testbed-core-apply /root/ran-testbed.conf
         +---->  Open5GS 에 가입자 등록 (컨테이너 재시작 없음)
```

생성 파일을 손으로 고치지 않는다. 다시 렌더하면 덮어쓴다.

### 단일 설정의 키 21개

| 키 | 읽는 쪽 | 무엇을 정하나 |
|---|---|---|
| `UE_CONF_DIR` | DU, CU | 생성 파일을 둘 폴더 |
| `CU_PRIVATE_IP` | DU | F1-C 와 ZMQ 설정의 CU 주소 |
| `DU_PRIVATE_IP` | DU | 같은 설정의 DU 바인드 주소 |
| `OCUDU_CONFIG_DIR` | DU | 기지국 yaml 을 둘 폴더 |
| `CORE_CONTAINER` | CU | 가입자를 등록할 Open5GS 컨테이너 이름 |
| `SUBSCRIBER_IMSI_FIRST` | DU, CU | IMSI 시작값. 여기서 1씩 올려 `SUBSCRIBER_COUNT` 개를 만듦 |
| `SUBSCRIBER_COUNT` | DU, CU | 가입자 총수. `NORMAL_UE_COUNT + 10` 이상이어야 함 |
| `SUBSCRIBER_KEY` | DU, CU | 가입자 K. 단말 설정과 코어 등록에 같은 값이 들어감 |
| `SUBSCRIBER_OPC` | DU, CU | 가입자 OPc |
| `NORMAL_UE_COUNT` | DU, CU | 정상 단말 대수. 앞의 N 명이 정상 풀, 나머지가 공격 범위 |
| `PDU_DNN` | DU, CU | PDU 세션 DNN |
| `UE_IPV4_FIRST` | DU, CU | 가입자별 고정 IPv4 시작값. 비우면 UDR 이 등록을 거부함 |
| `PDU_NSSAI_SST` | DU, CU | PDU 세션 SST |
| `INVALID_IMSI` | DU, CU | 코어에 없는 IMSI. 등록 거절을 만드는 공격이 씀 |
| `INVALID_KEY` | DU | 그 IMSI 의 K |
| `INVALID_OPC` | DU | 그 IMSI 의 OPc |
| `NORMAL_UE_OAI_DIR` | DU | 패치한 OAI 단말 빌드 경로 |
| `OCUDU_BUILD_DIR` | DU | OCUDU 빌드 경로. 기지국 시작과 중지 명령에 들어감 |
| `PROFILE_ID` | DU | 생성할 프로필의 이름(`profile-<PROFILE_ID>.conf` 와 `profiles/<PROFILE_ID>.json`) |
| `SSH_USER` | DU | 컨트롤러 프로필의 `P5_CU_HOST` 와 `P5_DU_HOST` 에 쓰는 사용자 이름 |
| `CU_PLATFORM_ROOT` | DU | CU 연동 모드에서 쓰는 CU 쪽 설치 폴더. `--du-only` 는 읽지 않으므로 비워도 됨 |

키를 읽는 도구는 둘이다. `CORE_CONTAINER` 는 `testbed-core-apply` 만 읽고, 나머지 20개는
`testbed-render` 가 읽는다(기계로 셈). CU 에서는 `core-apply` 가 `render --csv-only` 를 불러
가입자 묶음을 만들므로 가입자 키들을 CU 도 읽는다.
같은 파일을 두 호스트에 두어도 무해하고, 두 벌로 갈라 두지 않는 이유는 가입자 값이
한 곳에만 적혀야 단말 설정과 코어 등록이 어긋나지 않기 때문이다.

파일 권한은 `0600` 이고 Git 밖에 둔다. 가입자 K 와 OPc 원문이 들어 있다.

### 가입자 배치

공격은 한 번에 하나만 돌므로 공격 범위를 역할끼리 다시 쓴다. 같이 뜨는 것은 정상 풀과 공격 하나뿐이다.

| 가입자 색인 | 쓰는 쪽 |
|---|---|
| `0` ~ `N-1` | 정상 단말. `NORMAL_UE_COUNT` 개. 모든 공격에서 같이 뜸 |
| `N` ~ 끝 | 공격 단말. 남은 전부. 역할별 파일이 이 범위를 앞에서부터 씀 |

동시에 뜨는 대수는 `정상 단말 수 + 그 공격의 슬롯 수` 다. 슬롯 수는 공격마다 다르다 —
인증 고착 10, 상향 IMSI 노출 5, blind-dos 2, 나머지 1. 그래서 `NORMAL_UE_COUNT=6` 이면
가장 큰 공격에서 16대가 같이 뜬다.

끝점 상한을 설정에 적지 않는다. `ctl.sh` 가 생성된 공격 묶음의 대수를 세어
`정상 단말 수 + 그 대수` 를 `SAME_CELL_DIAGNOSTIC_MAX_ENDPOINTS` 로 넘긴다. 상한을 한 곳에
리터럴로 두면 `NORMAL_UE_COUNT` 를 바꿀 때 가장 큰 공격에서만 조용히 멈춘다(실측: 정상 6대로
올렸을 때 인증 고착만 `합계가 허용 한도를 넘었습니다: 16` 으로 멈췄다).

### 정상 단말 수를 바꿀 때

`NORMAL_UE_COUNT` 하나만 고치고 두 호스트에서 다시 렌더한다. 그 수가 아래로 흘러간다.

```
NORMAL_UE_COUNT
   +--> normal-<N>.conf 의 단말 수
   +--> profile-<PROFILE_ID>.conf 의 NORMAL_UE_DEFAULT_COUNT 및 NORMAL_UE_MAX_COUNT
   |        +--> ctl.sh 가 --count 의 고정값으로 읽음
   +--> 공격 묶음 크기 (SUBSCRIBER_COUNT - N)
            +--> 끝점 상한, 인증고착의 두 절반
```

`SUBSCRIBER_COUNT` 도 같이 늘려야 공격 묶음이 줄지 않는다. 인증 고착이 10대를 쓰므로
`SUBSCRIBER_COUNT >= NORMAL_UE_COUNT + 10` 이어야 한다.

### 정상 단말의 최초 접속 간격

정상 단말을 한꺼번에 띄우면 전부 같은 순간에 RA 를 하고, 상향 허가가 늦게 온 단말이 CU 의 마감 안에
`RRCSetupComplete` 를 못 보낸다. 그 단말은 해제된 뒤 다시 붙으므로 한 대가 컨텍스트를 두 번 열고,
연결 수 지표가 정상 대수보다 높게 튄 뒤 몇 초 뒤에 내려온다. 공격이 없는 구간에서도 그렇게 보인다.

`NORMAL_UE_RA_STAGGER_MS`(기본 1000, 브로커 경로는 `BROKER_NORMAL_RA_STAGGER_MS`)가 대당 그만큼
최초 RA 를 미룬다. 정상 풀에만 적용하고 공격 단말에는 주지 않는다 — 한꺼번에 쏘는 것이 그 공격의
정의이기 때문이다. `0` 을 주면 미루지 않으므로 같은 바이너리가 그대로 대조군이 된다.

정상 6대에서 실측(2026-11-29, 공격 전 구간):

| | 시도 | 성공 | 실패 | 컨텍스트 최대 |
|---|---|---|---|---|
| 간격 0 | 10 | 6 | 5 (NoReply) | 10 |
| 간격 1000 ms | 6 | 6 | 0 | 6 |

간격을 주면 `(대수 - 1) x 간격` 만큼 준비가 늦어진다. 6대에 1000 ms 면 5초이고, 유지 전 대기
(`SAME_CELL_NORMAL_PRE_HOLD_S`, 기본 30초) 안에 들어간다. 대수를 크게 늘리면 그 합이
`SAME_CELL_HEALTH_TIMEOUT_S` 를 넘지 않는지 보고 간격을 줄일 것.

### 새 호스트에 올릴 때 (standalone)

저장소에 없는 것은 셋뿐이고, 셋 다 호스트에만 있는 값이라 저장소에 넣을 수 없다.

| 호스트 | 미리 있어야 하는 것 | 왜 저장소에 없나 |
|---|---|---|
| DU 및 CU | `/root/ran-testbed.conf` (0600) | 가입자 키와 OPc 원문을 담음 |
| DU | `NORMAL_UE_OAI_DIR` 의 패치한 OAI 단말 빌드 | 빌드 산출물 |
| DU | `OCUDU_BUILD_DIR` 의 OCUDU 빌드와 `OCUDU_CONFIG_DIR` | 빌드 산출물 |
| CU | `CORE_CONTAINER` 이름의 Open5GS 컨테이너가 떠 있음 | 호스트의 코어 배치 |

그 밖은 전부 저장소와 렌더러에서 나온다. 순서는 이렇다.

```
[1] 두 호스트에  저장소를 같은 경로로 두고 conf/testbed.conf.example 을
                 /root/ran-testbed.conf 로 복사해 19개 키를 채움 (0600)
[2] DU 에서      sudo python3 tools/testbed-render /root/ran-testbed.conf
                 -> 단말 설정, 기지국 yaml, 프로필 conf, 컨트롤러 프로필, 가입자 CSV
[3] CU 에서      sudo bash tools/testbed-core-apply /root/ran-testbed.conf
                 -> Open5GS 에 가입자 등록
[4] DU 에서      sudo ./tools/ctl.sh setup all
                 -> 모듈 conf/*.conf 를 예제에서 만들고, 공격별 고정 commit 의
                    OAI worktree 를 만들어 모듈 빌드기를 부름
[5] DU 에서      sudo ./tools/ctl.sh same-cell doctor --profile <PROFILE_ID> --du-only
[6] DU 에서      sudo ./tools/ctl.sh same-cell run <공격> --profile <PROFILE_ID> \
                   --mode "$(./tools/ctl.sh same-cell mode <공격>)" --enable --du-only
```

`setup` 이 자동으로 만들지 않는 것은 시스템 패키지, OCUDU, Open5GS, 가입자 설정,
SSH 키, RF 케이블이다. 위 표의 "미리 있어야 하는 것" 이 그것이다.

`[2]` 가 프로필을 두 개 만든다. 이름이 비슷하지만 읽는 쪽과 담는 것이 다르다.

| 파일 | 어디에 | 읽는 쪽 | 담는 것 |
|---|---|---|---|
| `profile-<PROFILE_ID>.conf` | `<UE_CONF_DIR>` | `workloads/normal-ue` runner | 정상 단말 풀의 호스트 경로와 대수 |
| `profiles/<PROFILE_ID>.json` | 저장소 안 | `ctl.sh`, `tools/reproctl.py` | `--profile` 이 읽는 호스트 주소, SSH 사용자, 고정 commit, 실행 상한 |

둘 다 `.gitignore` 밖이거나 제외돼 저장소에 둘 수 없다 - 호스트 주소와 빌드 경로를 담기 때문이다.
그래서 렌더러가 만든다. 생성하지 않으면 `[5]` 에서 `profile이 없습니다` 로 멈춘다.

`profiles/<PROFILE_ID>.json` 의 고정 commit 과 실행 상한은 저장소의 `profiles/p5.example.json`
에서 가져온다. 두 곳에 적으면 어긋나므로 예제 한 곳에만 둔다. 렌더된 동시 단말 수가 그 예제의
`limits.max_ues` 를 넘으면 렌더러가 멈춘다 - 그 값은 안전 상한이라 사람이 정해야 한다.

`ctl.sh` 는 정상 단말 풀 프로필 conf 를 이 순서로 찾는다.

```
1  $NORMAL_UE_CONF                           사람이 직접 지정한 경로
2  workloads/normal-ue/conf/<프로필>.conf     저장소 안에 둔 것이 있으면 그것
3  <UE_CONF_DIR>/profile-<프로필>.conf        렌더러가 만든 것
```

`3` 이 있어야 저장소를 새 호스트에 그대로 가져가도 돌아간다. CU 는 가입자 등록만 하므로
`NORMAL_UE_OAI_DIR` 과 `OCUDU_BUILD_DIR` 을 읽지 않는다 — 같은 파일을 두어도 무해하다.

ZMQ endpoint 와 셀은 이 파일에 적지 않는다. 공격마다 대수가 달라서 실행 시점에
`workloads/normal-ue` 가 `multi_ru_config.py` 로 만든다.

## DU 단독 모드 (`--du-only`)

CU 에 접속하지 않고 DU 에서만 돌리는 모드. `doctor`, `same-cell doctor`, `same-cell run`, `cell up` 이 받는다.

| | 기본 모드 | `--du-only` |
|---|---|---|
| 정상 UE 풀과 공격 UE | DU 에서 실행 | 같음 |
| CU 접속 (ssh) | 환경 점검, 증거 수집, 판정 | 없음 |
| `tools/p5-live-e2e` 래핑 | 적용 | 건너뜀 |
| CU 쪽 계측기와 탐지 엔진 | 재현기가 실행마다 띄움 | 띄우지 않음. CU 에서 따로 돌고 있는 것이 봄 |
| 봉인된 판정 (`verdict`) | 남음 | 남지 않음 |
| 필요한 설정 | profile, credentials, live E2E 설정 | profile 하나 |

공격이 실제로 나갔는지는 CU 에서 돌고 있는 계측기와 탐지 엔진의 산출물로 본다.
자격 기록을 남기려면 `--du-only` 없이 돌려야 한다.

`blind-dos` 는 이 모드에서 거부된다. 공격 전에 피해 단말의 48비트 5G-S-TMSI 를 알아야 하는데
그 값이 AMF 로그에만 나타나기 때문이다. 단말은 Registration Accept 에서 받은 GUTI 를
`openair3/NAS/NR_UE/nr_nas_msg.c` 의 `process_guti` 로 저장만 하고 찍지 않는다.
두 campaign 묶음은 둘 다 `blind-dos` 를 포함하므로 같은 이유로 거부된다.
## `doctor` 검증 범위

`doctor`는 실행 환경의 정합성을 fail-closed로 검사한다(`tools/reproctl.py`, `tools/ctl.sh`).

- **공통 checkout (`reproctl.py checkout`)**: Git clone 여부, `integration.lock.json`의 `reproducer.minimum_commit` 이상 여부, 추적 파일 변경 없음(`clean`), `reproducer.required_files`에 기록된 파일의 SHA-256 일치.
- **profile 및 원격 CU (`reproctl.py doctor --profile <NAME>`)**:
  - manifest 13개 유효성(`reproducers/*/reproducer.json`)
  - profile의 `configured=true`, `lab_only=true`, `telemetry.period_ms=100`, `limits`, `target_allowlist`, `credentials_file` 권한(`0600` 이하)
  - `p5` backend인 경우 `LIVE_E2E_CONF` 권한(`0600` 이하)·경로 일치 확인 후 SSH로 CU의 `tcpdump`·`tshark`, detector·telemetry `.deployed-revision`(profile에 적힌 commit과 비교), 실행 파일·`detector.json`·`dashboard_sender.py`·CA 파일 존재를 확인하고 SHA-256을 계산해 출력한다(detector/config SHA-256은 `integration.lock.json` 대조가 아니라 존재 확인 및 해시 수집이다).
  - OTA profile은 SDR serial 2개 이상과 `shielding_confirmed=true`를 확인한다.
- **로컬 모듈 (`tools/ctl.sh doctor [ID|all]`)**: 위 검사 후 대상 모듈(기본 `all`)의 로컬 설정 파일 존재와 OAI UE 바이너리의 공격 마커·게이트 마커를 확인한다.
- **`same-cell doctor`**: 위 profile·CU 검사 + 로컬 `timeout`·`tshark` 존재 확인 + `normal-ue doctor --count <대수>` + live L3 7종의 로컬 설정·바이너리 확인.

## 환경 준비(`setup`)와 환경변수

`./tools/ctl.sh setup <ID|all>`은 추적되지 않는 모듈 `conf/*.conf`가 없을 때 예제에서 `0600`으로 생성하고, 기준 OAI 저장소(`/root/OAI` 또는 `OAI_BASE`)에서 공격별 고정 commit(`rrc-storm`은 `1c2f4d3c...`, 그 외 6종은 `6d6782b4...` 로컬 패치 재생성)의 worktree를 만든 뒤 모듈 빌드기를 호출한다. 시스템 패키지, OCUDU, Open5GS, 가입자 설정, SSH 키, RF 케이블은 자동 설치·생성하지 않는다.

기본 경로가 다른 호스트는 profile의 `environment` 또는 셸 환경변수로 아래 키를 오버라이드할 수 있다(`--profile` 지정 시 profile 값이 runner로 전달된다).

| 구분 | 지원 변수 |
|---|---|
| OAI 경로 | `OAI_BASE`, `RRC_OAI`, `BLIND_OAI`, `UPLINK_OAI`, `AUTH_TIMEOUT_OAI`, `DOWNLINK_IMSI_OAI`, `UE_CAPABILITY_OAI`, `NAS_DESYNC_OAI` |
| 모듈 설정 | `RSS_CONF`, `BLIND_CONF`, `UPLINK_CONF`, `AUTH_STALL_CELL_CONF`, `DOWNLINK_IMSI_CONF`, `UE_CAPABILITY_CONF`, `NAS_DESYNC_CONF`, `NORMAL_UE_CONF` |

- `auth-timeout`을 `tools/ctl.sh`로 실행할 때는 **`AUTH_STALL_CELL_CONF`**(`conf/auth-stall-cell.conf`)를 사용한다. `AUTH_TIMEOUT_CONF`는 레거시 direct 4-cell runner(`auth-timeout-run` 등) 전용이다.
- `CU_DASHBOARD_ENV`는 `reproctl.py`가 `[A-Za-z0-9._-]`를 허용하지만 `uplink-credential-flood-run`·`nas-counter-desync-run`은 `^[a-z0-9][a-z0-9-]{0,31}$`만 허용하므로 소문자·숫자·하이픈(`p1`, `p4`, `p5`)만 사용한다.
- 현재 OTA 실행 adapter는 없으므로 OTA profile의 `setup|run|campaign`과 `same-cell run|campaign`은 실패하고 [포팅 가이드](../PORTING-GUIDE.md)를 안내한다.

## 공통 산출물과 `replay`·`report`·`verify` 범위

공통 입력 runner(`@common-signal` 기반 AN fixture 6종)는 `profile.run_root`(또는 `RAN_REPRO_RUN_ROOT`) 아래에 다음 7개 파일을 원자적으로 생성한다.

```text
runs/<run-id>/
├── run.json
├── observations.jsonl
├── oracle.jsonl
├── detector.jsonl
├── verdict.json
├── report.md
└── evidence_manifest.json
```

`./tools/ctl.sh verify`, `report`, `replay`는 `tools/reproctl.py`가 `profile.run_root` 아래 **정확히 위 7개 파일만 있는 디렉터리**(AN fixture 실행)를 검증·조회·재실행할 때만 사용한다. live L3 실행(`tools/p5-live-e2e`, `same-cell`, `nas-counter-desync-run` 등)은 `LIVE_E2E_RUN_ROOT`나 모듈 `RUN_ROOT`에 `live/`·`mechanism.json`·`same-cell-*` 등을 함께 남기므로 `tools/verify_live_e2e.py` 또는 각 모듈의 `analysis/verify_*.py`로 판정한다.

각 ID의 전체 재현 유형·자격 상태·주장 경계는 [공격 카탈로그](ATTACK-CATALOG.md)와 [주장과 한계](ATTACK-CATALOG.md#주장과-한계)를 따른다.
