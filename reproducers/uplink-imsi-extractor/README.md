# 상향 식별자 불일치 후 SUCI 노출 (AN-02)

단말이 등록 요청에 실리는 `5G-TMSI` 를 망이 준 값과 다르게 바꿔 보냄. AMF 가 그
식별자로 단말을 찾지 못하면 SUCI 를 요구하고, 단말은 표준대로 보안 헤더 없는 평문
SUCI 를 실어 올림. 그 식별 절차가 창 안에 5건 모이면 탐지 룰이 섬.

가짜를 첫 등록에 실음. 망이 등록을 마치면 단말을 곧 해제하므로 재등록은 RRC_IDLE 에서
시작하고, 여러 단말이 한 셀에 붙는 배치의 임의 접속 관문은 첫 접속만 다루어 재등록에서는
임의 접속이 서지 않음(실측: 벌림 네 값에서 등록 요청 5건, 임의 접속 0건, 식별 요청 0건).
첫 등록은 이미 새 RRC 연결을 세우므로 그 경로를 지나감.

| 항목 | 값 |
|---|---|
| 룰 ID | `AN-02` |
| `reproducer.json` ID | `uplink-identifier-exposure` (`module`: `uplink-imsi-extractor`) |
| `tools/ctl.sh` ID / 별칭 | `uplink-identifier-exposure`, `uplink-imsi`, `an-02` |
| 재현 수준 | `protocol-result-emulation` (`active_mode=emulation`) |
| 단말 수 | 6대 (룰 문턱이 창 60초 안 식별 요청 5건이고, 한 대는 재전송으로 같은 연결을 두 번 세는 일이 있음) |
| 자격 범위 | `p5: pending`, `OTA: pending` |

## 흐름

```
  단말 6대                              AMF
    |-- 첫 등록 (가짜 5G-GUTI) -------->|   기억한 GUAMI + 바꾼 5G-TMSI
    |   (RRC 의 ng-5G-S-TMSI-Part1 도)   |   AMF 가 자기 지역에서 조회 실패
    |<-- IDENTITY REQUEST (SUCI) -------|   보안 헤더 없음
    |-- IDENTITY RESPONSE (SUCI) ------>|   보안 헤더 없음, SUCI 평문
    |<-- SECURITY MODE COMMAND ---------|
```

GUAMI 는 진짜여야 함. 바꾸면 AMF 가 다른 AMF 로 컨텍스트 이전을 먼저 시도해 지역 조회
실패에 닿지 않음. 그래서 망이 준 GUTI 하나를 파일에 기억해 그 GUAMI 를 씀
(`UPLINK_IMSI_GUTI_FILE`, 기본 `/var/lib/ran-reproducer/uplink-imsi/guti.bin`).

## 두 계층을 같이 바꿔야 하는 이유

AMF 는 식별자를 두 번 조회함. 앞쪽이 성공하면 이미 SUPI 를 가진 컨텍스트에 붙어 식별 절차를 돌리지 않음.

```
  RRCSetupRequest 의 ng-5G-S-TMSI-Part1 --> NGAP InitialUEMessage 의 5G-S-TMSI --> 먼저 조회
  REGISTRATION REQUEST 의 5G-GUTI                                               --> 그다음 조회
```

실측 2026-11-27: NAS 쪽만 바꾸고 RRC 쪽을 그대로 두었을 때 AMF 가 NGAP 의 5G-S-TMSI 로 단말을 찾아
식별 요청이 0건이었음. 그래서 패치는 두 자리에 같은 값을 쓰는 헬퍼 하나를 둠.

GUAMI(MCC, MNC, AMF Region/Set/Pointer)는 바꾸지 않음. 바꾸면 AMF 가 다른 AMF 로 컨텍스트 이전을
먼저 시도하는 분기로 가서 지역 조회 실패에 닿지 않음.

## 단말 5대가 필요한 이유

탐지 룰의 두 갈래는 OR 로 묶여 있고, 이 공격은 둘째 갈래만 쓸 수 있음.

| 갈래 | 조건 | 이 공격에서 |
|---|---|---|
| 1 | 아는 `5G-GUTI` 로 왔는데 식별 요청을 받음 | 성립 불가. 두 계층을 다 모르는 값으로 만들어야 식별 절차가 열리므로 아는 식별자가 아님 |
| 2 | 창 60초 안에 식별 요청이 5건 | 이 공격이 쓰는 갈래. 단말 5대가 필요함 |

경보 줄의 `known_w=0` 이 첫 갈래가 성립하지 않았다는 증거임.

## 재등록을 벌리는 이유

5대가 한꺼번에 재등록하면 RA 경합이 남. 실측 2026-11-27 에 한 대가 RNTI 를 얻지 못해 `RNTI 0x0000`
상태로 올릴 NAS 를 버렸고(`no SRB established`), 식별 요청이 4건이 되어 문턱 5건에 한 건 모자라
경보가 서지 않았음. 패치는 등록 요청을 만들 때마다 `OAI_UPLINK_ID_EXPOSURE_STAGGER_MS` 만큼 쉼.
정상 단말 6대가 같은 셀에 있는 배치에서는 1,500 ms 로도 한 대가 모자랐으므로(실측 2026-11-30:
재등록 4대, 식별 요청 4건) 기본값을 3,000 ms 로 둠. 그 값에서 재등록 5대, 식별 요청 5건,
노출 표지 10건이 나오고 경보가 `idreq_w=5 known_w=0 severity=medium` 으로 섬.
NAS 태스크가 한 스레드라(`nr-uesoftmodem.c` 의 `itti_create_task(TASK_NAS_NRUE)`) 요청이 그만큼씩 벌어짐.

## 단말 패치 두 장

| 파일 | 하는 일 |
|---|---|
| `patch/uplink-imsi-ue-w38.patch` | 재등록 요청에 영구 식별자를 싣고, 등록 요청마다 쉼을 둠 |
| `patch/uplink-imsi-ue-w38-sdap-guard.patch` | 재등록 때 단말이 스스로 끝나는 것을 막음 |
| `patch/uplink-imsi-ue-w38-forged-guti.patch` | 첫 등록에 가짜 5G-GUTI 를 싣고, 망이 준 GUTI 를 파일에 기억함 |

두 번째 패치는 공격과 무관하다. OAI 단말이 재등록에서 `ue_id` 를 바꾸는데, 첫 등록 때
만든 SDAP 엔티티는 옛 `ue_id` 로 등록돼 있어 새 `ue_id` 로는 찾을 수 없다. 그 조회가
두 곳에서 일어나고 둘 다 `DevAssert` 로 프로세스를 끝낸다.

```
재등록 뒤 PDU SESSION ESTABLISHMENT ACCEPT 처리
  [1] set_qfi                 nr_sdap_entity.c   QFI 를 세울 엔티티가 없음
  [2] start_sdap_tun_ue       nr_sdap.c:298      TUN 을 붙일 엔티티가 없음
```

[1] 만 막으면 바로 다음 줄의 TUN 준비가 [2] 로 끝난다(실측 2026-11-29). 그래서 관문을
두 곳에 둔다. 노출은 그보다 앞서 보낸 재등록 요청에 이미 담겨 있으므로 측정은 끝난
상태지만, 단말이 죽으면 이 모듈의 크래시 판정에 걸린다. 규격에 맞는 재등록만으로 닿는
OAI 단말의 결함이고 이 재현기가 드러낸 것이다.

## 실행 방법

`tools/ctl.sh`는 디렉터리명 `uplink-imsi-extractor`를 거부하므로 반드시 `an-02`, `uplink-imsi`, 또는 `uplink-identifier-exposure`를 사용한다.

```bash
./tools/ctl.sh setup an-02 --profile p5
./tools/ctl.sh build an-02 --profile p5
./tools/ctl.sh doctor an-02 --profile p5
./tools/ctl.sh run an-02 control an-02-ctrl-1 --profile p5
./tools/ctl.sh run an-02 emulation an-02-emu-1 --profile p5 --enable
./tools/ctl.sh campaign an-02 an-02-matched --profile p5 --enable
./tools/ctl.sh replay an-02-emu-1 --profile p5
./tools/ctl.sh report an-02-emu-1 --profile p5
./tools/ctl.sh verify an-02-emu-1 --profile p5
# 최종 평가 묶음에 포함됨. 7종을 한 번에: ./tools/ctl.sh same-cell campaign eval-live --profile p5 --sets 3 --enable
# 단독 실행. 정상 UE 수는 5로 고정됨
./tools/ctl.sh same-cell run an-02 --profile p5 --mode control --run-id an-02-sc-ctrl-1
./tools/ctl.sh same-cell run an-02 --profile p5 --mode emulation --run-id an-02-sc-emu-1 --enable
```

`control` 과 `emulation` 의 차이는 환경 변수 `OAI_UPLINK_ID_EXPOSURE` 하나임. 같은 바이너리로 같은
절차(첫 등록, SIGUSR1, 재등록)를 돌리고, control 에서는 재등록이 제 GUTI 로 가므로 식별 요청이 0건임.

## 판정

`analysis/verify_run.py` 가 단말 로그와 와이어를 따로 셈. 둘 다 `ue_count` 건을 보여야 성립으로 봄.

| 검사 | control | emulation |
|---|---|---|
| `identity_request_count` (단말 로그) | 0 | >= 5 |
| `wire_identity_request_count` (tshark) | 0 | >= 5 |
| `wire_identity_response_count` (tshark) | - | >= 5 |
| `reregistration_count` | 5 | 5 |
| 서비스 정상 (등록, PDU, ping) | 전부 참 | 참 여부만 기록 |

## 주장 경계

- RF overshadowing 과 MITM 중계는 재현하지 않음. 실제 공격자는 상향 무선 구간을 장악해 남의 단말이
  보내는 식별자를 바꾸지만, 여기서는 단말이 자기 등록 요청에 바뀐 식별자를 실어 그 결과를 만듦.
- 공격자가 IMSI 를 획득하는 것은 주장하지 않음. 획득 가능성은 SUCI 은닉 방식에 달려 있음.
- 이 테스트베드는 단말 설정에 `protection_scheme` 이 없어 기본값 0(null scheme)임. 그래서 SUCI 안의
  MSIN 이 가려지지 않음. Profile A 또는 B 를 쓰는 배치에서는 식별 절차가 열리는 것까지만 성립함.
  `run.json` 의 `suci_concealment_scheme` 에 그 사실을 적음.

## 참고

- 5G-Spector (NDSS 2024) 표 II 의 `Uplink IMSI Extractor`
- TS 24.501 §5.4.3.2 식별 절차 개시, 표 9.7.1 5GMM 메시지 종류
- TS 38.331 §5.3.3.3 `ng-5G-S-TMSI-Part1` 선택
