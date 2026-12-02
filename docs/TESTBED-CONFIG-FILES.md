# 테스트베드 설정 파일 - CU 와 DU 에 무엇을 두는가

실측 2026-11-30, AWS p1(골든 AMI).

사람이 손으로 채우는 것은 저장소의 `conf/testbed.conf` 하나임. 그 파일을 CU 와 DU 에 같은
내용으로 두면 두 박스의 나머지 설정이 거기서 생성됨. 우리가 만드는 것은 전부 저장소 아래
`.local/` 에 모으므로, 저장소를 다른 호스트로 옮겨도 경로가 따라감.

```
                  사람이 채움                   생성기가 만듦
                  ───────────                   ─────────────
  CU ─ <repo>/conf/testbed.conf ──┬─ testbed-core-apply ─> 코어 mongo 가입자 16명
                                  │
  DU ─ <repo>/conf/testbed.conf ──┴─ testbed-render ──┬─> <repo>/.local/ue/*.conf   단말 설정
                                                      ├─> <repo>/profiles/<ID>.json 컨트롤러 프로필
                                                      └─> <기지국 설정폴더>/du-*.yaml 기지국 ZMQ 설정
                                  │
                                  └─ ctl.sh setup all ─> <repo>/.local/oai/<모듈>   OAI 트리와 빌드
```

저장소 아래에 모은 것:

| 무엇 | 자리 |
|---|---|
| 사람이 고치는 단일 설정 | `<repo>/conf/testbed.conf` (0600, `.gitignore` 가 제외) |
| 단말 설정과 가입자 묶음 | `<repo>/.local/ue/` |
| OAI 작업 트리와 빌드 | `<repo>/.local/oai/<모듈>/` |
| 기지국 설정 | `<repo>/.local/gnb/` |
| 실행 중 상태 | `<repo>/.local/state/` |
| 실행 산출물 | `<repo>/.local/run/` |

호스트마다 다른 입력은 단일 설정에 적어 받음. 우리 것이 아니므로 저장소 안으로 옮기지 않음:

| 칸 | 기본값 | 무엇 |
|---|---|---|
| `OAI_BASE` | `/root/OAI` | 기준 OAI 저장소. 여기서 모듈 트리를 worktree 로 뽑음 |
| `OCUDU_BUILD_DIR` | - | 기지국 바이너리 폴더(`apps/du/odu`) |
| `OCUDU_CONFIG_DIR` | - | 기지국이 읽는 설정 폴더. 렌더한 yaml 을 여기에 둠 |
| `CORE_CONTAINER` | `open5gs_5gc` | 가입자를 등록할 코어 컨테이너 이름 |

## 1. 두 박스에 같이 두는 것

| 파일 | 경로 | 권한 | 누가 만드나 | 담는 것 |
|---|---|---|---|---|
| 단일 테스트베드 설정 | `<repo>/conf/testbed.conf` | `0600 root:root` | 사람이 `conf/testbed.conf.example` 에서 채움 | 키 21개. 사설 주소 2개, 가입자 키와 OPc, 대수, OAI 와 OCUDU 경로 |

키 21개 중 `CORE_CONTAINER` 만 `testbed-core-apply` 가 읽고, 나머지 20개는 `testbed-render` 가 읽음
(기계로 셈). CU 에서 도는 것은 그 둘뿐이고 `core-apply` 가 `render --csv-only` 를 불러 가입자 묶음을
만들므로, CU 도 가입자 키들을 읽음. 그래서 파일은 양쪽에 같은 내용으로 둠.
자리표(`replace-with-`)가 하나라도 남으면 생성기가 멈춤. 가입자 키와 OPc 는 코어의
`open5gs.env` 에 있는 값을 그대로 넣음.

`CU_PRIVATE_IP` 와 `DU_PRIVATE_IP` 는 비워 두어도 됨. 비우면 생성기와 `ctl.sh` 가 지금 맺어진
F1-C 연관(SCTP 38472)에서 두 주소를 읽어 컨트롤러 프로필과 모듈 설정을 채움. DU 는 CU 와 F1 을
맺지 않으면 돌지 않으므로 그 연관이 두 주소를 다 말해 줌. 적어 넣으면 적은 값이 이기고,
그때만 기지국 설정(`du-broker-default.yaml`, `du-2cell-zmq.yaml`)도 같이 만듦 - 끌어온 주소로
남의 설정 파일을 덮지 않기 위해 그 둘을 가름.
실측 2026-11-30(새 p1): 두 칸을 비우고 생성기가 `프로필 주소는 F1-C 연관에서 읽음: CU 172.31.1.10,
DU 172.31.1.11` 을 찍었고 기지국 설정은 만들지 않았음.

## 2. CU 에만 두는 것

| 파일 | 경로 | 권한 | 누가 만드나 | 담는 것 |
|---|---|---|---|---|
| 코어 가입자 | 코어 컨테이너의 mongo | - | `tools/testbed-core-apply` | IMSI 16명. 컨테이너를 재시작하지 않음 |
| 코어 판 지정 | `/root/OCUDU/docker/docker-compose.yml` 의 `OPEN5GS_VERSION` | - | `tools/testbed-core-version` | blind-dos 의 피해 단말 해제를 보려면 `v2.7.0`(아래 6절) |
| CU F1/E2 주소 | `/root/OCUDU/configs/cu.yaml` | `0644 root:root` | `dist/p1/ctl.sh fix-ip` | F1-C 바인드 주소, AMF 주소 |
| 솔루션 묶음 | `/home/ubuntu/portran-project/` | - | 배포 묶음을 풀고 `./build.sh release` | 바이너리와 설정 6개. 판은 `versions.toml` 이 정함 |
| 대시보드 CA | `/home/ubuntu/dashboard-ca.pem` | `0600` | 사람이 받아 둠 | 수집 서버 인증서 검증용. `system` 으로 두면 운영체제 목록을 씀 |
| 실행 설정 | `out/run/{detector,sender}.json`, `answers.env` | `0644 root:root` | `./run.sh` 가 답을 반영해 적음 | 셀 용량, 보고 주기, 수집 주소. 다음 실행의 기본값 |

## 3. DU 에만 두는 것

| 파일 | 경로 | 권한 | 누가 만드나 | 담는 것 |
|---|---|---|---|---|
| 단말 설정 묶음 | `<repo>/.local/ue/*.conf` | `0600 root:root` | `tools/testbed-render` | 정상 6대, 공격 10대, 역할별 묶음, 코어에 없는 IMSI 1대, 등록된 IMSI 에 틀린 키를 쓰는 1대(`wrong-key.conf`) |
| 정상 단말 풀 프로필 | `<repo>/.local/ue/profile-<PROFILE_ID>.conf` | `0600` | 같은 생성기 | 정상 단말의 OAI 경로와 기본 대수 |
| 컨트롤러 프로필 | `<저장소>/profiles/<PROFILE_ID>.json` | `0600` | 같은 생성기 | `--profile` 이 읽는 주소, SSH 사용자, 고정 commit, 실행 상한 |
| 기지국 설정 | `<repo>/.local/gnb/du-broker-default.yaml`, `du-2cell-zmq.yaml` | `0644` | 같은 생성기 | 셀 하나(브로커)와 셀 둘(ZMQ) 배치 |
| DU F1/E2 주소 | `/root/OCUDU/configs/du.yaml` | `0644` | `dist/p1/ctl.sh fix-ip` | CU 목적지 주소, 자기 바인드 주소 |
| 모듈별 설정 | `<저장소>/reproducers/*/conf/*.conf` | - | `./tools/ctl.sh setup` | 모듈마다 단말 설정 경로와 대수 |
| 랩 증거 | `<repo>/.local/clock-evidence.txt` | `0600 root:root` | 사람이 두 호스트의 `chronyc tracking` 을 모아 둠 | blind-dos 의 교차 호스트 순서 판정 근거 |

`blind-dos` 의 `conf/blind.conf` 는 생성 직후 네 칸이 빈 상태로 나오고, 비어 있으면 러너가
프로세스를 띄우기 전에 멈춤. 사람이 실측값으로 채움.

| 칸 | 무엇을 넣나 |
|---|---|
| `CLOCK_EVIDENCE_SHA256` | 위 시계 증거 파일의 SHA-256 |
| `CLOCK_SYNC_METHOD`, `CLOCK_OFFSET_NS`, `CLOCK_UNCERTAINTY_NS` | 측정값. `unmeasured` 나 `null` 은 러너가 거부함 |
| `LAB_INVENTORY_SHA256` | 가입자 묶음(`<repo>/.local/ue/core-subscribers.csv`)의 SHA-256 |
| `VICTIM_PROFILE_FINGERPRINT`, `ATTACKER_PROFILE_FINGERPRINT` | 피해 단말과 공격 단말 설정 파일의 SHA-256. 두 값이 같으면 거부함 |

이 다섯 칸은 `ctl.sh setup` 이 채움(2026-11-30 부터). 시계 증거 파일이 없으면 이 호스트의
`chronyc tracking` 을 담아 `0600` 으로 만들고, 불확실도는 루트 분산 + 루트 지연의 절반으로
계산해 넣음(NTP 의 최대 오차 셈법). 해시 넷은 그 파일, 가입자 묶음, 피해 단말 설정,
공격 단말 설정에서 바로 계산함.

한 호스트의 시계만 담는 까닭: 이 모듈은 DU 에서 캡처를 뜨고 그 캡처의 시각으로만 판정하므로
판정의 전제는 DU 의 시계 하나임. CU 에서 증거를 받아오는 방식(`CU_EVIDENCE=cu-remote`)으로
돌릴 때는 두 호스트의 출력을 모아 그 파일에 함께 담아야 함.

실측 2026-11-30(새 p1): 설정과 시계 증거를 지우고 `ctl.sh setup blind-dos` 를 돌리자
`시계 증거 생성` 과 `랩 증거 채움: 시계 불확실도 286140 ns` 를 찍고 64자 해시 칸 4개를
채웠음. 그 설정으로 실행이 끝까지 돌았음(종전에는 `CLOCK_EVIDENCE_SHA256 must be a
lowercase SHA-256` 으로 멈췄음).

## 3.1 사람이 채우는 것은 전부 몇 개인가

실측 2026-11-30, 새 p1 에서 처음부터 돌려 세었음. 아래 셋 말고는 손으로 적는 값이 없음.

| 사람이 하는 것 | 어디 | 왜 사람이 하나 |
|---|---|---|
| `<repo>/conf/testbed.conf` 를 양쪽에 둠 | CU, DU | 가입자 키와 OPc 는 코어의 `open5gs.env` 에 있는 비밀값이고, 랩 경로는 그 랩의 사실임. CU 와 DU 주소는 비워 두면 F1-C 연관에서 읽음 |
| 코어에 가입자 등록 | CU 에서 `testbed-core-apply` 한 번 | 코어 데이터베이스를 바꾸는 일이라 자동으로 하지 않음 |
| ZMQ 와 RF 배치 선택 | `./run.sh` 의 물음 또는 TUI 의 환경 선택 | 가상(ZMQ)인지 실장비인지는 사람이 아는 사실임 |

종전에 손으로 적어야 했던 것 중 지금은 도구가 채우는 것.

| 종전 손작업 | 지금 |
|---|---|
| `CU_PRIVATE_IP`, `DU_PRIVATE_IP` | 비워 두면 F1-C 연관(SCTP 38472)에서 읽음 |
| 컨트롤러 프로필의 `target_allowlist` | 같은 주소로 채움 |
| `blind-dos` 의 시계 증거 파일 | `ctl.sh setup` 이 이 호스트의 `chronyc tracking` 으로 만듦 |
| `CLOCK_EVIDENCE_SHA256`, `CLOCK_UNCERTAINTY_NS`, `LAB_INVENTORY_SHA256`, 피해와 공격 단말 지문 | 같은 단계가 계산해 넣음 |
| `tshark` 설치 | 필요 없음. 와이어 대조에만 쓰고 없으면 `미측정` 으로 적음 |

## 4. 순서

```
  [1] CU, DU 양쪽      <repo>/conf/testbed.conf 를 0600 으로 둠
  [2] CU               ctl.sh fix-ip 로 F1/E2 주소를 지금 사설 IP 로 맞춤 (DU 도 같이 맞춰짐)
  [3] CU               ./ctl.sh start      코어, RIC, ocu
  [4] CU               testbed-core-apply  가입자 등록 (코어가 떠 있어야 함)
  [5] DU               tools/testbed-render <repo>/conf/testbed.conf
  [6] DU               ./tools/ctl.sh setup all                      공격 모듈 7종의 단말 빌드
  [7] DU               ./tools/ctl.sh normal-ue build --profile <ID>  정상 단말 빌드 (별도 단계)
  [8] CU               portran-project: ./build.sh release 뒤 ./run.sh
  [9] DU               ./run.sh  (공격 재현)
```

[8] 의 묶음은 골든 AMI 에 없음(실측 2026-11-30: 새로 만든 CU 에 `portran-project` 폴더가
없었음). 배포 묶음을 `/home/ubuntu/portran-project/` 에 풀고 `./build.sh release` 를 돌리면
`out/bin` 에 여섯 파일이 놓임. `./run.sh` 는 다섯 단계를 물으며, 이 테스트베드에서 쓰는 답은
IPsec 미적용(2), F1 과 N2 인터페이스는 지금 맺어진 SCTP 연결에서 찾은 기본값, 대시보드 미전송,
보고 주기 100 ms, 계측기 줄 기록은 `input.jsonl` 임. 계측기를 앞에서 돌리므로 떼어 놓고 띄울 것.

[3] 은 `testbed-core-version` 이 겸함 - 그 도구가 컨테이너를 교체하면 코어 안의 mongo 가 비므로
[4] 를 자동으로 다시 돌림. 그래서 코어 판을 바꿀 때는 [3] 과 [4] 를 따로 하지 않아도 됨.

DU 에는 CU 로 가는 개인 키가 없음(실측 2026-11-30: `authorized_keys` 만 있고 DU 에서 CU 로
접속하면 거부됨). 그래서 [6], [7], [9] 는 CU 에 접속하지 않는 `--du-only` 로만 돈다.

`tshark` 는 더 필요하지 않음(2026-11-30 부터). 쏘는 데는 쓰이지 않고 와이어 대조에만 쓰므로,
없으면 모듈이 그 대조를 `미측정` 으로 적고 캡처만 봉인함. 종전에는 이 단계를 건너뛰면
`same-cell 자격 실행에는 tshark 명령이 필요합니다` 로 멈춤.
골든 AMI 에는 들어 있지 않음(실측 2026-11-29).

[6] 은 `setup all` 에 들어 있지 않음. 정상 단말은 패치 10개를 쌓은 별도 트리
(`/root/OAI-normal-ue-w38`)에서 돌고, 그중 `normal-ra-stagger-w38.patch` 가 단말마다
RA 시작을 1초씩 밀어 초반 컨텍스트 급증을 막음. 이 단계를 건너뛰면 doctor 가
`normal-ue: runner 또는 UE 바이너리가 없습니다` 로 멈춤(실측).

[2] 를 건너뛰면 `ocu` 가 `Failed to create F1-C SCTP server` 로 멈춤 - 골든 AMI 에 구워진
옛 사설 주소가 남아 있어 그 주소를 바인드할 수 없기 때문임(실측 2026-11-29).

## 5. 공유하지 않는 것

재현 도구는 CU 에 접속하지 않음(`--du-only`). 그래서 CU 의 SSH 키나 `known_hosts` 를
DU 에 두지 않음. 탐지 판정은 CU 에서 따로 돌고 있는 계측기와 탐지 엔진이 내고, DU 는
단말 쪽 증거만 모음. 모듈별로 F1 증거를 DU 에서 뜨거나(`CU_EVIDENCE=du-local`) 망 쪽
증거를 비워 둠(`CU_EVIDENCE=external`).

`l3-06` 은 `cu-remote` 에서 CU 에 ssh 로 들어가 계측기와 탐지기를 직접 띄우고 끝낼 때 다시 끔.
CU 에서 이미 솔루션이 돌고 있는 배치에서 그 모드로 돌리면 돌고 있는 것을 끄게 되므로,
DU 단독 모드에서는 `CU_EVIDENCE=external` 로 돌려 CU 에 접속하지 않음. 그래서 이 모듈도
CU 키를 요구하지 않음(2026-11-29 측정: 계측기와 탐지기 프로세스가 재시작 없이 유지됨).

## 6. 코어 판을 `v2.7.0` 으로 두는 까닭

`blind-dos` 의 등급은 피해 단말의 NG 컨텍스트가 실제로 해제되는지로 갈림. Open5GS 는
`v2.7.1` 부터 같은 신원의 재등록에서 옛 컨텍스트를 즉시 해제하지 않고 붙들어 두므로,
그 판에서는 그 등급이 서지 않음.

- `v2.7.0` 의 `src/amf/amf-sm.c` 는 `CM_CONNECTED` 인 단말의 재등록에서 옛 NG 컨텍스트를
  분리하고 `ngap_send_ran_ue_context_release_command(..., 0)` 를 지연 없이 보냄(이미지에서 확인).
- `v2.7.1` 이상에는 그 자리에 `HOLDING_NG_CONTEXT` 가 들어 있음. `v2.7.0` 에는 없음.
- `v2.6.x` 는 설정 스키마가 달라(`sbi: server: no_tls:`) 골든 AMI 의 `open5gs-5gc.yml` 과
  맞지 않음. 그 판으로 내리려면 코어 설정을 다시 써야 하고, 붙들기 여부는 `v2.7.0` 과
  같으므로(`v2.6.1` 과 `v2.6.6` 둘 다 `HOLDING_NG_CONTEXT` 0회) 얻는 것이 없음.
- `v2.6.0` 은 공개된 태그가 아님. 2.6 계열은 `v2.6.1`, `v2.6.2`, `v2.6.3`, `v2.6.4`,
  `v2.6.6` 뿐이라 그 값을 넣으면 체크아웃에서 실패함.
- 그래서 붙들기 전 판 중 가장 새 것이고 스키마가 같은 `v2.7.0` 을 씀.

### 판을 바꾸는 절차 (실측 2026-11-30, p1 CU c6i.2xlarge)

CU 에서 두 명령임.

```bash
cd /root/OCUDU/docker
sudo docker compose build --build-arg OPEN5GS_VERSION=v2.7.0 5gc
sudo docker compose up -d --force-recreate 5gc
```

빌드 4분 21초(앞선 시도로 기반 계층이 캐시된 상태. 캐시가 없으면 더 걸림).
올린 뒤 `docker exec open5gs_5gc cat /open5gsversion` 로 판을 확인할 것.

`--force-recreate` 가 가입자를 지움. mongo 가 볼륨이 아니라 컨테이너 안에 있어서
이미지에 들어 있던 1명만 남음(실측: 16명 -> 1명). 그래서 올린 뒤 CU 에서
`tools/testbed-core-apply` 를 돌려 다시 등록할 것 - 그 도구는 mongo 문서만 넣고
컨테이너를 재시작하지 않음(실측: 등록 전 1명 -> 등록 후 16명). 도구와 `conf/testbed.conf`,
`tools/testbed-render` 세 파일만 CU 로 옮기면 됨.

N2 연관은 저절로 다시 맺힘. CU 의 기지국이 재접속하므로 손댈 것이 없음(실측:
recreate 25초 뒤 38412 ESTAB).

되돌릴 때는 옛 이미지가 판 이름 태그로 남아 있으므로(`docker-5gc:v2.7.6`)
`sudo docker tag docker-5gc:v2.7.6 docker-5gc:latest` 뒤 같은 `up -d --force-recreate` 한 번임.
가입자 재등록도 다시 필요함.

바꾸고 나서 코어를 다시 빌드해야 함(`docker compose build`). 다른 모듈의 판정에도 영향이 있음 -
재등록에서 AMF 가 5G-GUTI 를 늘 새로 주지는 않으므로, 재등록 수를 GUTI 줄 수로 세는 모듈은
와이어의 등록 요청 수와 어긋날 수 있음(실측 2026-11-29: 와이어 10건, GUTI 9건).

## 7. standalone - 묶음 안에 있는 것과 호스트에 있는 것

규칙은 하나임. 모듈이 실행 시점에 저장소 밖에서 가져오는 것이 없어야 하고, 설정은 전부 저장소의
예시 파일이나 `<repo>/conf/testbed.conf` 에서 나와야 함.

여기서 standalone 은 "외부에서 받아 오는 것이 없다" 는 뜻이고 "CU 에 접속하지 않는다" 는 뜻이
아님. 두 가지를 갈라 적음 - 아래 7.1 이 망 접근, 7.2 가 CU 접속임.

### 7.1 실행 시점 망 접근

실측 2026-11-30, p1:

| 점검 | 명령 | 결과 |
|---|---|---|
| 실행 시점 망 접근 | `grep -rnE '\b(curl\|wget\|git clone\|git fetch)\b' reproducers/*/bin tools workloads/*/tools \| grep -v rss-bootstrap` | 0건 (같은 명령에서 `rss-bootstrap` 을 빼지 않으면 2건이므로 패턴은 동작함) |
| 활성 모듈 설정의 자리표 | `grep -rl '/path/to' reproducers/*/conf/*.conf` | 0건 |
| 테스트베드 설정의 자리표 | `grep -c 'replace-with-' <repo>/conf/testbed.conf` | 0건 |
| 모듈 설정이 가리키는 절대 경로의 뿌리 | 예시 파일 전수 | `/root` 91, `/tmp` 15, `/home` 6 |

망을 쓰는 자리는 한 곳뿐임. `rrc-signaling-storm` 의 `bin/rss-bootstrap` 이 OAI 트리가 **없을 때만**
clone 함(48행과 50행). p1 에는 트리가 있어 그 분기가 돌지 않음.

### 7.2 CU 접속 - 고를 수 있는 것이고 기본은 접속하지 않음

모듈 7개가 `cu-remote` 를 고르면 CU 에 SSH 로 들어감(`rrc-signaling-storm`, `downlink-imsi-extractor`,
`nas-counter-desynchronization`, `uplink-imsi-extractor`, `ue-capability-hijacking`,
`uplink-dos`, 그리고 `tools/p5-live-e2e`). CU 에서 하는 일은 넷뿐이고 CU 소프트웨어를 고치지 않음.

```
  코어 설정 해시 읽기      sha256sum <CORE_CONFIG_REMOTE>
  F1 캡처 띄우고 끄기      tcpdump -> <CU_LIVE_RUN_ROOT>/<실행 ID>.f1.pcap
  살아 있는지 확인         pgrep -x ocu, docker inspect <코어 컨테이너> 의 Health
  증거 읽어 오기           tail <CU_LOG> 의 증분, tshark 로 NAS 표 만들기
```

CU 에서 증거를 받을지는 모듈 설정의 `CU_EVIDENCE` 가 정함. 기본값은 CU 에 접속하지 않는 쪽임
(실측 2026-11-30 기준).

| 값 | 무엇을 하나 | 어느 모듈의 기본값인가 |
|---|---|---|
| `du-local` | F1-C 를 DU 에서 떠서 증거로 씀. DU 가 그 연관을 맺으므로 같은 패킷이 보임 | `ue-capability-hijacking`, `uplink-imsi-extractor` |
| `external` | CU 에서 이미 돌고 있는 계측기와 탐지 엔진이 판정을 냄. 러너는 단말 쪽만 측정 | `uplink-dos`, `downlink-imsi-extractor`, `nas-counter-desynchronization` |
| `cu-remote` | 러너가 CU 에 들어가 위 네 가지를 함 | 없음(사람이 골라야 함) |

`cu-remote` 를 고를 때만 아래 네 칸이 필요함. 다른 두 방식에서는 읽지 않으므로 비워 두어도 됨
(플러드 러너가 방식을 정하기 전에 `CU_HOST` 와 `ssh` 를 무조건 요구하던 것을 고쳤음).

| 칸 | 보기 값 | 비고 |
|---|---|---|
| `CU_HOST` | `ubuntu@172.31.5.10`, `ubuntu@CU_PUBLIC_IP` | 사설 주소와 공인 주소 두 가지 보기가 있음 |
| `SSH_KEY` | `/path/to/portran-key.pem` | 키 파일은 묶음에 들어 있지 않음. 호스트에 두고 경로만 적음 |
| `CU_LIVE_RUN_ROOT` | `/home/ubuntu/ran-reproducer-live` | CU 에 증거를 두는 자리 |
| `CORE_CONFIG_REMOTE` | `/root/OCUDU/docker/open5gs/open5gs-5gc.yml` | 해시만 읽음 |

`SSH_KEY` 의 보기 값이 모듈마다 세 가지로 갈려 있음(`/path/to/portran-key.pem`,
`/root/auth-timeout-secrets/portran-key.pem`, `/root/blind-dos-secrets-v2/p5-key.pem`).
한 키를 쓰는 배치에서는 세 자리를 같은 경로로 맞춰야 함.

예시 파일에 남아 있는 `/path/to` 두 칸은 `downlink-imsi.conf.example` 의 `SSH_KEY` 와 `KNOWN_HOSTS`
이고 `cu-remote` 모드에서만 읽음. DU 단독 모드는 그 둘을 읽지 않으므로 활성 설정에는 0건임(§5).

호스트에 미리 있어야 하는 것. 골든 AMI 가 담고 있고, 설정이 아니라 선행 조건임.

| 것 | 실측값 |
|---|---|
| 공격 단말 OAI 트리 | `/root/OAI-uplink-dos-w38` (`6d6782b484`). 트리 전체는 8개 |
| 정상 단말 OAI 트리 | `/root/OAI-normal-ue-w38` (`1c2f4d3`) |
| 기지국 | `/root/OCUDU` (`e0db566aac`) |
| tshark | 4.2.2. 없어도 됨 - 와이어 대조에만 쓰고, 없으면 그 대조를 `미측정` 으로 적음 |
| 코어 이미지 | `docker-5gc` (`v2.7.0`). 까닭은 §6 |

## 8. 자격 플러드가 쓰는 단말 설정

`uplink-credential-flood` 는 등록된 IMSI 에 틀린 키를 쓰는 설정을 씀
(`<repo>/.local/ue/wrong-key.conf`, 생성기가 만듦). 코어에 없는 IMSI(`invalid.conf`)가 아님.
그 파일에는 가입자 블록이 2개 들어 있고 공격 단말 2대가 각각 하나를 씀 — 탐지 갈래 ① 이
10초 창 안 실패 10건을 요구하는데 1대로는 10건의 폭이 10,119 ms 로 창을 넘었기 때문임(실측).

```
  코어에 없는 IMSI          등록된 IMSI + 틀린 키
  ──────────────────        ─────────────────────
  등록 요청                 등록 요청
  등록 거절 (원인 11)  <-+   인증 요청        (+7 ms)
    연결 3~5 ms          |   인증 거절        (+250~510 ms)
                         |     연결 약 250~510 ms
                         +-- 인증 없이 바로 끝나 한 연결에 등록 요청을 더 실을 수 없음
```

탐지는 한 연결에서 등록 요청 3건 이상을 본 단말을 찾으므로, 연결이 3~5 ms 만 사는 모양으로는
그 신호를 만들 수 없음(실측: 추가분이 와이어에 0건). 인증을 거치는 연결은 약 100배 길어
같은 SRB1 으로 등록 요청을 더 실을 수 있음.

모듈 설정의 그 칸은 `CREDENTIAL_FLOOD_UE_CFG` 임. `tools/ctl.sh` 의 설정 정규화가 이 칸을
`$ue_dir/wrong-key.conf` 로 맞추지만 그 블록은 일부 경로에서만 돌므로, 모듈 conf 의 값이
실제로 읽히는 자리임(실측 2026-11-29: 정규화가 돌지 않아 옛 값이 남아 공격이 인증 단계까지 가지 못했음).

