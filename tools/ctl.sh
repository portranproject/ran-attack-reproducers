#!/usr/bin/env bash
# 격리 테스트베드의 공격 재현 모듈을 한 곳에서 준비하고 실행한다.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# 우리가 만드는 것은 전부 저장소 아래 .local 에 둔다 - 단말 설정, OAI 작업 트리, 실행 산출물.
#   호스트마다 다른 입력만 단일 설정에서 받는다(기준 OAI 저장소, 기지국 소프트웨어, 코어 컨테이너).
#   하위 스크립트가 홀로 불려도 같은 자리를 쓰도록 내보낸다
TESTBED_LOCAL=${TESTBED_LOCAL:-$ROOT/.local}
export TESTBED_LOCAL
ATTACKS=(
  rrc-storm blind-dos uplink-dos uplink-credential-flood auth-timeout downlink-imsi ue-capability
  nas-counter-desynchronization authentication-sync-failure nas-counter-reset
  uplink-identifier-exposure short-connection-repeat rrc-reject-release-imprisonment tac-manipulation-return
)
REPROCTL="$ROOT/tools/reproctl.py"
NORMAL_UE="$ROOT/workloads/normal-ue/bin/normal-ue"
SAME_CELL="$ROOT/workloads/normal-ue/bin/same-cell-run"

# 공격 한 판의 시간 배치. 정상 단말이 먼저 붙어 안정된 상태를 만든 뒤 공격을 쏘고,
#	공격이 끝난 뒤에도 잠시 두어 그 단말들이 어떻게 됐는지 기록함. 그 뒤 등록 해제를
#	보내고 내려감(SIGINT -> trigger_deregistration). 두 값이 0 이면 정상 단말이 공격과
#	동시에 붙어, 붙는 순간의 혼잡과 공격의 영향이 한 창에 섞임
DEFAULT_NORMAL_PRE_HOLD_S=${DEFAULT_NORMAL_PRE_HOLD_S:-35}
DEFAULT_NORMAL_POST_HOLD_S=${DEFAULT_NORMAL_POST_HOLD_S:-10}

# UE 컨텍스트 고갈은 한 공격에서 두 등급을 낸다. 등급을 가르는 것은 셀이 동시에 들고 있는
#	컨텍스트 수이고, 탐지 쪽 문턱은 0.9 x 셀 한도(96)= 87 개임.
#
#	게이지를 올리는 것은 공격 단말 수가 아니라 RA 속도임. 한 프로세스의 단말들은 ZMQ RF 끝점
#	하나를 나눠 쓰므로 프로세스당 단말을 늘리면 단말당 속도가 떨어져 동시 컨텍스트가 줄어든다.
#	끝점 수는 (공격 프로세스 + 증인 단말) 이라 정상 단말을 5대로 두면 끝점이 12 에서 11 로
#	내려가고, 그 한 칸이 공격 쪽 RF 용량이 된다.
#
#	등급은 공격 쪽 단말 수로 가른다. 프로세스 수는 건드리지 않는다 - ZMQ 끝점 수가
#	프로세스 수로 정해지므로 프로세스를 줄이면 DU gNB 구성과 어긋나고, 프로세스당 단말 수는
#	끝점 수를 바꾸지 않기 때문임.
#
#	실측 2026-11-30 (게이지 봉우리. 탐지 쪽 문턱은 0.9 x 셀 한도 96 = 87):
#	  6 프로세스 x 1 단말 -> 54, 54        두 판 모두 medium
#	  6 프로세스 x 2 단말 -> 81, 94        바닥이 문턱을 밑돌아 등급이 판에 따라 남
#	  6 프로세스 x 3 단말 -> 아래 측정값
#	버린 길 셋: 정상 단말 수(5대와 6대)와 공격 단계 길이(30초와 90초)는 봉우리를 움직이지
#	못해 두 등급의 분포가 겹쳤고, 프로세스 4개는 끝점이 9 가 되어 공격 시도가 0 이 됐고,
#	프로세스 7개는 증인 단말을 공격과 같은 주기에 돌리는 모드를 요구해 판정의 뜻이 바뀜
UE_CONTEXT_ATTACK_UES_PER_PROCESS_MEDIUM=1
UE_CONTEXT_ATTACK_UES_PER_PROCESS_HIGH=3
#	두 등급 모두 정상 단말 3대임. 6대로는 이 호스트에서 증인 단말이 붙지 못함 - 실측
#	2026-12-01 c6i.2xlarge(8 vCPU): 정상 6대와 브로커와 기지국만으로 CPU 662%/800% 를 쓰고
#	증인이 5/6 만 붙었음. 공격 단말을 얹으면 medium 은 4/6, high 는 준비 시간 초과로 멈췄음
UE_CONTEXT_NORMAL_COUNT=3
#	봉우리는 공격 단말의 재시도
#	속도가 정하고 그 속도가 DU 의 CPU 에 묶여 있음(실측 2026-11-30 c6i.2xlarge:
#	정상 10대에서 부하 29, 봉우리 64 / 정상 6대에서 81~113). 늘리는 쪽은 반증됐으므로
#	줄이는 쪽을 씀
UE_CONTEXT_NORMAL_COUNT_HIGH=3
# 정각 회전 회피 대기. 기본은 끔 - 켜면 실행마다 최대 한 시간의 남은 시간만큼 멈추고,
#	그 대기는 회전 파일을 이어 읽지 못하는 검증기를 위한 우회임(이어 읽는 쪽은
#	verify_live_e2e.py 의 join_rotated_jsonl). 1 로 켜면 정각을 걸칠 실행을 다음 정각+10초로 미룸
SAME_CELL_HOUR_GUARD=${SAME_CELL_HOUR_GUARD:-0}
SAME_CELL_HOUR_GUARD_MARGIN_S=${SAME_CELL_HOUR_GUARD_MARGIN_S:-360}

fail() { echo "ctl.sh: $*" >&2; exit 2; }
require_qualified_checkout() { python3 "$REPROCTL" checkout >/dev/null; }

attack_id() {
  local value
  value=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  case $value in
    rrc-storm|rrc-signaling-storm|rrc-context-exhaustion|rrc|l3-01-v) echo rrc-storm ;;
    blind-dos|blind) echo blind-dos ;;
    uplink-dos|uplink) echo uplink-dos ;;
    uplink-credential-flood|credential-flood|uplink-l3-21) echo uplink-credential-flood ;;
    auth-timeout|authentication-timeout-exhaustion|auth|l3-01-o) echo auth-timeout ;;
    downlink-imsi|downlink-imsi-extractor|downlink-identifier-exposure|downlink) echo downlink-imsi ;;
    ue-capability|ue-capability-hijacking|capability) echo ue-capability ;;
    nas-counter-desynchronization|l3-06) echo nas-counter-desynchronization ;;
    ue-capability|l3-14|capability) echo ue-capability ;;
    downlink-imsi|l3-24) echo downlink-imsi ;;
    uplink-credential-flood|l3-21) echo uplink-credential-flood ;;
    blind-dos|l3-20) echo blind-dos ;;
    authentication-sync-failure|an-01) echo authentication-sync-failure ;;
    nas-counter-reset|an-06a) echo nas-counter-reset ;;
    uplink-identifier-exposure|uplink-imsi|an-02) echo uplink-identifier-exposure ;;
    short-connection-repeat|an-04) echo short-connection-repeat ;;
    rrc-reject-release-imprisonment|an-07) echo rrc-reject-release-imprisonment ;;
    tac-manipulation-return|an-08) echo tac-manipulation-return ;;
    *) return 1 ;;
  esac
}

attack_label() {
  case $1 in
    rrc-storm) echo "RRCSetupComplete 미전송형" ;;
    blind-dos) echo "현재 유효 5G-GUTI 재사용형 Blind DoS" ;;
    uplink-dos) echo "상향 DoS 프로토콜 영향 에뮬레이션" ;;
    uplink-credential-flood) echo "무효·위조 자격증명 플러드형 상향 DoS" ;;
    auth-timeout) echo "인증 응답 미전송형 연결 컨텍스트 고갈 (NAS 고갈)" ;;
    downlink-imsi) echo "하향 IMSI 추출 결과 에뮬레이션" ;;
    ue-capability) echo "보안 전 UE Capability Information 주입" ;;
    nas-counter-desynchronization) echo "NAS 카운터 비동기화 결과 에뮬레이션" ;;
    authentication-sync-failure) echo "인증 동기 실패" ;;
    nas-counter-reset) echo "NAS 카운터 reset 계열 재인증" ;;
    uplink-identifier-exposure) echo "상향 식별자 불일치 후 SUCI 노출" ;;
    short-connection-repeat) echo "짧은 RRC 연결 반복" ;;
    rrc-reject-release-imprisonment) echo "RRC 거절·해제 투옥 계열 미완료 반복" ;;
    tac-manipulation-return) echo "TAC 조작·가짜 기지국 복귀 신호" ;;
  esac
}

attack_kind() {
  case $1 in
    rrc-storm|blind-dos|auth-timeout) echo "프로토콜 재현" ;;
    uplink-dos|downlink-imsi|uplink-identifier-exposure) echo "프로토콜 결과 에뮬레이션" ;;
    uplink-credential-flood) echo "프로토콜 재현" ;;
    ue-capability) echo "프로토콜 관측 에뮬레이션" ;;
    nas-counter-desynchronization) echo "프로토콜 결과 에뮬레이션" ;;
    authentication-sync-failure|nas-counter-reset|short-connection-repeat|rrc-reject-release-imprisonment|tac-manipulation-return)
      echo "탐지 입력 에뮬레이션" ;;
  esac
}

module_dir() {
  case $1 in
    rrc-storm) echo "$ROOT/reproducers/rrc-signaling-storm" ;;
    blind-dos) echo "$ROOT/reproducers/blind-dos" ;;
    uplink-dos|uplink-credential-flood) echo "$ROOT/reproducers/uplink-dos" ;;
    auth-timeout) echo "$ROOT/reproducers/authentication-timeout-exhaustion" ;;
    downlink-imsi) echo "$ROOT/reproducers/downlink-imsi-extractor" ;;
    ue-capability) echo "$ROOT/reproducers/ue-capability-hijacking" ;;
    uplink-identifier-exposure) echo "$ROOT/reproducers/uplink-imsi-extractor" ;;
    nas-counter-desynchronization|authentication-sync-failure|nas-counter-reset|short-connection-repeat|rrc-reject-release-imprisonment|tac-manipulation-return)
      echo "$ROOT/reproducers/$1" ;;
  esac
}

is_common_signal() {
  case $1 in
    authentication-sync-failure|nas-counter-reset|short-connection-repeat|rrc-reject-release-imprisonment|tac-manipulation-return) return 0 ;;
    *) return 1 ;;
  esac
}

# DU 단독 모드. 1이면 CU 에 접속하는 단계를 전부 건너뛴다. 정상 UE 5대와 공격 UE 는
# DU 에서 그대로 돌고, CU 쪽 증거 수집과 판정만 빠진다. 공격이 실제로 나가는지는
# CU 에서 따로 돌고 있는 계측기와 탐지 엔진이 본다.
DU_ONLY=0

# reproctl_doctor: 환경 점검을 부른다. DU 단독 모드면 CU 점검을 건너뛰게 한다.
#   부작용: 없음. 실패하면 reproctl 의 종료 코드로 끝난다.
reproctl_doctor() {
  if (( DU_ONLY )); then
    python3 "$REPROCTL" doctor --profile "$1" --du-only
  else
    python3 "$REPROCTL" doctor --profile "$1"
  fi
}

load_profile_env() {
  local profile=$1 line output
  output=$(python3 "$REPROCTL" env --profile "$profile") || fail "profile을 불러오지 못했습니다: $profile"
  while IFS= read -r line; do export "$line"; done <<<"$output"
}

require_runnable_backend() {
  [[ ${RAN_REPRO_BACKEND:-} != ota ]] \
    || fail "OTA 실행 adapter는 아직 미구현입니다. PORTING-GUIDE.md의 OTA 포팅 절차를 먼저 완료해야 합니다"
}

# require_same_cell_dependencies [공격 ID]: same-cell 실행에 필요한 명령이 있는지 본다.
#	공격을 쏘는 데 필요한 것만 본다. tcpdump 는 이 호스트에서 캡처를 뜨는 모듈(du-local)에만
#	필요하고, tshark 는 보지 않는다 - 캡처를 읽어 표를 만드는 일은 쏘는 것과 별개이고,
#	없으면 모듈이 그 표를 미측정으로 적고 캡처만 봉인한다
require_same_cell_dependencies() {
  local attack=${1:-} conf
  command -v timeout >/dev/null || fail "same-cell 자격 실행에는 timeout 명령이 필요합니다"
  [[ -n $attack ]] || return 0
  conf=$(config_file "$attack" 2>/dev/null) || return 0
  [[ -f $conf ]] || return 0
  grep -qE '^CU_EVIDENCE=du-local' "$conf" || return 0
  command -v tcpdump >/dev/null \
    || fail "$attack 은 이 호스트에서 F1-C 를 뜨므로 tcpdump 명령이 필요합니다"
}

config_file() {
  local dir; dir=$(module_dir "$1")
  case $1 in
    rrc-storm) echo "${RSS_CONF:-$dir/conf/rss.conf}" ;;
    blind-dos) echo "${BLIND_CONF:-$dir/conf/blind.conf}" ;;
    uplink-dos|uplink-credential-flood) echo "${UPLINK_CONF:-$dir/conf/uplink.conf}" ;;
    auth-timeout) echo "${AUTH_STALL_CELL_CONF:-$dir/conf/auth-stall-cell.conf}" ;;
    downlink-imsi) echo "${DOWNLINK_IMSI_CONF:-$dir/conf/downlink-imsi.conf}" ;;
    uplink-identifier-exposure) echo "${UPLINK_IMSI_CONF:-$dir/conf/uplink-imsi.conf}" ;;
    ue-capability) echo "${UE_CAPABILITY_CONF:-$dir/conf/ue-capability.conf}" ;;
    nas-counter-desynchronization) echo "${NAS_DESYNC_CONF:-$dir/conf/nas-counter-desync.conf}" ;;
  esac
}

config_example() {
  local dir; dir=$(module_dir "$1")
  case $1 in
    rrc-storm) echo "$dir/conf/rss.conf.example" ;;
    blind-dos) echo "$dir/conf/p5-zmq.conf.example" ;;
    uplink-dos|uplink-credential-flood) echo "$dir/conf/uplink.conf.example" ;;
    auth-timeout) echo "$dir/conf/auth-stall-cell.conf.example" ;;
    downlink-imsi) echo "$dir/conf/p5-zmq.conf.example" ;;
    ue-capability) echo "$dir/conf/p5-zmq.conf.example" ;;
    uplink-identifier-exposure) echo "$dir/conf/p5-zmq.conf.example" ;;
    nas-counter-desynchronization) echo "$dir/conf/nas-counter-desync.conf.example" ;;
  esac
}

oai_tree() {
  case $1 in
    rrc-storm) echo "${RRC_OAI:-${OAI_BASE:-/root/OAI}}" ;;
    blind-dos) echo "${BLIND_OAI:-$TESTBED_LOCAL/oai/blind-dos}" ;;
    uplink-dos|uplink-credential-flood) echo "${UPLINK_OAI:-$TESTBED_LOCAL/oai/uplink-dos}" ;;
    auth-timeout) echo "${AUTH_TIMEOUT_OAI:-$TESTBED_LOCAL/oai/auth-timeout}" ;;
    downlink-imsi) echo "${DOWNLINK_IMSI_OAI:-$TESTBED_LOCAL/oai/downlink-imsi}" ;;
    uplink-identifier-exposure) echo "${UPLINK_IMSI_OAI:-$TESTBED_LOCAL/oai/uplink-imsi}" ;;
    ue-capability) echo "${UE_CAPABILITY_OAI:-$TESTBED_LOCAL/oai/ue-capability}" ;;
    nas-counter-desynchronization) echo "${NAS_DESYNC_OAI:-$TESTBED_LOCAL/oai/nas-desync}" ;;
  esac
}

oai_commit() {
  case $1 in
    rrc-storm) echo 1c2f4d3c2e68181cdef9f426d161163147ad4b77 ;;
    *) echo 6d6782b48484efd935c14e834832032743f9b138 ;;
  esac
}

materialize_local_oai_commit() (
  set -euo pipefail
  local base=$1 target=$2
  local parent=1c2f4d3c2e68181cdef9f426d161163147ad4b77
  local expected=6d6782b48484efd935c14e834832032743f9b138
  local patch=$ROOT/reproducers/rrc-signaling-storm/patch/oai-pucch-null-fix.patch
  local temp work actual
  [[ $target == "$expected" ]] || return 1
  [[ -f $patch && ! -L $patch ]] || fail "로컬 OAI 기준 패치가 없습니다: $patch"
  git -C "$base" cat-file -e "$parent^{commit}" 2>/dev/null \
    || git -C "$base" fetch origin "$parent"
  temp=$(mktemp -d)
  work=$temp/work
  cleanup() {
    git -C "$base" worktree remove --force "$work" >/dev/null 2>&1 || true
    rm -rf -- "$temp"
  }
  trap cleanup EXIT
  git -C "$base" worktree add --detach "$work" "$parent" >/dev/null
  git mailinfo "$temp/message" "$temp/mailpatch" <"$patch" >/dev/null
  sed -i '1i fix (mac): skip PUCCH mux when HARQ uses common resource\n' "$temp/message"
  git -C "$work" apply "$temp/mailpatch"
  git -C "$work" add openair2/LAYER2/NR_MAC_UE/nr_ue_scheduler.c
  GIT_AUTHOR_NAME='Guido Casati' \
  GIT_AUTHOR_EMAIL='guido.casati@openairinterface.org' \
  GIT_AUTHOR_DATE='2026-09-02T15:59:31+02:00' \
  GIT_COMMITTER_NAME='Codex' \
  GIT_COMMITTER_EMAIL='codex@local.invalid' \
  GIT_COMMITTER_DATE='2026-10-20T14:49:24+00:00' \
    git -C "$work" commit -q -F "$temp/message"
  actual=$(git -C "$work" rev-parse HEAD)
  [[ $actual == "$expected" ]] \
    || fail "로컬 OAI 기준 커밋 재생성 해시가 다릅니다: $actual"
)

built_marker() {
  case $1 in
    rrc-storm) echo target_occupancy ;;
    blind-dos) echo target_5g_s_tmsi ;;
    uplink-dos) echo 'UPLINK_DOS_EMULATION event=service_request_mac_corrupted' ;;
    uplink-credential-flood) echo 'UPLINK_DOS_DETECTION event=registration_failure' ;;
    auth-timeout) echo 'AUTH_TIMEOUT_EXHAUSTION event=authentication_request_withheld' ;;
    downlink-imsi) echo 'DOWNLINK_IMSI_EXTRACTOR event=%s' ;;
    ue-capability) echo 'UE_CAPABILITY_INJECTION event=%s' ;;
    uplink-identifier-exposure) echo OAI_UPLINK_ID_EXPOSURE_STAGGER_MS ;;
    nas-counter-desynchronization) echo 'NAS_COUNTER_DESYNC event=unsolicited_security_mode_reject' ;;
  esac
}

built_gate_marker() {
  case $1 in
    rrc-storm) echo RSS_BROKER_CONTROL_FILE ;;
    auth-timeout|uplink-identifier-exposure) echo OAI_AUTH_TIMEOUT_GATE_FILE ;;
    blind-dos|uplink-dos|uplink-credential-flood|downlink-imsi|ue-capability|nas-counter-desynchronization)
      echo OAI_SAME_CELL_GATE_FILE ;;
  esac
}

ue_binary() { echo "$(oai_tree "$1")/cmake_targets/ran_build/build/nr-uesoftmodem"; }

is_built() {
  local binary marker gate_marker
  if is_common_signal "$1"; then
    [[ -f $REPROCTL && ! -L $REPROCTL && -f $ROOT/tools/generate_rule_signal.py ]]
    return
  fi
  binary=$(ue_binary "$1")
  marker=$(built_marker "$1")
  gate_marker=$(built_gate_marker "$1")
  [[ -x $binary ]] && grep -Faq "$marker" "$binary" && grep -Faq "$gate_marker" "$binary"
}

# ue_slice: 이 공격이 쓰는 단말 묶음 파일 이름. tools/testbed-render 가 만드는 것들이다.
#   공격은 한 번에 하나만 돌므로 공격 범위 가입자를 역할끼리 다시 쓴다
# f1c_endpoints: 지금 맺어진 F1-C 연관에서 "CU주소 DU주소" 한 줄을 냄
#	이유: 테스트베드 설정이 주소를 비워 두어도 모듈 설정과 컨트롤러 프로필을 채울 수 있음.
#	DU 는 F1 을 맺어야 돌므로 이 호스트에서 그 연관을 보면 두 주소를 다 앎
#	못 찾으면 빈 줄. F1AP 의 SCTP 포트는 38472 (3GPP TS 38.472 §5)
f1c_endpoints() {
  ss -an --sctp 2>/dev/null | awk '
    $1 == "ESTAB" {
      for (i = 2; i <= NF; i++) {
        if ($i ~ /:38472$/) { peer = $i }
        else if ($i ~ /:[0-9]+$/) { local = $i }
      }
      if (peer != "" && local != "") {
        sub(/:[0-9]+$/, "", peer); sub(/:[0-9]+$/, "", local); sub(/%.*/, "", local)
        print peer, local; exit
      }
    }'
}

ue_slice() {
  case $1 in
    rrc-storm|uplink-dos|downlink-imsi|ue-capability|nas-counter-desynchronization) echo single.conf ;;
    uplink-credential-flood) echo single.conf ;;
    uplink-identifier-exposure) echo attack-10.conf ;;
    auth-timeout) echo attack-process-list.txt ;;
    blind-dos) echo blind-victim.conf ;;
  esac
}

# fill_lab_evidence <설정 파일> <단말 설정 폴더>: blind-dos 가 요구하는 랩 증거 칸을 채운다.
#	이유: 종전에는 사람이 시계 증거 파일을 만들고 해시 넷을 손으로 적어야 했고, 그것이 남은
#	유일한 손작업이었음. 값은 전부 이 호스트에서 읽을 수 있는 것이므로 도구가 채운다.
#	시계 증거는 이 호스트의 chronyc tracking 을 그대로 담음 - DU 에서 캡처를 뜨고 그 캡처의
#	시각으로만 판정하므로 한 호스트의 시계가 판정의 전제임. 불확실도는 루트 분산에 루트
#	지연의 절반을 더한 값임(NTP 의 최대 오차 셈법)
fill_lab_evidence() {
  local target=$1 ue_dir=$2 evidence=${TESTBED_CLOCK_EVIDENCE:-$TESTBED_LOCAL/clock-evidence.txt}
  local uncertainty victim attacker inventory
  grep -q '^CLOCK_EVIDENCE_SHA256=' "$target" || return 0
  if [[ ! -f $evidence || -L $evidence ]]; then
    command -v chronyc >/dev/null || { echo "  chronyc 가 없어 시계 증거를 만들지 못했습니다"; return 0; }
    install -d -m 700 "$(dirname "$evidence")"
    { printf '=== %s %s\n' "$(hostname)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; chronyc tracking; } \
      >"$evidence.tmp" || { echo "  chronyc tracking 실패"; return 0; }
    install -m 600 "$evidence.tmp" "$evidence" && unlink "$evidence.tmp"
    echo "  시계 증거 생성: $evidence"
  fi
  uncertainty=$(awk '/Root dispersion/ {d=$4} /Root delay/ {y=$4} END {printf "%d", (d + y / 2) * 1000000000}' \
    "$evidence")
  [[ $uncertainty =~ ^[0-9]+$ && $uncertainty -gt 0 ]] || uncertainty=1000000
  # 아래 세 줄은 파일이 없으면 빈 값으로 두고 넘어간다. pipefail 이 sha256sum 의 실패를
  #	파이프라인 결과로 올리므로 || true 가 없으면 errexit 가 여기서 멈춘다
  inventory=$(sha256sum "$ue_dir/core-subscribers.csv" 2>/dev/null | awk '{print $1}') || true
  victim=$(sha256sum "$ue_dir/blind-victim.conf" 2>/dev/null | awk '{print $1}') || true
  attacker=$(sha256sum "$ue_dir/blind-attacker.conf" 2>/dev/null | awk '{print $1}') || true
  sed -i -e "s#^CLOCK_EVIDENCE_SHA256=.*#CLOCK_EVIDENCE_SHA256=$(sha256sum "$evidence" | awk '{print $1}')#" \
    -e "s#^CLOCK_UNCERTAINTY_NS=.*#CLOCK_UNCERTAINTY_NS=$uncertainty#" "$target"
  [[ -z $inventory ]] || sed -i -e "s#^LAB_INVENTORY_SHA256=.*#LAB_INVENTORY_SHA256=$inventory#" "$target"
  [[ -z $victim ]] || sed -i -e "s#^VICTIM_PROFILE_FINGERPRINT=.*#VICTIM_PROFILE_FINGERPRINT=$victim#" "$target"
  [[ -z $attacker ]] || sed -i \
    -e "s#^ATTACKER_PROFILE_FINGERPRINT=.*#ATTACKER_PROFILE_FINGERPRINT=$attacker#" "$target"
  echo "  랩 증거 채움: 시계 불확실도 ${uncertainty} ns"
}

# apply_testbed_values: 생성한 모듈 설정에 이 테스트베드의 값을 넣는다.
#   이유: 예제는 한 테스트베드(p5)의 주소와 가입자 경로가 박힌 상태로 저장돼 있어서,
#   다른 호스트에서는 그대로 쓰면 F1 이 엉뚱한 주소로 가고 가입자 파일을 못 찾는다.
#   단일 설정(TESTBED_CONF)이 없으면 아무것도 바꾸지 않고 그 사실을 알린다.
#   부작용: target 파일을 제자리에서 고침. 치환 수를 세어 0 이면 알린다.
apply_testbed_values() {
  local attack=$1 target=$2 conf=${TESTBED_CONF:-$ROOT/conf/testbed.conf}
  local cu du ue_dir gnb_dir slice changed=0 tree run_root build_dir
  if [[ ! -f $conf || -L $conf ]]; then
    echo "  단일 설정이 없어 값을 넣지 않았습니다: $conf (conf/testbed.conf.example 참고)"
    return
  fi
  cu=$(sed -n 's/^CU_PRIVATE_IP=//p' "$conf" | tail -1)
  du=$(sed -n 's/^DU_PRIVATE_IP=//p' "$conf" | tail -1)
  # 설정이 주소를 비워 두면 지금 맺어진 F1-C 연관에서 읽음. DU 는 CU 와 F1 을 맺지 않으면
  #	돌지 않으므로 그 연관이 두 주소를 다 말해 줌 - 사람이 CU 주소를 적을 일이 없음
  if [[ -z $cu || -z $du || $cu == replace-with-* ]]; then
    # 연관이 없으면 f1c_endpoints 가 빈 줄을 내고 read 가 실패하므로 그 실패를 받아 넘김.
    #	받지 않으면 set -e 가 아무 말 없이 멈춤
    read -r cu du < <(f1c_endpoints) || true
    [[ -n $cu && -n $du ]] \
      || echo "  F1-C 연관이 없어 주소를 읽지 못했습니다. CU 를 먼저 띄우거나 설정에 적으십시오"
  fi
  ue_dir=$(sed -n 's/^UE_CONF_DIR=//p' "$conf" | tail -1)
  gnb_dir=$(sed -n 's/^OCUDU_CONFIG_DIR=//p' "$conf" | tail -1)
  ue_dir=${ue_dir:-$TESTBED_LOCAL/ue}
  gnb_dir=${gnb_dir:-$TESTBED_LOCAL/gnb}
  if [[ -n $cu && -n $du && $cu != replace-with-* ]]; then
    sed -i -e "s/__CU_PRIVATE_IP__/$cu/g" -e "s/__DU_PRIVATE_IP__/$du/g" \
      -e "s/172\.31\.[0-9]\+\.10/$cu/g" -e "s/172\.31\.[0-9]\+\.11/$du/g" "$target"
    changed=1
  fi
  # 모듈이 쓰는 OAI 트리와 실행 산출물 자리. 트리 이름은 oai_tree 가 정하므로 여기에 적지 않음
  tree=$(oai_tree "$attack")
  run_root=$TESTBED_LOCAL/run/$attack
  build_dir=$(sed -n 's/^OCUDU_BUILD_DIR=\(.*\)$/\1/p' "$conf" | tail -1)
  sed -i \
    -e "s#^OAI=.*#OAI=$tree#" \
    -e "s#^OAI_BIN=.*#OAI_BIN=$tree/cmake_targets/ran_build/build/nr-uesoftmodem#" \
    -e "s#^OAI_BLIND_BIN=.*#OAI_BLIND_BIN=$tree/cmake_targets/ran_build/build/nr-uesoftmodem#" \
    -e "s#^UECAP=.*#UECAP=$tree/targets/PROJECTS/GENERIC-NR-5GC/CONF/uecap_ports1.xml#" \
    -e "s#^BLIND_REPRO_ROOT=.*#BLIND_REPRO_ROOT=$ROOT/reproducers/blind-dos#" \
    -e "s#^\(AUTH_STALL_CELL_RUN_ROOT\|BLIND_RUN_ROOT\|UPLINK_RUN_ROOT\|LOGDIR\)=.*#\1=$run_root#" \
    -e "s#^\(NAS_DESYNC_RUN_ROOT\|UPLINK_CREDENTIAL_FLOOD_RUN_ROOT\)=.*#\1=$run_root#" \
    -e "s#^\(NAS_DESYNC_RAW_ROOT\|UPLINK_CREDENTIAL_FLOOD_RAW_ROOT\)=.*#\1=$run_root-raw#" \
    "$target"
  changed=1
  # 기지국 바이너리는 저장소 밖 호스트 입력임. 단일 설정이 그 폴더를 말해 줌
  if [[ -n $build_dir ]]; then
    sed -i -e "s#^DU_BIN=.*#DU_BIN=$build_dir/apps/du/odu#" \
      -e "s#^P5_DU_BIN=.*#P5_DU_BIN=$build_dir/apps/du/odu#" "$target"
  fi
  slice=$(ue_slice "$attack")
  if [[ -n $slice ]]; then
    sed -i -e "s#^UE_CFG=.*#UE_CFG=$ue_dir/$slice#" \
      -e "s#^CREDENTIAL_FLOOD_UE_CFG=.*#CREDENTIAL_FLOOD_UE_CFG=$ue_dir/wrong-key.conf#" \
      -e "s#^VICTIM_UE_CFG=.*#VICTIM_UE_CFG=$ue_dir/blind-victim.conf#" \
      -e "s#^ATTACKER_UE_CFG=.*#ATTACKER_UE_CFG=$ue_dir/blind-attacker.conf#" \
      -e "s#^WITNESS_UE_CFG=.*#WITNESS_UE_CFG=$ue_dir/attack-10.conf#" \
      -e "s#^ATTACKER_CONFIGS_FILE=.*#ATTACKER_CONFIGS_FILE=$ue_dir/attack-process-list.txt#" \
      -e "s#^BROKER_SCRIPT=.*#BROKER_SCRIPT=$ROOT/workloads/normal-ue/tools/same_cell_broker.py#" \
      -e "s#^DU_CONFIG=.*#DU_CONFIG=$gnb_dir/du-broker-default.yaml#" \
      -e "s#^P5_DU_CFG=.*#P5_DU_CFG=$gnb_dir/du-2cell-zmq.yaml#" "$target"
    changed=1
  fi
  fill_lab_evidence "$target" "$ue_dir"
  (( changed )) || echo "  이 테스트베드 값으로 바꿀 항목이 없었습니다: $target"
}

prepare_config() {
  local attack=$1 target source
  target=$(config_file "$attack")
  source=$(config_example "$attack")
  [[ ! -L $target ]] || fail "설정 파일이 심볼릭 링크입니다: $target"
  if [[ -f $target ]]; then
    # 사람이 고친 값(가입자 키, 해시, 대수)은 그대로 두고 경로 칸만 다시 적는다.
    #	이유: 다른 호스트나 지난 판에서 만든 설정이 그 호스트의 경로를 들고 있으면
    #	같은 셀 실행이 "endpoint 준비 전에 종료" 로 죽음. 그 경로는 전부 이 저장소에서 나옴
    echo "설정 유지(경로 칸은 다시 적음): $target"
    apply_testbed_values "$attack" "$target"
    return
  fi
  [[ -f $source && ! -L $source ]] || fail "설정 예제가 없습니다: $source"
  install -m 600 "$source" "$target"
  apply_testbed_values "$attack" "$target"
  echo "설정 생성: $target"
  echo "  랩 경로·가입자·키·해시 값을 실행 전에 검토해야 합니다."
}

ensure_worktree() {
  local attack=$1 target base commit head
  target=$(oai_tree "$attack")
  base=${OAI_BASE:-/root/OAI}
  commit=$(oai_commit "$attack")
  [[ -n $target && $target != / ]] || fail "안전하지 않은 OAI 경로입니다: $target"
  if git -C "$target" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    head=$(git -C "$target" rev-parse HEAD)
    [[ $head == "$commit" ]] || fail "$target HEAD가 기준 커밋과 다릅니다: $head"
    return
  fi
  git -C "$base" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || fail "기준 OAI 저장소가 없습니다: $base (OAI_BASE로 지정 가능)"
  if ! git -C "$base" cat-file -e "$commit^{commit}" 2>/dev/null; then
    if [[ $commit == 6d6782b48484efd935c14e834832032743f9b138 ]]; then
      echo "저장소 패치에서 OAI 안정화 기준 커밋 재생성 중: $commit"
      materialize_local_oai_commit "$base" "$commit" \
        || fail "로컬 OAI 기준 커밋을 재생성하지 못했습니다: $commit"
    else
      echo "OAI 기준 커밋 가져오는 중: $commit"
      git -C "$base" fetch origin "$commit" \
        || fail "기준 커밋을 가져오지 못했습니다: $commit"
    fi
  fi
  mkdir -p "$(dirname "$target")"
  git -C "$base" worktree add --detach "$target" "$commit"
}

build_one() {
  local attack=$1 dir tree
  dir=$(module_dir "$attack")
  if is_common_signal "$attack"; then
    python3 "$REPROCTL" validate >/dev/null
    echo "도구 준비됨: $(attack_label "$attack") (OAI 빌드 없음)"
    return
  fi
  tree=$(oai_tree "$attack")
  if is_built "$attack"; then
    echo "빌드 준비됨: $(attack_label "$attack")"
    return
  fi
  echo "빌드 시작: $(attack_label "$attack")"
  if [[ $attack == rrc-storm ]]; then
    RSS_CONF=/dev/null OAI="$tree" "$dir/bin/rss-bootstrap"
    RSS_CONF=/dev/null OAI="$tree" "$dir/bin/rss-build"
  else
    ensure_worktree "$attack"
    case $attack in
      blind-dos) BLIND_CONF=/dev/null OAI="$tree" "$dir/bin/blind-build" ;;
      uplink-dos|uplink-credential-flood) OAI="$tree" "$dir/bin/uplink-build" ;;
      auth-timeout) OAI="$tree" "$dir/bin/auth-timeout-build" ;;
      downlink-imsi) OAI="$tree" "$dir/bin/downlink-imsi-build" ;;
      ue-capability) OAI="$tree" "$dir/bin/ue-capability-build" ;;
      uplink-identifier-exposure) OAI="$tree" "$dir/bin/uplink-imsi-build" ;;
      nas-counter-desynchronization) OAI="$tree" "$dir/bin/nas-counter-desync-build" ;;
    esac
  fi
  is_built "$attack" || fail "빌드 산출물에서 모듈 마커를 확인하지 못했습니다"
}

setup_one() {
  if is_common_signal "$1"; then build_one "$1"; return; fi
  prepare_config "$1"
  build_one "$1"
}

doctor_one() {
  local attack=$1 config failed=0
  if is_common_signal "$attack"; then
    echo "[$attack] $(attack_label "$attack")"
    if is_built "$attack"; then echo "  OK 공통 탐지 입력 runner"; else echo "  필요 도구: $REPROCTL"; failed=1; fi
    return "$failed"
  fi
  config=$(config_file "$attack")
  echo "[$attack] $(attack_label "$attack")"
  if [[ -f $config && ! -L $config ]]; then
    echo "  OK 설정: $config (랩 값 검토는 별도)"
  else
    echo "  필요 설정: $config"
    failed=1
  fi
  if is_built "$attack"; then
    echo "  OK 빌드: $(ue_binary "$attack")"
  else
    echo "  필요 빌드: $(ue_binary "$attack")"
    failed=1
  fi
  return "$failed"
}

config_env() {
  case $1 in
    rrc-storm) echo RSS_CONF ;;
    blind-dos) echo BLIND_CONF ;;
    uplink-dos|uplink-credential-flood) echo UPLINK_CONF ;;
    auth-timeout) echo AUTH_STALL_CELL_CONF ;;
    downlink-imsi) echo DOWNLINK_IMSI_CONF ;;
    uplink-identifier-exposure) echo UPLINK_IMSI_CONF ;;
    ue-capability) echo UE_CAPABILITY_CONF ;;
    nas-counter-desynchronization) echo NAS_DESYNC_CONF ;;
  esac
}

# DU 에서 증거를 뜰 수 있는 모듈. F1-C 는 DU 와 CU 사이의 와이어이고 DU 가 그 SCTP 연관을
# 자기 주소에 바인딩하므로 F1 만 보는 모듈은 CU 에 붙지 않아도 같은 패킷을 뜰 수 있음.
# NGAP 이나 코어 로그가 필요한 모듈은 그 와이어가 DU 에 없으므로 넣지 말 것
# 탐지 판정을 CU 의 계측기와 탐지 엔진에 맡기는 모듈. 보는 와이어가 DU 에 없어서 DU 에서 뜰 수 없음.
# 이 저장소는 단말이 한 일과 서비스 영향, 프로세스 생존만 측정하고 판정문에 그 사실을 적음
external_detection_module() {
  case $1 in
    # nas-counter-desynchronization 은 cu-remote 에서 CU 의 계측기와 탐지기를 자기가 띄우고 끈다.
    # DU 단독 모드에서는 CU 에서 이미 돌고 있는 것이 판정을 내므로 external 로 돌린다
    downlink-imsi|uplink-credential-flood|blind-dos|nas-counter-desynchronization) echo yes ;;
    *) echo no ;;
  esac
}

f1_only_module() {
  case $1 in
    ue-capability|uplink-identifier-exposure) echo yes ;;
    *) echo no ;;
  esac
}

run_binary() {
  local dir; dir=$(module_dir "$1")
  case $1 in
    rrc-storm) echo "$dir/bin/rss-run" ;;
    blind-dos) echo "$dir/bin/blind-run" ;;
    uplink-dos) echo "$dir/bin/uplink-run" ;;
    uplink-credential-flood) echo "$dir/bin/uplink-credential-flood-run" ;;
    auth-timeout) echo "$dir/bin/auth-stall-cell-run" ;;
    downlink-imsi) echo "$dir/bin/downlink-imsi-run" ;;
    uplink-identifier-exposure) echo "$dir/bin/uplink-imsi-run" ;;
    ue-capability) echo "$dir/bin/ue-capability-run" ;;
    nas-counter-desynchronization) echo "$dir/bin/nas-counter-desync-run" ;;
  esac
}

campaign_binary() {
  local dir; dir=$(module_dir "$1")
  case $1 in
    blind-dos) echo "$dir/bin/blind-campaign" ;;
    uplink-dos) echo "$dir/bin/uplink-campaign" ;;
    uplink-credential-flood) echo "$dir/bin/uplink-credential-flood-campaign" ;;
    downlink-imsi) echo "$dir/bin/downlink-imsi-campaign" ;;
    uplink-identifier-exposure) echo "$dir/bin/uplink-imsi-campaign" ;;
    ue-capability) echo "$dir/bin/ue-capability-campaign" ;;
    nas-counter-desynchronization) echo "$dir/bin/nas-counter-desync-campaign" ;;
    *) return 1 ;;
  esac
}

active_mode() {
  case $1 in
    rrc-storm|blind-dos|auth-timeout) echo attack ;;
    uplink-credential-flood) echo attack ;;
    uplink-dos|downlink-imsi|ue-capability|uplink-identifier-exposure) echo emulation ;;
    nas-counter-desynchronization|authentication-sync-failure|nas-counter-reset|short-connection-repeat|rrc-reject-release-imprisonment|tac-manipulation-return) echo emulation ;;
  esac
}

valid_run_id() {
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$ ]]
}

print_command() {
  printf '실행 예정:'
  printf ' %q' "$@"
  printf '\n'
}

# 탐지 엔진 입력 기록이 매시 정각에 회전하면 정각을 걸친 실행은 러너 검증에서 실패한다.
# 남은 시간이 예상 실행 시간(전 유지+후 유지+여유) 이하면 다음 정각+10초까지 기다린다.
hour_guard_wait() {
  local expected=$1 now remaining target
  (( SAME_CELL_HOUR_GUARD )) || return 0
  now=$(date +%s)
  remaining=$(( 3600 - now % 3600 ))
  (( remaining <= expected )) || return 0
  target=$(( now + remaining + 10 ))
  HOUR_GUARD_WAIT_STARTED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  HOUR_GUARD_WAIT_S=$(( target - now ))
  export HOUR_GUARD_WAIT_STARTED_AT HOUR_GUARD_WAIT_S
  echo "same-cell: 정각 회전 회피 대기 시작 (남은 ${remaining}초 <= 예상 ${expected}초, ${HOUR_GUARD_WAIT_S}초) ${HOUR_GUARD_WAIT_STARTED_AT}" >&2
  sleep "$HOUR_GUARD_WAIT_S"
  HOUR_GUARD_WAIT_ENDED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  export HOUR_GUARD_WAIT_ENDED_AT
  echo "same-cell: 정각 회전 회피 대기 끝 ${HOUR_GUARD_WAIT_ENDED_AT}" >&2
}

run_one() {
  local attack=$1 mode=$2 run_id=$3 enabled=$4 dry_run=$5 profile=${6:-p5}
  local expected config env_name runner enable_value
  local -a command
  expected=$(active_mode "$attack")
  [[ $mode == control || $mode == "$expected" ]] \
    || fail "$attack 모드는 control 또는 $expected 이어야 합니다"
  valid_run_id "$run_id" || fail "RUN_ID는 영문·숫자로 시작하고 ._-만 사용해야 합니다"
  if [[ $attack == rrc-storm && ${run_id:1:1} == O ]]; then
    fail "RRC RUN_ID의 두 번째 문자는 O일 수 없습니다(OAI 파서 제한)"
  fi
  if [[ $mode == control ]]; then
    [[ $enabled == 0 ]] || fail "control에는 --enable을 붙이지 않습니다"
    enable_value=0
  else
    [[ $enabled == 1 ]] || fail "$mode 실행에는 명시적 --enable이 필요합니다"
    enable_value=1
  fi
  if is_common_signal "$attack"; then
    command=(python3 "$REPROCTL" signal-run "$attack" "$mode" "$run_id" --profile "$profile")
    [[ $enabled == 1 ]] && command+=(--enable)
    if [[ $dry_run == 1 ]]; then print_command "${command[@]}"; return; fi
    exec "${command[@]}"
  fi
  config=$(config_file "$attack")
  env_name=$(config_env "$attack")
  runner=$(run_binary "$attack")
  if [[ $attack == rrc-storm ]]; then
    command=(env "$env_name=$config" "$runner" -n "$run_id" -e "$enable_value")
  else
    command=(env "$env_name=$config" "$runner" "$mode" -n "$run_id" -e "$enable_value")
  fi
  if [[ $dry_run == 1 ]]; then print_command "${command[@]}"; return; fi
  [[ -f $config && ! -L $config ]] || fail "설정이 없습니다. 먼저 실행: ./tools/ctl.sh setup $attack"
  [[ -x $runner ]] || fail "runner가 없습니다: $runner"
  exec "${command[@]}"
}

campaign_one() {
  local attack=$1 campaign_id=$2 enabled=$3 dry_run=$4 profile=${5:-p5}
  local config env_name runner
  local -a command
  valid_run_id "$campaign_id" || fail "CAMPAIGN_ID가 안전하지 않습니다"
  [[ $enabled == 1 ]] || fail "캠페인에는 명시적 --enable이 필요합니다"
  if is_common_signal "$attack"; then
    command=(python3 "$REPROCTL" signal-campaign "$attack" "$campaign_id" --profile "$profile" --enable)
    if [[ $dry_run == 1 ]]; then print_command "${command[@]}"; return; fi
    exec "${command[@]}"
  fi
  if [[ $attack == auth-timeout ]]; then
    config=$(config_file "$attack")
    env_name=$(config_env "$attack")
    runner=$(run_binary "$attack")
    if [[ $dry_run == 1 ]]; then
      local index
      for index in 1 2 3; do
        print_command env "$env_name=$config" "$runner" control -n "$campaign_id-control-$index" -e 0
        print_command env "$env_name=$config" "$runner" attack -n "$campaign_id-attack-$index" -e 1
      done
      return
    fi
    [[ -f $config && ! -L $config ]] || fail "설정이 없습니다. 먼저 실행: ./tools/ctl.sh setup $attack"
    [[ -x $runner ]] || fail "runner가 없습니다: $runner"
    local index
    for index in 1 2 3; do
      env "$env_name=$config" "$runner" control -n "$campaign_id-control-$index" -e 0
      env "$env_name=$config" "$runner" attack -n "$campaign_id-attack-$index" -e 1
    done
    return
  fi
  if [[ $attack == rrc-storm ]]; then
    config=$(config_file "$attack")
    runner=$(run_binary "$attack")
    if [[ $dry_run == 1 ]]; then
      print_command env "RSS_CONF=$config" "$runner" -n "$campaign_id-control-1" -e 0
      print_command env "RSS_CONF=$config" "$runner" -n "$campaign_id-attack-1" -e 1
      echo "위 control→attack을 set 1..3으로 반복"
      return
    fi
    [[ -f $config && ! -L $config ]] || fail "설정이 없습니다. 먼저 실행: ./tools/ctl.sh setup $attack"
    [[ -x $runner ]] || fail "runner가 없습니다: $runner"
    local index
    for index in 1 2 3; do
      env "RSS_CONF=$config" "$runner" -n "$campaign_id-control-$index" -e 0
      env "RSS_CONF=$config" "$runner" -n "$campaign_id-attack-$index" -e 1
    done
    return
  fi
  config=$(config_file "$attack")
  env_name=$(config_env "$attack")
  runner=$(campaign_binary "$attack")
  command=(env "$env_name=$config" "$runner" -n "$campaign_id" -e 1)
  if [[ $dry_run == 1 ]]; then print_command "${command[@]}"; return; fi
  [[ -f $config && ! -L $config ]] || fail "설정이 없습니다. 먼저 실행: ./tools/ctl.sh setup $attack"
  [[ -x $runner ]] || fail "campaign runner가 없습니다: $runner"
  exec "${command[@]}"
}

same_cell_metadata() {
  case $1 in
    rrc-storm) echo "rrc-context-exhaustion L3-01-V rrc" ;;
    auth-timeout) echo "authentication-timeout-exhaustion L3-01-O auth-timeout" ;;
    blind-dos) echo "blind-dos L3-20 blind" ;;
    uplink-credential-flood) echo "uplink-credential-flood L3-21 uplink-credential-flood" ;;
    downlink-imsi) echo "downlink-identifier-exposure L3-24 downlink-imsi" ;;
    uplink-identifier-exposure) echo "uplink-identifier-exposure AN-02 uplink-imsi" ;;
    ue-capability) echo "ue-capability-hijacking L3-14 ue-capability" ;;
    nas-counter-desynchronization) echo "nas-counter-desynchronization L3-06 nas-counter-desync" ;;
    *) return 1 ;;
  esac
}

# timeout은 자체 프로세스 그룹을 만든다. 비동기 wait로 터미널 SIGINT를 즉시 받고,
# timeout에 TERM을 전달해 기존 runner cleanup과 --kill-after 상한을 사용한다.
run_same_cell_phase() {
  local phase_pid= status=0 interrupted=0 saved_int saved_term
  saved_int=$(trap -p INT)
  saved_term=$(trap -p TERM)
  trap 'interrupted=130; trap "" INT TERM; echo "same-cell: 중단 요청을 받았습니다. UE와 수집기를 정리합니다 (최대 120초)." >&2; [[ -z $phase_pid ]] || kill -TERM "$phase_pid" 2>/dev/null || true' INT
  trap 'interrupted=143; trap "" INT TERM; echo "same-cell: 종료 요청을 받았습니다. UE와 수집기를 정리합니다 (최대 120초)." >&2; [[ -z $phase_pid ]] || kill -TERM "$phase_pid" 2>/dev/null || true' TERM
  "$@" <&0 &
  phase_pid=$!
  if (( interrupted )); then kill -TERM "$phase_pid" 2>/dev/null || true; fi
  wait "$phase_pid" || status=$?
  if (( interrupted )); then
    wait "$phase_pid" 2>/dev/null || true
    status=$interrupted
  fi
  if [[ -n $saved_int ]]; then eval "$saved_int"; else trap - INT; fi
  if [[ -n $saved_term ]]; then eval "$saved_term"; else trap - TERM; fi
  return "$status"
}

same_cell_run_one() {
  local attack=$1 mode=$2 run_id=$3 count=$4 enabled=$5 dry_run=$6 severity=${7:-medium}
  local expected config env_name runner scenario rule alias normal_conf run_root enable_value child_dir phase_timeout
  local pre_hold post_hold hour_guard_expected broker_deadline
  local -a inner command
  attack=$(attack_id "$attack") || fail "알 수 없는 공격 ID: $1"
  read -r scenario rule alias < <(same_cell_metadata "$attack") \
    || fail "same-cell L3 자격 범위가 아닙니다: $attack"
  # blind-dos 는 공격 전에 피해 단말의 48비트 5G-S-TMSI 를 알아야 하는데 그 값이 AMF 로그에만
  # 나타난다. 단말은 Registration Accept 에서 받은 GUTI 를 저장만 하고 찍지 않기 때문이다.
  # 그래서 이 한 종만 CU 로그 읽기가 필요하다. 단말이 그 값을 파일로 적게 하면 풀린다.
  # blind-dos 는 DU 단독 모드에서도 CU 를 읽는다. 표적 5G-S-TMSI 가 AMF 로그에만 있고,
  # 증거 수집이 CU 의 로그와 pcap 을 가져오기 때문이다. 읽기와 tcpdump 뿐이므로
  # CU 에서 따로 돌고 있는 계측기와 탐지 엔진에 끼어들지 않는다
  if (( DU_ONLY )) && [[ $attack == blind-dos ]]; then
    echo "same-cell: blind-dos 의 F1AP 증거는 DU 에서 뜨고, 망 쪽 판정은 CU 의 탐지 엔진이 냅니다"
  fi
  expected=$(active_mode "$attack")
  [[ $mode == control || $mode == "$expected" ]] \
    || fail "$attack 모드는 control 또는 $expected 이어야 합니다"
  valid_run_id "$run_id" || fail "RUN_ID는 영문·숫자로 시작하고 ._-만 사용해야 합니다"
  [[ $SAME_CELL_HOUR_GUARD == 0 || $SAME_CELL_HOUR_GUARD == 1 ]] \
    || fail "SAME_CELL_HOUR_GUARD는 0 또는 1이어야 합니다"
  if [[ $attack == rrc-storm ]]; then
    # rrc-storm 만 broker 경로라 변수 이름에 BROKER_ 접두사가 붙음. 한 이름으로 전체를
    # 돌릴 수 있게 SAME_CELL_ 쪽을 대체값으로 받음. 안 받으면 그 값이 조용히 0 이 되어
    # 정상 단말이 공격과 동시에 붙는다
    pre_hold=${BROKER_NORMAL_PRE_HOLD_S:-${SAME_CELL_NORMAL_PRE_HOLD_S:-$DEFAULT_NORMAL_PRE_HOLD_S}}
    post_hold=${BROKER_NORMAL_POST_HOLD_S:-${SAME_CELL_NORMAL_POST_HOLD_S:-$DEFAULT_NORMAL_POST_HOLD_S}}
  else
    pre_hold=${SAME_CELL_NORMAL_PRE_HOLD_S:-$DEFAULT_NORMAL_PRE_HOLD_S}
    post_hold=${SAME_CELL_NORMAL_POST_HOLD_S:-$DEFAULT_NORMAL_POST_HOLD_S}
  fi
  stop_gap=${NORMAL_UE_STOP_GAP_S:-3}
  for value in "$pre_hold" "$post_hold" "$stop_gap" "$SAME_CELL_HOUR_GUARD_MARGIN_S"; do
    [[ $value =~ ^[0-9]+$ ]] || fail "유지·여유 시간은 0 이상의 정수여야 합니다: $value"
  done
  # 등급은 공격 쪽 단말 수가 정한다. 자격 관문은 6x2 모양만 받으므로 medium 은 자격을 끔
  local attack_ues_per_process=$UE_CONTEXT_ATTACK_UES_PER_PROCESS_MEDIUM
  local normal_pool_qualification=0
  if [[ $severity == high ]]; then
    attack_ues_per_process=$UE_CONTEXT_ATTACK_UES_PER_PROCESS_HIGH
    normal_pool_qualification=1
  fi
  hour_guard_expected=$((pre_hold + post_hold + SAME_CELL_HOUR_GUARD_MARGIN_S))
  # 240 = 기동 대기 120 + 공격 30 + 복구 마감 90
  broker_deadline=$((240 + pre_hold + post_hold))
  if [[ $mode == control ]]; then
    [[ $enabled == 0 ]] || fail "control에는 --enable을 붙이지 않습니다"
    enable_value=0
  else
    [[ $enabled == 1 ]] || fail "$mode 실행에는 명시적 --enable이 필요합니다"
    enable_value=1
  fi
  config=$(config_file "$attack")
  normal_conf=$(resolve_normal_conf "${RAN_REPRO_PROFILE_ID:-p5}")
  if [[ $attack == rrc-storm ]]; then
    run_root=${RAN_REPRO_RUN_ROOT:-$TESTBED_LOCAL/run}/rrc-same-cell
    child_dir=$run_root/$run_id
    runner="$ROOT/reproducers/rrc-signaling-storm/bin/rss-broker-witness"
    inner=(env "RSS_CONF=$config" "BROKER_NORMAL_CONF=$normal_conf" "BROKER_LOGDIR=$run_root" BROKER_ATTACK_PROCESSES=6
      "BROKER_ATTACK_UES_PER_PROCESS=$attack_ues_per_process" BROKER_WITNESS_MULTI_RU=1 "BROKER_WITNESS_UES=$count"
      "BROKER_NORMAL_POOL_WITNESS_UES=$count"
      BROKER_WITNESS_PHASE_MS=3000
      BROKER_START_GNB_LAST=1 "BROKER_NORMAL_POOL_QUALIFICATION=$normal_pool_qualification" BROKER_NORMAL_ATTACK_DURATION_S=30
      "BROKER_NORMAL_PRE_HOLD_S=$pre_hold" "BROKER_NORMAL_POST_HOLD_S=$post_hold" "NORMAL_UE_STOP_GAP_S=$stop_gap"
      BROKER_PY="$ROOT/workloads/normal-ue/tools/same_cell_broker.py"
      # endpoint 는 증인 단말 수 + 공격 프로세스 수임. 둘 중 하나만 바꾸면 ZMQ 끝점이 모자라
      # 마지막 프로세스가 붙지 못한다
      "BROKER_CMD=exec env NORMAL_UE_BROKER_ENDPOINTS=$((count + 6)) QT_QPA_PLATFORM=offscreen python3 '$ROOT/workloads/normal-ue/tools/same_cell_broker.py'"
      "$runner" "$mode" -n "$run_id" -d "$broker_deadline")
    if (( DU_ONLY )); then
      command=("${inner[@]}")
    else
      command=(env LIVE_E2E_REQUIRE_SAME_CELL=1 LIVE_E2E_WAIT_FOR_BASELINE=1
        "$ROOT/tools/p5-live-e2e" "$scenario" "$mode" "$run_id" "$rule" "$child_dir" -- "${inner[@]}")
    fi
  else
    env_name=$(config_env "$attack")
    runner=$(run_binary "$attack")
    evidence_env=()
    if (( DU_ONLY == 1 )); then
      if [[ $(f1_only_module "$attack") == yes ]]; then
        evidence_env=(CU_EVIDENCE=du-local)
        echo "same-cell: $attack 의 F1 증거를 DU 에서 뜹니다(CU 접속 없음)" >&2
      elif [[ $(external_detection_module "$attack") == yes ]]; then
        evidence_env=(CU_EVIDENCE=external)
        echo "same-cell: $attack 의 탐지 판정은 CU 의 계측기와 탐지 엔진이 냅니다(이 저장소는 단말 쪽만 측정)" >&2
      fi
    fi
    inner=(env "$env_name=$config" "${evidence_env[@]}" "$runner" "$mode" -n "$run_id" -e "$enable_value")
    local attack_pool endpoint_env=()
    attack_pool=$(attack_pool_size "$normal_conf")
    [[ -z $attack_pool ]] || endpoint_env=("SAME_CELL_DIAGNOSTIC_MAX_ENDPOINTS=$((count + attack_pool))")
    command=(env "SAME_CELL_NORMAL_PRE_HOLD_S=$pre_hold" "SAME_CELL_NORMAL_POST_HOLD_S=$post_hold"
      "${endpoint_env[@]}"
      "$env_name=$config" "$SAME_CELL" run "$alias" -n "$run_id" --count "$count"
      --config "$normal_conf" -- "${inner[@]}")
    if (( DU_ONLY == 0 )) \
      && [[ $attack != uplink-credential-flood && $attack != nas-counter-desynchronization ]]; then
      command=(env LIVE_E2E_REQUIRE_SAME_CELL=1 LIVE_E2E_WAIT_FOR_BASELINE=1
        "$ROOT/tools/p5-live-e2e" "$scenario" "$mode" "$run_id" "$rule" auto -- "${command[@]}")
    fi
  fi
  phase_timeout=${SAME_CELL_PHASE_TIMEOUT_S:-900}
  [[ $phase_timeout =~ ^[1-9][0-9]*$ && $phase_timeout -le 1800 ]] \
    || fail "SAME_CELL_PHASE_TIMEOUT_S는 1..1800초여야 합니다"
  command=(timeout --signal=TERM --kill-after=120s "${phase_timeout}s" "${command[@]}")
  if [[ $dry_run == 1 ]]; then print_command "${command[@]}"; return; fi
  command -v timeout >/dev/null || fail "timeout 명령이 필요합니다"
  [[ -f $config && ! -L $config ]] || fail "설정이 없습니다. 먼저 실행: ./tools/ctl.sh setup $attack"
  [[ -f $normal_conf && ! -L $normal_conf ]] || fail "normal UE 설정이 없습니다: $normal_conf"
  [[ -x $runner ]] || fail "runner가 없습니다: $runner"
  HOUR_GUARD_WAIT_STARTED_AT=
  HOUR_GUARD_WAIT_ENDED_AT=
  HOUR_GUARD_WAIT_S=
  export HOUR_GUARD_WAIT_STARTED_AT HOUR_GUARD_WAIT_ENDED_AT HOUR_GUARD_WAIT_S
  hour_guard_wait "$hour_guard_expected"
  echo "same-cell: 실행 ID=$run_id · 모드=$mode · 정상 UE=$count" >&2
  run_same_cell_phase "${command[@]}"
}

same_cell_campaign() {
  local suite=$1 campaign_id=$2 sets=$3 count=$4 enabled=$5 dry_run=$6 index attack mode run_id
  local -a attacks
  case $suite in
    # L3 공격 7종 회귀 묶음. 구성을 바꾸지 않는다. 이 이름으로 봉인한 자격 기록이 남아 있어
    # 같은 이름이 다른 집합을 가리키면 그 기록을 읽는 쪽에서 어느 집합이었는지 가릴 수 없다.
    l3-live)
      attacks=(rrc-storm auth-timeout blind-dos uplink-credential-flood downlink-imsi
               ue-capability nas-counter-desynchronization) ;;
    # 최종 평가 묶음. L3 6종에 상향 식별자 노출(AN-02)을 넣어 공격과 이상징후가 섞인 입력에서
    # 탐지 등급이 갈리는지 본다. ue-capability는 이 묶음에서 제외한다.
    eval-live)
      attacks=(rrc-storm auth-timeout blind-dos uplink-credential-flood downlink-imsi
               nas-counter-desynchronization uplink-identifier-exposure) ;;
    # 최종 산출 묶음. 단말 패치로 쏘는 공격 7종임 - L3 5종에 하향 IMSI 추출, 상향 식별자
    # 노출, UE 능력 탈취를 넣었다. NAS 카운터 비동기화는 쓰지 않으므로 넣지 않는다.
    final-live)
      attacks=(rrc-storm auth-timeout blind-dos uplink-credential-flood downlink-imsi
               ue-capability uplink-identifier-exposure) ;;
    *) fail "campaign 묶음은 l3-live, eval-live 또는 final-live여야 합니다" ;;
  esac
  # 묶음의 모듈마다 필요한 명령을 미리 본다. 캠페인은 길어서 중간에 멈추면 앞 실행이 버려진다
  for attack in "${attacks[@]}"; do require_same_cell_dependencies "$attack"; done
  # 두 묶음 모두 blind-dos 를 포함하므로 DU 단독에서는 묶음 자체가 성립하지 않는다
  valid_run_id "$campaign_id" || fail "CAMPAIGN_ID가 안전하지 않습니다"
  (( sets == 3 )) || fail "L3 same-cell 자격은 --sets 3으로 고정합니다"
  local campaign_normal_conf pinned
  # campaign 은 호출 전에 load_profile_env 가 끝나 RAN_REPRO_PROFILE_ID 가 있음
  campaign_normal_conf=$(resolve_normal_conf "${RAN_REPRO_PROFILE_ID:-p5}")
  pinned=$(pinned_normal_count "$campaign_normal_conf")
  count=${count:-${pinned:-$FALLBACK_NORMAL_COUNT}}
  [[ -z $pinned || $count == "$pinned" ]] \
    || fail "L3 same-cell 자격은 정상 UE --count $pinned 로 고정합니다(프로필 conf 의 NORMAL_UE_DEFAULT_COUNT)"
  [[ $enabled == 1 ]] || fail "캠페인에는 명시적 --enable이 필요합니다"
  # 탐지팀 요청(2026-11-19 p4): 캠페인은 경보 clear까지 관측해야 하므로 정상 UE를 공격 전
  # 30초·후 90초 유지한다. 이 유지는 campaign 전용이고, 순차 종료 간격은 runner 전역
  # 기본값(3초)이다. 사용자가 환경변수로 넘긴 값이 항상 우선한다.
  export SAME_CELL_NORMAL_PRE_HOLD_S=${SAME_CELL_NORMAL_PRE_HOLD_S:-30}
  export SAME_CELL_NORMAL_POST_HOLD_S=${SAME_CELL_NORMAL_POST_HOLD_S:-90}
  export BROKER_NORMAL_PRE_HOLD_S=${BROKER_NORMAL_PRE_HOLD_S:-30}
  export BROKER_NORMAL_POST_HOLD_S=${BROKER_NORMAL_POST_HOLD_S:-90}
  for attack in "${attacks[@]}"; do
    for ((index=1; index<=sets; index++)); do
      run_id="sc-$campaign_id-$attack-control-$index"
      same_cell_run_one "$attack" control "$run_id" "$count" 0 "$dry_run"
      mode=$(active_mode "$attack")
      run_id="sc-$campaign_id-$attack-$mode-$index"
      same_cell_run_one "$attack" "$mode" "$run_id" "$count" 1 "$dry_run"
    done
  done
}

list_attacks() {
  python3 "$REPROCTL" catalog
  printf '%-32s %-12s %-30s %s\n' uplink-dos legacy protocol-result-emulation "상향 DoS 단발 MAC 변조 결과 에뮬레이션"
}

for_each_strict() {
  local action=$1 target=$2 attack
  if [[ $target == all ]]; then
    for attack in "${ATTACKS[@]}"; do "$action" "$attack"; done
  else
    attack=$(attack_id "$target") || fail "알 수 없는 공격 ID: $target"
    "$action" "$attack"
  fi
}

doctor_targets() {
  local target=$1 attack failed=0
  if [[ $target == all ]]; then
    for attack in "${ATTACKS[@]}"; do doctor_one "$attack" || failed=1; done
  else
    attack=$(attack_id "$target") || fail "알 수 없는 공격 ID: $target"
    doctor_one "$attack" || failed=1
  fi
  return "$failed"
}

menu() {
  echo "기지국 공격 재현 통합 컨트롤러"
  PS3="공격 번호 선택: "
  select choice in "${ATTACKS[@]}" 종료; do
    [[ $choice == 종료 ]] && return
    [[ -n $choice ]] || { echo "잘못된 선택입니다"; continue; }
    local label mode action run_id answer
    label=$(attack_label "$choice")
    mode=$(active_mode "$choice")
    echo "선택: $label ($(attack_kind "$choice"))"
    PS3="작업 번호 선택: "
    select action in 상태점검 환경준비_및_빌드 정상대조 "$mode" 3세트_캠페인 뒤로; do
      case $action in
        상태점검) require_qualified_checkout && doctor_one "$choice" || true; break ;;
        환경준비_및_빌드)
          read -r -p "설정 생성·OAI 준비·빌드를 시작하려면 SETUP 입력: " answer
          if [[ $answer == SETUP ]]; then setup_one "$choice"; else echo "취소됨"; fi
          break ;;
        정상대조)
          run_id="$choice-control-$(date -u +%Y%m%dT%H%M%SZ)"
          read -r -p "RUN_ID [$run_id]: " answer; run_id=${answer:-$run_id}
          run_one "$choice" control "$run_id" 0 0
          ;;
        "$mode")
          run_id="$choice-$mode-$(date -u +%Y%m%dT%H%M%SZ)"
          read -r -p "RUN_ID [$run_id]: " answer; run_id=${answer:-$run_id}
          read -r -p "격리 테스트베드임을 확인하려면 ENABLE 입력: " answer
          if [[ $answer == ENABLE ]]; then run_one "$choice" "$mode" "$run_id" 1 0; else echo "취소됨"; fi
          ;;
        3세트_캠페인)
          run_id="$choice-campaign-$(date -u +%Y%m%dT%H%M%SZ)"
          read -r -p "CAMPAIGN_ID [$run_id]: " answer; run_id=${answer:-$run_id}
          read -r -p "격리 테스트베드임을 확인하려면 ENABLE 입력: " answer
          if [[ $answer == ENABLE ]]; then campaign_one "$choice" "$run_id" 1 0; else echo "취소됨"; fi
          ;;
        뒤로) break ;;
        *) echo "잘못된 선택입니다" ;;
      esac
    done
  done
}

# 정상 UE 수를 L3 자격 실행에서 한 값으로 묶는다. 그 수를 여기에 적지 않고 프로필 conf 의
# NORMAL_UE_DEFAULT_COUNT 에서 읽음 - 단말 설정과 코어 가입자 묶음도 테스트베드 설정의
# NORMAL_UE_COUNT 에서 생성되므로, 수를 두 곳에 적으면 반드시 어긋남
# 정상 단말 풀 프로필 conf 를 찾는 순서.
#   1  $NORMAL_UE_CONF                          사람이 직접 지정한 경로
#   2  workloads/normal-ue/conf/<프로필>.conf    저장소 안에 둔 것
#   3  <UE_CONF_DIR>/profile-<프로필>.conf       tools/testbed-render 가 만든 것
# 3 이 있어야 저장소를 새 호스트에 그대로 가져가도 돌아감. 그 파일은 호스트에만 있는 빌드
# 경로를 담으므로 저장소에 넣을 수 없다. UE_CONF_DIR 은 단일 설정에서 읽는다
# 기본 프로필 이름은 단일 설정의 PROFILE_ID 에서 읽는다. 두 곳에 적으면 어긋나므로
#	설정이 없거나 그 칸이 비어 있을 때만 종전 기본값 p5 를 쓴다
# setup all 이 긴 빌드에 들어가기 전에 저장소 밖 준비물을 먼저 본다. 빌드 중간에 멈추면
#	어느 준비물이 없어서인지 로그를 거슬러 찾아야 하므로, 여기서 이름을 들어 멈춤.
#	검사 항목은 conf/testbed.conf.example 머리의 [A], [B], [D] 임. 코어 컨테이너는 보지 않음
#	- setup 은 코어와 말하지 않음. 가입자 등록은 CU 에서 testbed-core-apply 가 하고
#	  그 도구가 같은 검사를 자기 안에 가지고 있음. 여기서 또 보면 코어가 없는
#	  DU 호스트에서 멀쩡한 준비물에도 setup 이 멈춤
preflight_setup() {
	local conf=${TESTBED_CONF:-$ROOT/conf/testbed.conf} base build_dir missing=0
	[[ -f $conf && ! -L $conf ]] \
		|| fail "단일 설정이 없습니다: $conf (conf/testbed.conf.example 을 복사해 채울 것)"
	base=${OAI_BASE:-$(sed -n 's/^OAI_BASE=\(.*\)$/\1/p' "$conf" | tail -1)}
	base=${base:-/root/OAI}
	if [[ ! -d $base/.git ]]; then
		echo "[A] 기준 OAI 저장소가 없습니다: $base" >&2
		echo "    git clone https://gitlab.eurecom.fr/oai/openairinterface5g.git $base" >&2
		missing=1
	fi
	build_dir=$(sed -n 's/^OCUDU_BUILD_DIR=\(.*\)$/\1/p' "$conf" | tail -1)
	if [[ -n $build_dir && ! -x $build_dir/apps/du/odu ]]; then
		echo "[B] 기지국 바이너리가 없습니다: $build_dir/apps/du/odu" >&2
		missing=1
	fi
	[[ $(id -u) -eq 0 ]] || { echo "[D] root 권한이 필요합니다. sudo 로 실행할 것" >&2; missing=1; }
	[[ $missing -eq 0 ]] || fail "준비물이 모자랍니다. conf/testbed.conf.example 머리의 [A]~[D] 를 볼 것"
}

default_profile() {
	local conf=${TESTBED_CONF:-$ROOT/conf/testbed.conf} value=
	if [[ -f $conf && ! -L $conf ]]; then
		value=$(sed -n 's/^PROFILE_ID=\(.*\)$/\1/p' "$conf" | tail -1)
	fi
	printf '%s\n' "${value:-p5}"
}

resolve_normal_conf() {
  local profile=$1 candidate testbed_conf ue_conf_dir rendered
  if [[ -n ${NORMAL_UE_CONF:-} ]]; then printf '%s\n' "$NORMAL_UE_CONF"; return; fi
  candidate=$ROOT/workloads/normal-ue/conf/$profile.conf
  if [[ -f $candidate && ! -L $candidate ]]; then printf '%s\n' "$candidate"; return; fi
  testbed_conf=${RAN_TESTBED_CONF:-$ROOT/conf/testbed.conf}
  if [[ -f $testbed_conf && ! -L $testbed_conf ]]; then
    ue_conf_dir=$(sed -n 's/^UE_CONF_DIR=\(.*\)$/\1/p' "$testbed_conf" | tail -1)
    ue_conf_dir=${ue_conf_dir:-$TESTBED_LOCAL/ue}
    rendered=$ue_conf_dir/profile-$profile.conf
    if [[ -n $ue_conf_dir && -f $rendered && ! -L $rendered ]]; then printf '%s\n' "$rendered"; return; fi
  fi
  # 어느 것도 없으면 2번 경로를 돌려준다. 호출자의 검사가 그 경로를 들어 멈추게 하려는 것임
  printf '%s\n' "$candidate"
}

profile_value() {
  local conf=$1 key=$2
  sed -n "s/^$key=\\(.*\\)$/\\1/p" "$conf" | tail -1
}

# 동시에 뜰 수 있는 ZMQ 끝점 상한. same-cell-run 이 (공격 슬롯 + 정상 단말) 합계를 이 값과
# 견주므로, 정상 단말 수를 바꾸면 같이 커져야 함. 리터럴로 두면 수를 바꾼 쪽만 늘고 여기가
# 그대로라 가장 큰 공격(인증 고착 10대)에서만 조용히 멈춘다. 그래서 생성된 공격 가입자
# 묶음의 대수에서 뽑는다
attack_pool_size() {
  local conf=$1 attack_cfg value
  # 읽을 수 없으면 빈 값. 그때는 상한을 넘기지 않고 runner 의 기본값에 맡긴다
  [[ -f $conf && ! -L $conf ]] || return 0
  attack_cfg=$(profile_value "$conf" NORMAL_UE_ATTACK_CFG)
  [[ -n $attack_cfg && -f $attack_cfg && ! -L $attack_cfg ]] || return 0
  value=$(grep -c '^uicc' "$attack_cfg" || true)
  [[ $value =~ ^[1-9][0-9]*$ ]] || return 0
  printf '%s\n' "$value"
}

pinned_normal_count() {
  local conf=$1 value
  # 읽을 수 없으면 빈 값을 돌려준다. --dry-run 은 프로필 환경을 불러오지 않아 이 파일을
  # 못 찾을 수 있으므로, 못 찾았다고 멈추면 건조 실행이 깨진다. 묶기는 읽은 경우에만 한다
  [[ -f $conf && ! -L $conf ]] || return 0
  value=$(sed -n 's/^NORMAL_UE_DEFAULT_COUNT=\([0-9][0-9]*\)$/\1/p' "$conf" | tail -1)
  [[ $value =~ ^[1-9][0-9]*$ ]] || return 0
  printf '%s\n' "$value"
}

# 프로필 conf 를 읽을 수 없을 때 쓰는 대체값. 이 값으로 도는 것은 테스트와 건조 실행뿐이고,
# 렌더된 테스트베드에서는 위 함수가 프로필 conf 의 수를 돌려주어 그것으로 묶인다
FALLBACK_NORMAL_COUNT=5

same_cell_cli() {
  local action=${1:-} attack mode= run_id= profile=$(default_profile) count= severity= sets=3 enabled=0 dry_run=0 campaign_id= suite=
  [[ $# == 0 ]] || shift
  case $action in
    # 그 공격의 활성 모드를 찍는다. 호출하는 쪽이 모드 목록을 따로 들고 있으면 반드시
    # 어긋나므로(실측: 실행기가 ue-capability 를 attack 으로 적어 두 모듈이 멈췄다)
    # active_mode 한 곳만 보게 하려고 둠
    mode)
      [[ $# -ge 1 ]] || fail "same-cell mode 에는 공격 ID가 필요합니다"
      attack=$(attack_id "$1") || fail "알 수 없는 공격 ID: $1"
      active_mode "$attack"
      ;;
    # 이 환경의 정상 단말 대수를 찍는다. 프로필 conf 를 읽을 수 있으면 그 수이고, 못 읽으면
    # 대체값이다. 화면 문구와 그림이 대수를 따로 적으면 설정을 바꿀 때 반드시 어긋나므로
    # (실측: 자격 기록이 6대 실행에서 "ues":5 를 적고 있었다) 묶는 자리 한 곳만 보게 하려고 둠
    count)
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
          *) fail "알 수 없는 옵션: $1" ;;
        esac
      done
      count=$(pinned_normal_count "$(resolve_normal_conf "$profile")")
      printf '%s\n' "${count:-$FALLBACK_NORMAL_COUNT}"
      ;;
    doctor)
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
          --du-only) DU_ONLY=1; shift ;;
          *) fail "알 수 없는 옵션: $1" ;;
        esac
      done
      reproctl_doctor "$profile"
      load_profile_env "$profile"
      require_runnable_backend
      require_same_cell_dependencies
      local normal_conf; normal_conf=$(resolve_normal_conf "${RAN_REPRO_PROFILE_ID:-p5}")
      local doctor_count; doctor_count=$(pinned_normal_count "$normal_conf")
      "$NORMAL_UE" doctor --profile "$profile" --config "$normal_conf" \
        --count "${doctor_count:-$FALLBACK_NORMAL_COUNT}"
      for attack in rrc-storm auth-timeout blind-dos uplink-credential-flood downlink-imsi ue-capability nas-counter-desynchronization uplink-identifier-exposure; do
        doctor_one "$attack"
      done
      ;;
    run)
      attack=${1:-}; [[ $# == 0 ]] || shift
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
          --mode) [[ $# -ge 2 ]] || fail "--mode 값이 필요합니다"; mode=$2; shift 2 ;;
          --du-only) DU_ONLY=1; shift ;;
          --run-id|-n) [[ $# -ge 2 ]] || fail "--run-id 값이 필요합니다"; run_id=$2; shift 2 ;;
          --count) [[ $# -ge 2 ]] || fail "--count 값이 필요합니다"; count=$2; shift 2 ;;
          --severity) [[ $# -ge 2 ]] || fail "--severity 값이 필요합니다"; severity=$2; shift 2 ;;
          --enable) enabled=1; shift ;;
          --dry-run) dry_run=1; shift ;;
          *) fail "알 수 없는 옵션: $1" ;;
        esac
      done
      [[ -n $attack && -n $mode ]] || fail "same-cell run에는 공격 ID와 --mode가 필요합니다"
      # 이 검사는 load_profile_env 보다 먼저 돌아 RAN_REPRO_PROFILE_ID 가 아직 없음.
      # 그래서 --profile 로 받은 이름을 그대로 쓴다
      local normal_conf pinned
      normal_conf=$(resolve_normal_conf "$profile")
      pinned=$(pinned_normal_count "$normal_conf")
      [[ -z $severity || $severity == medium || $severity == high ]] \
        || fail "--severity 는 medium 또는 high 여야 합니다"
      [[ $severity != high || $attack == rrc-storm || $attack == blind-dos ]] \
        || fail "high 등급은 rrc-storm 과 blind-dos 에만 있습니다: $attack"
      if [[ $attack == rrc-storm ]]; then
        # 정상 단말 수는 등급마다 다름. 프로필에 박힌 수는 쓰지 않음
        if [[ $severity == high ]]; then
          count=${count:-$UE_CONTEXT_NORMAL_COUNT_HIGH}
        else
          count=${count:-$UE_CONTEXT_NORMAL_COUNT}
        fi
      else
      count=${count:-${pinned:-$FALLBACK_NORMAL_COUNT}}
      [[ -z $pinned || $count == "$pinned" ]] \
        || fail "L3 same-cell 자격은 정상 UE --count $pinned 로 고정합니다(프로필 conf 의 NORMAL_UE_DEFAULT_COUNT)"
      fi
      run_id=${run_id:-sc-$attack-$mode-$(date -u +%Y%m%dT%H%M%SZ)}
      if [[ $dry_run == 0 ]]; then
        if (( DU_ONLY )); then
          echo "same-cell: DU 단독 모드. CU 에 접속하지 않습니다." >&2
        else
          echo "same-cell: 실행 전 환경과 CU 연결을 점검합니다." >&2
        fi
        reproctl_doctor "$profile"
        load_profile_env "$profile"
        require_runnable_backend
        require_same_cell_dependencies "$attack"
      fi
      same_cell_run_one "$attack" "$mode" "$run_id" "$count" "$enabled" "$dry_run" "${severity:-medium}"
      ;;
    campaign)
      suite=${1:-}
      [[ $suite == l3-live || $suite == eval-live || $suite == final-live ]] \
        || fail "지원하는 same-cell campaign은 l3-live, eval-live 또는 final-live입니다"
      shift
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
          --campaign-id|-n) [[ $# -ge 2 ]] || fail "--campaign-id 값이 필요합니다"; campaign_id=$2; shift 2 ;;
          --sets) [[ $# -ge 2 ]] || fail "--sets 값이 필요합니다"; sets=$2; shift 2 ;;
          --du-only) DU_ONLY=1; shift ;;
          --count) [[ $# -ge 2 ]] || fail "--count 값이 필요합니다"; count=$2; shift 2 ;;
          --enable) enabled=1; shift ;;
          --dry-run) dry_run=1; shift ;;
          *) fail "알 수 없는 옵션: $1" ;;
        esac
      done
      campaign_id=${campaign_id:-${suite%-live}-$(date -u +%Y%m%dT%H%M%SZ)}
      (( ${#campaign_id} <= 24 )) || fail "CAMPAIGN_ID는 24자 이하여야 합니다"
      if [[ $dry_run == 0 ]]; then
        if (( DU_ONLY )); then
          echo "same-cell: DU 단독 모드. CU 에 접속하지 않습니다." >&2
        else
          echo "same-cell: 캠페인 전 환경과 CU 연결을 점검합니다." >&2
        fi
        reproctl_doctor "$profile"
        load_profile_env "$profile"
        require_runnable_backend
        require_same_cell_dependencies
      fi
      same_cell_campaign "$suite" "$campaign_id" "$sets" "$count" "$enabled" "$dry_run"
      ;;
    start|status|stop)
      exec "$SAME_CELL" "$action" "$@"
      ;;
    *) fail "same-cell 작업은 doctor, run, campaign, start, status, stop 중 하나여야 합니다" ;;
  esac
}

cell_cli() {
  local action=${1:-help} profile=$(default_profile) dry_run=0 session_id="" option modules="" module_list=() module raw_module
  shift || true
  case $action in
    up|start)
      local -a start_args=()
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
          -n|--session-id) [[ $# -ge 2 ]] || fail "session id 값이 필요합니다"; start_args+=(-n "$2"); shift 2 ;;
          --count) [[ $# -ge 2 ]] || fail "count 값이 필요합니다"; start_args+=(--count "$2"); shift 2 ;;
          --config) [[ $# -ge 2 ]] || fail "config 값이 필요합니다"; start_args+=(--config "$2"); shift 2 ;;
          --modules) [[ $# -ge 2 ]] || fail "modules 값이 필요합니다"; modules=$2; shift 2 ;;
          --du-only) DU_ONLY=1; shift ;;
          --dry-run) dry_run=1; shift ;;
          *) fail "알 수 없는 옵션: $1" ;;
        esac
      done
      if [[ -n ${modules:-} ]]; then
        local normalized="" module
        IFS=, read -r -a module_list <<<"$modules"
        for module in "${module_list[@]}"; do
          raw_module=$module
          module=$(attack_id "$raw_module") || fail "알 수 없는 모듈입니다: $raw_module"
          case $module in
            uplink-credential-flood|downlink-imsi|ue-capability|nas-counter-desynchronization) ;;
            *) fail "예약 슬롯은 단일 UE 모듈만 지원합니다: $module (L3-20·L3-01-O는 아직 미배선)" ;;
          esac
          normalized+=${normalized:+,}$module
        done
        start_args+=(--modules "$normalized")
      fi
      if (( ${#start_args[@]} == 0 )); then
        start_args=(-n "cell-$(date -u +%Y%m%dT%H%M%SZ)")
      fi
      [[ -x $SAME_CELL ]] || fail "cell runner가 없습니다: $SAME_CELL"
      if [[ $dry_run == 1 ]]; then
        printf 'SAME_CELL_START: same-cell-run start %s\n' "${start_args[*]}"
        return 0
      fi
      reproctl_doctor "$profile" >/dev/null
      require_same_cell_dependencies
      exec "$SAME_CELL" start "${start_args[@]}"
      ;;
    down|stop)
      [[ -x $SAME_CELL ]] || fail "cell runner가 없습니다: $SAME_CELL"
      while [[ $# -gt 0 ]]; do
        case $1 in --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; shift 2 ;; *) fail "알 수 없는 옵션: $1" ;; esac
      done
      exec "$SAME_CELL" stop
      ;;
    status)
      while [[ $# -gt 0 ]]; do
        case $1 in --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; shift 2 ;; *) fail "알 수 없는 옵션: $1" ;; esac
      done
      exec "$SAME_CELL" status
      ;;
    *) fail "cell 작업은 up, down, status 중 하나여야 합니다" ;;
  esac
}

attack_cli() {
  local action=${1:-help} attack="" profile=$(default_profile) enabled=0 dry_run=0 run_id=""
  shift || true
  [[ $action == run ]] || fail "attack 작업은 run 하나입니다"
  attack=${1:-}; [[ $# == 0 ]] || shift
  while [[ $# -gt 0 ]]; do
    case $1 in
      --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; shift 2 ;;
      -n|--run-id) [[ $# -ge 2 ]] || fail "run id 값이 필요합니다"; run_id=$2; shift 2 ;;
      --enable) enabled=1; shift ;;
      --dry-run) dry_run=1; shift ;;
      *) fail "알 수 없는 옵션: $1" ;;
    esac
  done
  [[ -n $attack ]] || fail "attack run에는 공격 ID가 필요합니다"
  attack=$(attack_id "$attack") || fail "알 수 없는 공격 ID: $1"
  [[ $enabled == 1 ]] || fail "attack run에는 명시적 --enable이 필요합니다"
  run_id=${run_id:-atk-$attack-$(date -u +%Y%m%dT%H%M%SZ)}
  if [[ $dry_run == 1 ]]; then
    printf 'CELL_UP: ./tools/ctl.sh cell up --modules <session modules>\n'
    printf 'SLOT_GATE: %s slot 0->1 -> UE gate -> attack -> retire\n' "$attack"
    printf 'LABEL: run_id=%s attack=%s cell=p5-same-cell\n' "$run_id" "$attack"
    return 0
  fi
  [[ -x $SAME_CELL ]] || fail "same-cell runner가 없습니다: $SAME_CELL"
  case $attack in
    uplink-credential-flood|downlink-imsi|ue-capability|nas-counter-desynchronization) ;;
    *) fail "예약 슬롯은 단일 UE 모듈만 지원합니다: $attack (L3-20·L3-01-O는 아직 미배선)" ;;
  esac
  exec "$SAME_CELL" attack "$attack" -n "$run_id"
}

usage() {
  cat <<'EOF'
사용법:
  ./tools/ctl.sh                         대화형 메뉴
  ./tools/ctl.sh list                    공격 목록과 재현 유형
  ./tools/ctl.sh doctor [ID|all]         설정·빌드 상태 확인
  ./tools/ctl.sh setup ID|all            설정 생성 + 전용 OAI 준비 + 빌드
  ./tools/ctl.sh build ID|all            이미 준비된 OAI에서 빌드
  ./tools/ctl.sh run ID MODE RUN_ID [--profile NAME] [--enable] [--dry-run]
  ./tools/ctl.sh campaign ID [CAMPAIGN_ID] [--profile NAME] --enable [--dry-run]
  ./tools/ctl.sh replay RUN_ID --profile NAME
  ./tools/ctl.sh report RUN_ID [--profile NAME]
  ./tools/ctl.sh verify RUN_ID [--profile NAME]
  ./tools/ctl.sh coverage
  ./tools/ctl.sh validate
  ./tools/ctl.sh normal-ue setup|build|doctor|start|status|stop [--profile NAME] [--count N]
  ./tools/ctl.sh same-cell doctor --profile NAME
  ./tools/ctl.sh same-cell run ID --profile NAME --mode control|attack|emulation [--run-id ID] [--enable]
  ./tools/ctl.sh same-cell campaign l3-live|eval-live|final-live --profile NAME --sets 3 [--count N] --enable
     --count N 은 프로필 conf 의 NORMAL_UE_DEFAULT_COUNT 와 같아야 함. 생략하면 그 값을 씀
  ./tools/ctl.sh cell up [-n SESSION_ID] [--count N] [--profile NAME]   # 셀+정상 UE N 대 상시 유지
  ./tools/ctl.sh cell down|status [--profile NAME]
  ./tools/ctl.sh attack run ID --profile NAME --enable [--run-id ID]   # 예약 슬롯 공격(배선 전, fail-closed)
  ./tools/ctl.sh same-cell start -n SESSION_ID [--count N]  # 옛 개발 세션
  ./tools/ctl.sh same-cell status|stop
  ./tools/ctl.sh reference list
  ./tools/ctl.sh reference build REF_ID --profile NAME
  ./tools/ctl.sh reference doctor REF_ID --profile NAME
  ./tools/ctl.sh reference run REF_ID --profile NAME --mode control|attack [--run-id ID] [--enable]
  ./tools/ctl.sh reference campaign REF_ID --profile NAME --sets N --enable

ID 전체 목록: ./tools/ctl.sh list
MODE: control 또는 목록에 맞는 attack/emulation

setup은 현재 p5 경로를 기본값으로 사용한다. 다른 호스트에서는 OAI_BASE와
RRC_OAI/BLIND_OAI/UPLINK_OAI/AUTH_TIMEOUT_OAI/DOWNLINK_IMSI_OAI/UE_CAPABILITY_OAI/NAS_DESYNC_OAI를 지정한다.
EOF
}

main() {
  local subcommand=${1:-menu} target attack mode run_id enabled=0 dry_run=0 option profile=$(default_profile) profile_given=0 normal_conf
  case $subcommand in
    menu) require_qualified_checkout; menu ;;
    list) list_attacks ;;
    coverage) python3 "$REPROCTL" coverage ;;
    validate) python3 "$REPROCTL" validate ;;
    normal-ue)
      [[ -x $NORMAL_UE ]] || fail "normal-ue runner가 없습니다: $NORMAL_UE"
      case ${2:-} in status|stop) ;; *) require_qualified_checkout ;; esac
      shift
      exec "$NORMAL_UE" "$@" ;;
    reference)
      shift
      exec python3 "$ROOT/references/bin/reference-ctl" "$@" ;;
    cell)
      shift
      cell_cli "$@" ;;
    attack)
      shift
      attack_cli "$@" ;;
    same-cell)
      [[ -x $SAME_CELL ]] || fail "same-cell runner가 없습니다: $SAME_CELL"
      case ${2:-} in
        status|stop) ;;
        *) [[ " $* " == *" --dry-run "* ]] || require_qualified_checkout ;;
      esac
      shift
      same_cell_cli "$@" ;;
    doctor)
      command -v git >/dev/null && command -v python3 >/dev/null \
        || fail "git과 python3가 필요합니다"
      target=all
      shift
      while [[ $# -gt 0 ]]; do
        case $1 in
          --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; profile_given=1; shift 2 ;;
          --du-only) DU_ONLY=1; shift ;;
          *) target=$1; shift ;;
        esac
      done
      if [[ $profile_given == 1 ]]; then
        reproctl_doctor "$profile"
        load_profile_env "$profile"
        require_runnable_backend
      else
        require_qualified_checkout
      fi
      doctor_targets "$target" ;;
    setup|build)
      [[ $# -ge 2 ]] || fail "$subcommand는 ID 또는 all이 필요합니다"
      target=$2; shift 2
      while [[ $# -gt 0 ]]; do
        case $1 in --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; profile_given=1; shift 2 ;; *) fail "알 수 없는 옵션: $1" ;; esac
      done
      require_qualified_checkout
      if [[ $profile_given == 1 ]]; then load_profile_env "$profile"; require_runnable_backend; fi
      if [[ $subcommand == setup ]]; then
        [[ $target == all ]] && preflight_setup
        for_each_strict setup_one "$target"
        # 정상 단말은 공격 목록에 없지만 same-cell 실행에 6대가 필요함. setup all 뒤에
        #	run.sh 가 바로 돌아야 하므로 이 걸음을 사람에게 남기지 않음
        if [[ $target == all ]]; then
          echo "[normal-ue] 정상 단말 트리 준비"
          normal_conf=$(resolve_normal_conf "$profile")
          "$NORMAL_UE" setup --profile "$profile" --config "$normal_conf"
          "$NORMAL_UE" build --profile "$profile" --config "$normal_conf"
        fi
      else
        for_each_strict build_one "$target"
      fi ;;
    run)
      [[ $# -ge 4 ]] || fail "run은 ID MODE RUN_ID가 필요합니다"
      attack=$(attack_id "$2") || fail "알 수 없는 공격 ID: $2"
      mode=$3
      run_id=$4
      shift 4
      while [[ $# -gt 0 ]]; do
        case $1 in --enable) enabled=1; shift ;; --dry-run) dry_run=1; shift ;; --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; profile_given=1; shift 2 ;; *) fail "알 수 없는 옵션: $1" ;; esac
      done
      [[ $dry_run == 1 ]] || require_qualified_checkout
      if [[ $profile_given == 1 ]] && ! is_common_signal "$attack"; then
        load_profile_env "$profile"
        require_runnable_backend
      fi
      run_one "$attack" "$mode" "$run_id" "$enabled" "$dry_run" "$profile"
      ;;
    campaign)
      [[ $# -ge 2 ]] || fail "campaign은 ID가 필요합니다"
      attack=$(attack_id "$2") || fail "알 수 없는 공격 ID: $2"
      if [[ ${3:-} == --* || -z ${3:-} ]]; then target="$attack-campaign-$(date -u +%Y%m%dT%H%M%SZ)"; shift 2; else target=$3; shift 3; fi
      while [[ $# -gt 0 ]]; do
        case $1 in --enable) enabled=1; shift ;; --dry-run) dry_run=1; shift ;; --profile) [[ $# -ge 2 ]] || fail "--profile 값이 필요합니다"; profile=$2; profile_given=1; shift 2 ;; *) fail "알 수 없는 옵션: $1" ;; esac
      done
      [[ $dry_run == 1 ]] || require_qualified_checkout
      if [[ $profile_given == 1 ]] && ! is_common_signal "$attack"; then
        load_profile_env "$profile"
        require_runnable_backend
      fi
      campaign_one "$attack" "$target" "$enabled" "$dry_run" "$profile"
      ;;
    replay)
      [[ $# == 4 && $3 == --profile ]] || fail "replay RUN_ID --profile NAME 형식이 필요합니다"
      exec python3 "$REPROCTL" replay "$2" --profile "$4" ;;
    report|verify)
      [[ $# -ge 2 ]] || fail "$subcommand RUN_ID가 필요합니다"
      run_id=$2; shift 2
      if [[ $# -gt 0 ]]; then [[ $# == 2 && $1 == --profile ]] || fail "--profile NAME 형식이 필요합니다"; profile=$2; exec python3 "$REPROCTL" "$subcommand" "$run_id" --profile "$profile"; fi
      exec python3 "$REPROCTL" "$subcommand" "$run_id" ;;
    -h|--help|help) usage ;;
    *) usage; fail "알 수 없는 명령: $subcommand" ;;
  esac
}

main "$@"
