<a id="readme-top"></a>

<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/portran-slogan-dark-transparent.png">
  <img src="docs/assets/portran-slogan-light-transparent.png" alt="PortRAN — Passive security for the 5G RAN" width="560">
</picture>

# 기지국 공격 재현 도구

팀 5G/O-RAN 테스트베드에서 기지국 공격을 재현하고 탐지·대응기 입력과 정답을 검증하는 도구 모음

[문서 보기 »](docs/README.md) · [실행 가이드](docs/E2E-EXECUTION-GUIDE.md) · [공격 카탈로그](docs/ATTACK-CATALOG.md)

</div>

<details>
<summary>목차</summary>

1. [프로젝트 소개](#프로젝트-소개)
   - [사용 기술](#사용-기술)
2. [시작하기](#시작하기)
   - [사전 준비](#사전-준비)
   - [설치](#설치)
3. [사용법](#사용법)
4. [저장소 구조](#저장소-구조)
5. [문서 목록](#문서-목록)
6. [한계](#한계)
7. [팀·연계 저장소](#팀연계-저장소)
8. [참고](#참고)

</details>

## 프로젝트 소개

이 저장소는 팀 소유 O-RAN IDS/IPS 테스트베드에서 5G 기지국 공격과 이상 신호를 통제된 조건으로 재현한다. 기지국(CU/DU)·코어·detector 소스는 수정하지 않고 UE 측만 수정하거나 격리된 입력을 생성해 탐지·대응기의 입력과 정답을 검증한다. RF 차폐 환경 또는 격리된 가상 RF에서만 사용한다.

| 룰 ID | 공격명 | `tools/ctl.sh` ID | 모듈 문서 |
|---|---|---|---|
| L3-01-V | RRC UE 컨텍스트 고갈 | `rrc-storm` | [rrc-signaling-storm](reproducers/rrc-signaling-storm/README.md) |
| L3-01-O | 인증 응답 미전송형 연결 컨텍스트 고갈 | `auth-timeout` | [authentication-timeout-exhaustion](reproducers/authentication-timeout-exhaustion/README.md) |
| L3-20 | 현재 유효 5G-GUTI 재사용형 Blind DoS | `blind-dos` | [blind-dos](reproducers/blind-dos/README.md) |
| L3-21 | 무효·위조 자격증명 실패 플러드형 상향 DoS | `uplink-credential-flood` | [uplink-dos](reproducers/uplink-dos/README.md) |
| L3-24 | 비정상 Identity Response·식별자 노출 | `downlink-imsi` | [downlink-imsi-extractor](reproducers/downlink-imsi-extractor/README.md) |
| L3-14 | 보안 전 UE Capability Information 주입 | `ue-capability` | [ue-capability-hijacking](reproducers/ue-capability-hijacking/README.md) |
| L3-06 | 요청되지 않은 NAS SecurityModeReject 결과 | `l3-06` | [nas-counter-desynchronization](reproducers/nas-counter-desynchronization/README.md) |

라이브 모듈 `AN-02`(상향 식별자 노출), 레거시 단발 MAC 변조(`uplink-dos`), 그리고 공격 1.0 자격 범위 밖의 AN 탐지 회귀 fixture 5종(`AN-01`, `AN-06a`, `AN-04`, `AN-07`, `AN-08`)은 [공격 카탈로그](docs/ATTACK-CATALOG.md)에서 관리한다.

현재 자격 상태는 `p1` 정상 UE 5대 `same-cell` 42/42 통과([p1 clean-origin 자격 기록](artifacts/p1-clean-origin-live-e2e-20261119/README.md)), `p5` 개별 3/3 통과, `OTA`는 `pending`이다.

### 사용 기술

- OCUDU 26.10 (srsRAN 기반) gNB (CU/DU)
- OAI 2026.w38 UE
- Open5GS
- TeleRAN (100 ms eBPF 프록시) · FlexRIC (O-RAN 테스트베드 RIC, E2 폐루프는 별도 범위)
- ZMQ 가상 RF
- Python / Bash

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

## 시작하기

### 사전 준비

현재 실행 자격이 확인된 환경은 `p1`·`p5` ZMQ이며, `p4` 등 동일 스택 ZMQ 호스트는 포팅 가능하다(미자격). 실 SDR 차폐 `OTA` 실행 adapter는 미구현이다([PORTING-GUIDE.md](PORTING-GUIDE.md)).

- `profiles/<env>.json`, `credentials_file`, `LIVE_E2E_CONF`, 모듈 `conf/*.conf`는 Git 밖에 권한 `0600` 이하로 준비한다.
- 시스템 패키지는 `setup` 이 자동 설치하지 않음. `tcpdump` 는 양쪽에 필요함. `tshark` 는 와이어 대조표에만 쓰므로 없어도 판정이 성립함 - 모듈이 그 대조를 `unmeasured` 로 적고 넘어감(`reproducers/uplink-imsi-extractor/analysis/verify_run.py:129`). 쓰는 자리는 두 곳임: CU 에서는 `downlink-imsi` 와 `ue-capability` 가 ssh 로 캡처를 읽을 때, DU 에서는 공격 실행이 그 자리에서 F1 관측표를 만들 때임
- `doctor`는 `integration.lock.json`에 기록된 필수 파일 SHA-256과 clean checkout, CU `tcpdump`·`tshark`·`.deployed-revision`을 검사하며, `same-cell doctor`는 DU `timeout`·`tshark`와 정상 UE 풀과 L3 7종 준비 상태를 추가 확인한다.

### 설치

DU 에서 네 걸음임. 사람이 고치는 파일은 `conf/testbed.conf` 하나이고, 단말 설정과 기지국 설정,
컨트롤러 프로필, 코어 가입자 묶음은 `tools/testbed-render` 가 만듦.

```bash
git clone https://github.com/portranproject/ran-attack-reproducers.git
cd ran-attack-reproducers

cp conf/testbed.conf.example conf/testbed.conf   # 반드시 채우는 칸 여섯 개는 아래 "반드시 채워야 하는 값"
chmod 600 conf/testbed.conf

sudo tools/testbed-render          # .local/ue, .local/gnb, profiles/<PROFILE_ID>.json, 가입자 묶음을 만듦
sudo tools/ctl.sh setup all        # 모듈별 OAI 작업 트리를 뽑아 빌드. 렌더보다 먼저 돌리면 프로필이 없어 멈춤
sudo tools/ctl.sh same-cell doctor # 준비 상태 점검
sudo ./run.sh                      # 공격과 등급을 고름
```

CU 에서는 단말 설정도 기지국 설정도 필요 없고 가입자 등록만 하므로 `tools/testbed-render --csv-only <폴더>`
와 `tools/testbed-core-apply` 를 돌림. 두 호스트를 어느 순서로 올리는지는 아래 "ZMQ 가상환경 설정 순서" 가
전부임. CU 연동으로 종단 검증까지 돌릴 때만 위 "사전 준비" 의 `credentials_file` 과 `LIVE_E2E_CONF` 가 더 필요함.

### ZMQ 가상환경 설정 순서

무선 장비 없이 ZMQ 로 도는 테스트베드 기준임. 실측 2026-11-30, AWS p1.

사람이 채우는 파일은 `conf/testbed.conf` 하나임. 단말 설정, 코어 가입자 등록 파일,
브로커 설정, 컨트롤러 프로필, 기지국 설정은 `tools/testbed-render` 가 그 파일에서 만듦.

| 걸음 | 어디서 | 무엇 |
|---|---|---|
| 1 | 코어 | 가입자를 등록할 Open5GS 를 띄움 |
| 2 | CU | `conf/testbed.conf` 를 채움 |
| 3 | CU | `sudo tools/testbed-core-version <판>` 으로 코어 판을 맞추고 가입자를 등록함. 판을 바꾸지 않으면 `sudo tools/testbed-core-apply` 로 가입자만 등록 |
| 4 | CU | 계측기와 탐지기를 띄움 |
| 5 | DU | `conf/testbed.conf` 를 CU 와 같은 내용으로 채움 |
| 6 | DU | `sudo tools/testbed-render` |
| 7 | DU | `sudo tools/ctl.sh setup all` |
| 8 | DU | 기지국을 띄우고, 기동이 띄운 단말이 있으면 내림 |
| 9 | DU | `./run.sh` 로 공격과 등급을 고름 |

순서에서 틀리기 쉬운 자리 셋임.

- 6번을 7번보다 먼저 돌릴 것. 렌더 산출물이 없으면 `setup all` 이 진행되지 않음
- 공격 실행 전에 기동 단말을 내릴 것. 남아 있으면 모든 판이 `기존 OAI UE가 있습니다` 로 멈춤
- CU 를 DU 보다 먼저 띄울 것

#### 반드시 채워야 하는 값

렌더가 자리표를 거부하는 키 8개임.

| 키 | 맞춰야 하는 상대 |
|---|---|
| `SUBSCRIBER_IMSI_FIRST` | Open5GS 등록값 |
| `SUBSCRIBER_KEY` | Open5GS 등록값 |
| `SUBSCRIBER_OPC` | Open5GS 등록값 |
| `UE_IPV4_FIRST` | Open5GS 세션 풀과 겹치지 않는 주소 |
| `OCUDU_BUILD_DIR` | DU 박스의 기지국 빌드 경로 |
| `INVALID_IMSI` | Open5GS 에 없어야 함 |
| `INVALID_KEY` | 등록값과 달라야 함 |
| `INVALID_OPC` | 등록값과 달라야 함 |

뒤의 셋은 인증 실패를 일으키는 공격의 재료임. 코어에 등록되면 그 공격이 성립하지 않음.

`SUBSCRIBER_COUNT` 와 `NORMAL_UE_COUNT` 는 기본값이 0 이므로 실제 수를 적어야 함. 나머지 키는
기본값이 있어 비워도 됨. `CU_PRIVATE_IP` 와 `DU_PRIVATE_IP` 를 비우면 렌더가 F1-C 연관
(SCTP 38472)에서 두 주소를 읽음. `OCUDU_CONFIG_DIR` 을 비우면 기지국 설정을 만들지 않음.

#### 설정 파일에 없는 값 셋

값이 어긋나도 오류 메시지가 없는 쪽으로 깨지므로 따로 확인할 것.

| 값 | 지금 어디에 | 어긋나면 |
|---|---|---|
| 무선 가정 `BAND=78`, `NUMEROLOGY=1`, `PRB=51` | `rss-broker-witness` 의 기본값 | 기지국이 다른 대역이면 단말이 붙지 못함 |
| ZMQ 끝점 수 | `정상 단말 수 + 공격 프로세스 수`. `workloads/normal-ue` 가 실행 시점에 만듦 | 기지국의 RU 끝점 수와 다르면 공격 시도가 0 이 됨 |
| 탐지 쪽 셀 한도 | CU 쪽 실행기가 물음 | 등급 문턱이 그 값의 0.9 배이므로 판정이 달라짐 |

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

## 사용법

준비가 끝난 DU 호스트에서 사용자 화면을 시작한다.

```bash
./run.sh
```

1. **가상 환경**을 고르면 이 DU의 설정을 자동으로 읽는다. 순서는 `RAN_REPRO_PROFILE_ID` → `profiles/du.json` → `backend=p5`, `configured=true`인 유일한 실제 설정이다. 설정이 없거나 여러 개라 결정할 수 없으면 안내를 표시한다. 프로필 선택 메뉴는 없다.
2. **L3 공격**을 고른 뒤 **준비 점검 → 정상 대조 → 공격 phase** 순서로 실행한다. L3 7종 전체를 검증하려면 **3세트 캠페인**을 고른다. 작업을 선택하면 실행 ID를 자동 생성해 바로 실행하며 추가 입력은 없다.
3. **실장비 환경**에서는 공격별 **USRP ↔ gNB 동작 설명 모션**을 볼 수 있다. OTA 실행 adapter는 미구현이며 모션은 실장비를 실행하거나 실행 결과를 표시하지 않는다.

`./run.sh --dry-run`은 실제 실행 없이 생성 명령을 확인하고, `--no-anim`은 애니메이션을 끈다. `--frames <DIR>`은 ZMQ·USRP 모션의 텍스트 프레임을 저장한다. 상세 옵션은 `./run.sh --help`를 따른다.

모션은 실행 전 동작 설명이다. 실제 실행 중에는 준비 점검·정상 UE 기준선·관측 경과·결과 수집 상태와 로그 경로를 표시한다. `Ctrl-C`는 runner에 중단을 전달하고 UE·수집기를 정리한 뒤 종료한다.

패치 적용과 UE 바이너리 빌드는 위 설치 단계에서 `tools/ctl.sh setup/build`로 수행한다. `run.sh`는 준비된 바이너리를 공식 `same-cell` runner로 실행한다. 자동화·개별 모듈·AN fixture용 명령은 `tools/ctl.sh`에 유지한다([컨트롤러 가이드](docs/CONTROL-GUIDE.md)).

`same-cell` 결과는 `LIVE_E2E_RUN_ROOT` 에 저장되고 모듈마다 자기 판정기가 판정함(`reproducers/<모듈>/analysis/verify_*.py`). `tools/verify_live_e2e.py` 는 `tools/p5-live-e2e` 묶음 실행이 부르는 것이고 `same-cell` 경로는 쓰지 않음.

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

### 묶음으로 돌릴 때 (`campaign`)

`./tools/ctl.sh same-cell campaign <묶음> --profile <env> --sets 3 --enable` 은 모듈마다
`control -> attack` 을 고정 순서로 세 세트 돌림(`--sets` 는 3 으로 고정됨. 다른 값이면 멈춤).
묶음 셋이 있고 들어가는 모듈이 다름.

| 묶음 | 모듈 7종 | 쓰는 데 |
|---|---|---|
| `final-live` | `rrc-storm`, `auth-timeout`, `blind-dos`, `uplink-credential-flood`, `downlink-imsi`, `ue-capability`, `uplink-identifier-exposure` | 최종 산출. 전부 단말 패치로 쏨 |
| `l3-live` | 위에서 `uplink-identifier-exposure` 대신 `nas-counter-desynchronization` | L3 룰 7종 그대로 |
| `eval-live` | `l3-live` 에서 `ue-capability` 를 빼고 `uplink-identifier-exposure` 를 넣음 | 공격과 이상 신호의 등급이 갈리는지 봄 |

`nas-counter-desynchronization`(`l3-06`)은 CU 에 ssh 로 들어가 계측기와 탐지기를 직접 띄우는
방식으로만 돌음. CU 에서 솔루션이 이미 돌고 있는 배치에서는 그것과 충돌하므로 DU 단독
경로에 들어 있지 않음 - 그래서 최종 산출 묶음은 그 모듈을 쓰지 않음.

### 등급이 있는 공격

두 모듈이 `--severity medium|high` 를 받음. 나머지는 등급이 없음.

| 모듈 | medium | high |
|---|---|---|
| `rrc-storm` (UE 컨텍스트 고갈) | 프로세스 6개 x 공격 단말 1대, 정상 단말 6대 | 프로세스 6개 x 공격 단말 3대, 정상 단말 3대 |
| `blind-dos` | 프로세스당 공격 단말 1대 | 프로세스당 3대. 다만 경보 등급은 손잡이가 아니라 코어 판이 정함 - 아래 |

이 표의 수는 `same-cell run` 을 바로 돌릴 때 적용됨. `--count` 를 주면 그 값이 이기고, `campaign` 묶음은 프로필 conf 에 박힌 수를 따로 쓰므로 등급과 무관함.

`rrc-storm` 의 high 가 정상 단말을 줄이는 까닭은 봉우리가 공격 단말의 재시도 속도로 정해지고
그 속도가 DU 의 CPU 에 묶여 있기 때문임. 정상 단말을 늘리면 상시 컨텍스트는 늘지만 폭주가
느려져 봉우리가 내려감(실측 2026-11-30 c6i.2xlarge: 정상 10대에서 봉우리 64, 6대에서 76~113,
3대에서 102~120). 증인 단말의 상한은 10대임 - 그 이상은 패치된 단말이
`Assertion (10 >= nrue_ru_count)` 로 죽음.

경보를 읽을 때 주의: `L3-01-V` 의 등급은 사건이 난 주기의 값으로 정해지므로 high 가
`ALERT RAISE` 가 아니라 `ALERT UPDATE` 줄에 나옴. RAISE 만 보면 high 판을 medium 으로 읽음
(실측 2026-11-30: 같은 실행이 `RAISE uectx=26/96 severity=medium` 뒤 `UPDATE uectx=88/96
severity=high`. 그 구간의 봉우리는 109 였음). 등급을 확인할 때는 그 실행 구간의 RAISE 와
UPDATE 를 같이 볼 것.

`blind-dos` 의 high 는 피해 단말의 NG 컨텍스트가 즉시 해제되는지로 갈리므로 코어 판이
`v2.7.0` 이어야 함. `v2.7.1` 이상은 그 자리에 `HOLDING_NG_CONTEXT` 가 들어가 즉시 해제를 하지
않으므로 등급이 medium 에서 멈춤(실측 2026-11-30 v2.7.6: 공격 효과는 재현되고
`victim_released=0`, 실제 해제는 약 10초 뒤). 까닭과 판 선택은
[테스트베드 설정 파일](docs/TESTBED-CONFIG-FILES.md) 6절에 있음.

### DU 단독으로 돌릴 때

CU 에서 계측기와 탐지 엔진이 이미 돌고 있는 배치에서는 `--du-only` 로 돌려 CU 에 접속하지
않음. 이때 두 가지를 맞춰야 판정이 성립함.

| 맞출 것 | 까닭 |
|---|---|
| `CU_EVIDENCE=external` | 판정기가 CU 증거를 비우고 실행 ID 에서 세션 시각을 꺼냄 |
| 실행 ID 에 `YYYYmmddTHHMMSSZ` 토막 | 그 시각을 `--run-id` 에서 읽음. 없으면 판정이 실패함 |

끝점이 15개를 넘는 구성(공격 슬롯 + 정상 단말)에서는
`AUTH_STALL_CELL_DIAGNOSTIC_MAX_ENDPOINTS` 와 `NORMAL_UE_BROKER_MAX_ENDPOINTS` 를 실행에
직접 넘길 것. 실행 스크립트가 그 값을 내보내지만 브로커까지 전달되지 않아 생성기의
기본 상한 15 가 적용됨.

## 저장소 구조

```text
├── run.sh                  # DU에서 실행하는 사용자 메뉴·공격 모션
├── reproducers/            # L3 7종 + AN-02 라이브 + AN 5종 회귀 모듈
├── workloads/              # same-cell 정상 UE 풀(normal-ue) 및 ZMQ broker
├── docs/                   # 문서 인덱스, 실행·카탈로그·명명 가이드, research/, history/
├── artifacts/              # 봉인된 판정·요약·SHA-256 (원시 로그 제외)
├── profiles/               # p1/p4/p5/ota/live-e2e 예제 (실제 profile·키는 Git 밖)
├── tools/                  # ctl.sh 내부 CLI, reproctl.py, p5-live-e2e, 판정·fixture 도구
├── schemas/                # module/profile/run/verdict/evidence JSON 스키마
├── tests/                  # 플랫폼·컨트롤러·live E2E 단위 테스트
├── PORTING-GUIDE.md        # 호스트 선행조건, 환경 포팅, p5·차폐 OTA 운영 체크리스트
├── AGENTS.md / CLAUDE.md   # AI 에이전트 작업 규칙 (CLAUDE.md -> AGENTS.md)
└── NOTICE.md               # 격리 테스트베드 사용 범위·비라이선스 고지
```

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

## 문서 목록

- [docs/README.md](docs/README.md) — 저장소 전체 문서 인덱스
- [docs/E2E-EXECUTION-GUIDE.md](docs/E2E-EXECUTION-GUIDE.md) — `p1`/`p5` 설치, `same-cell` 토폴로지, E2E 합격 조건
- [docs/CONTROL-GUIDE.md](docs/CONTROL-GUIDE.md) — `tools/ctl.sh` CLI·`doctor` 범위·환경변수·산출물 구분
- [docs/ATTACK-CATALOG.md](docs/ATTACK-CATALOG.md) — L3 7종, AN-02 라이브, AN 5종 카탈로그, 재현 수준, 주장과 한계
- [docs/ATTACK-REFERENCES.md](docs/ATTACK-REFERENCES.md) — 모듈별 외부 레퍼런스 URL 및 자체 구현 범위
- [docs/NEW-MODULE-GUIDE.md](docs/NEW-MODULE-GUIDE.md) — 신규 모듈 추가 절차 및 `tools/ctl.sh`·lock 제약
- [docs/NAMING-CONVENTIONS.md](docs/NAMING-CONVENTIONS.md) — 디렉터리·문서·ID 명명 규칙과 lock 예외
- [docs/history/README.md](docs/history/README.md) — 이력 및 `docs/research/` RSS 연구 6종 안내
- [PORTING-GUIDE.md](PORTING-GUIDE.md) — 호스트 선행조건, 환경 포팅, p5·차폐 OTA 운영 체크리스트
- [artifacts/README.md](artifacts/README.md) — 루트 21개 + 모듈 11개 봉인 증거 인덱스

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

## 한계

- **OTA 미구현**: 실 SDR 차폐 OTA 실행 adapter가 미구현이므로 모든 OTA 자격은 `pending` 상태다.
- **원인 범위 제한**: 결과·관측 에뮬레이션 3종(`L3-24`, `L3-14`, `L3-06`)과 AN 회귀 fixture 6종은 RF overshadowing·MITM·NAS counter wrap 등 원 공격 원인을 재현하거나 주장하지 않는다.
- **ZMQ 시간축·일반화 불가**: ZMQ 가상 RF는 실제 무선 시간축과 다를 수 있으며, `p1`·`p5` 결과를 다른 환경이나 상용망으로 일반화하지 않는다.
- **서비스 거부·E2 폐루프 범위 밖**: `p1` 42/42에서 `service_impact`는 전 종 `not_observed`이며, E2 폐루프 대응은 이 저장소 범위 밖이다.

자세한 내용은 [주장과 한계](docs/ATTACK-CATALOG.md#주장과-한계)와 [이력 한계 문서](docs/history/testbed-limitations.md)를 본다.

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>

## 팀·연계 저장소

"O-RAN 기반 5G 기지국 위협 탐지" 팀 프로젝트의 공격 재현 저장소다. `integration.lock.json`에 고정한 연계 저장소는 다음과 같다.

- 탐지기 (`766f5569...`): [portranproject/detection](https://github.com/portranproject/detection)
- 텔레메트리 (`7550153a...`, 100 ms): [portranproject/telemetry](https://github.com/portranproject/telemetry)
- 대시보드 (`01a1a44a...`): [portranproject/dashboard](https://github.com/portranproject/dashboard)

사용 범위와 비라이선스 고지는 [NOTICE.md](NOTICE.md)에 있다(루트 `LICENSE` 파일 없음).

## 참고

- 기반 오픈소스 프로젝트: OCUDU, OpenAirInterface 5G (OAI), Open5GS
- 모듈별 논문·표준·공개 구현 출처와 제3자 라이선스 고지: [docs/ATTACK-REFERENCES.md](docs/ATTACK-REFERENCES.md), [reproducers/rrc-signaling-storm/NOTICE.md](reproducers/rrc-signaling-storm/NOTICE.md)

<p align="right">(<a href="#readme-top">맨 위로</a>)</p>
