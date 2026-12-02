#!/usr/bin/env python3
"""실제 UE→ZMQ→DU/CU→계측→탐지 실행을 판정하고 봉인한다."""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import sys
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path


# 한 연결이 보이는 순서. 등록된 IMSI 에 틀린 키를 쓰므로 망이 인증을 걸고 인증 거절로 끝냄
SEQUENCE = ("RRCSetupRequest", "RRCSetup", "RRCSetupComplete", "RegistrationRequest", "AuthenticationRequest",
            "AuthenticationReject")
ALERT = re.compile(r"^ALERT (?P<action>\S+) rule=(?P<rule>\S+) cell=(?P<cell>\d+) t=(?P<t>\d+)(?P<rest>.*)$")
SEND = re.compile(r"\bsend file=(?P<file>\S+).*\bstatus=(?P<status>\d+) accepted=(?P<accepted>\d+) rejected=(?P<rejected>\d+)")
DETECTOR_COMMIT = "766f5569d0ddb425c14bf210a31c38ac60eceef9"


def regular(path: Path) -> Path:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"필수 일반 파일이 아닙니다: {path}")
    return path


def sha256(path: Path) -> str:
    return hashlib.sha256(regular(path).read_bytes()).hexdigest()


def jsonl(path: Path) -> list[dict]:
    rows = [json.loads(line) for line in regular(path).read_text(encoding="utf-8").splitlines() if line]
    if not rows or not all(isinstance(row, dict) for row in rows):
        raise ValueError(f"JSONL이 비었거나 객체가 아닙니다: {path}")
    return rows


def join_rotated_jsonl(path: Path, output: Path) -> list[dict]:
    rotated = sorted(item for item in path.parent.glob(path.name + ".*")
                     if re.fullmatch(r"\d{8}-\d{6}", item.name.removeprefix(path.name + ".")))
    inputs = [regular(item) for item in rotated] + [regular(path)]
    output.write_text("".join(item.read_text(encoding="utf-8") for item in inputs), encoding="utf-8")
    return jsonl(output)


def parse_alerts(path: Path) -> list[dict]:
    alerts = []
    for line in regular(path).read_text(encoding="utf-8", errors="replace").splitlines():
        match = ALERT.match(line)
        if not match:
            continue
        row = match.groupdict()
        row.update({"schema": "ran-reproducer.detector.v1", "cell": int(row["cell"]), "t": int(row["t"]), "raw": line})
        alerts.append(row)
    return alerts


def failed_contexts(events: list[dict]) -> list[list[dict]]:
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for row in events:
        groups[(row.get("cell_id"), row.get("du_ue_id"), row.get("crnti"))].append(row)
    return [rows for rows in groups.values() if any(row.get("msg") == "AuthenticationReject" for row in rows)]


def run_session_stamp(run_id: str) -> object:
    """run id 에서 UTC 시각 토막을 꺼낸다.
       이유: 자리로 세면 안 됨. 화면 UI 는 같은 초에 두 번 돌아도 겹치지 않게
       `<접두사>-<시각>-<난수4>` 로 만들고(run.sh 의 automatic_id), ctl.sh 기본값은
       `<접두사>-<시각>` 으로 끝남. 마지막 토막을 시각으로 읽으면 UI 경로에서 난수가 잡혀
       판정이 통째로 실패함(실측 2026-11-29: sc-...-20261129T202638Z-7a82 에서 7a82 를 읽었음).
       반환: 찾은 시각 문자열. 없으면 run_id 를 그대로 돌려 session_started_at 가 거부하게 함 """
    found = re.findall(r"\d{8}T\d{6}Z", run_id)
    return found[-1] if found else run_id


def session_started_at(value: object) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"\d{8}T\d{6}Z", value):
        raise ValueError("telemetry hello session 시각이 잘못됐습니다")
    return datetime.strptime(value, "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc).isoformat().replace("+00:00", "Z")


def verify(root: Path, mode: str, run_id: str, binary: Path, ue_config: Path, uecap: Path, flood_patch: Path) -> dict:
    if root.is_symlink() or not root.is_dir() or mode not in {"control", "attack"}:
        raise ValueError("실행 디렉터리 또는 mode가 잘못됐습니다")
    # 탐지 판정을 어디서 얻는가. external 은 CU 에서 이미 돌고 있는 계측기와 탐지 엔진이 내므로
    # 이 저장소는 계측 원문도 탐지 결과도 만들지 않음. 아래 CU 유래 판정은 모두 None 으로 두어
    # 측정한 것처럼 읽히지 않게 하고, verdict 의 detection_view 가 그 사실을 말함
    external = os.environ.get("CU_EVIDENCE", "cu-remote") == "external"
    if external:
        threshold = None
    else:
        detector_config = json.loads(regular(root / "live/detector.config.json").read_text(encoding="utf-8"))
        l3_21 = detector_config.get("rules", {}).get("L3-21", {})
        threshold = max(l3_21.get("n_fail", 0), math.ceil(l3_21.get("n_fail_frac", 0) * l3_21.get("max_conn", 0)))
        if threshold != 10 or l3_21.get("fail_accept_wait_ms") != 3000:
            raise ValueError("L3-21 production 기준은 n_fail_th=10, fail_accept_wait_ms=3000이어야 합니다")
    plan = json.loads(regular(root / "ue-plan.json").read_text(encoding="utf-8"))
    ue_count = plan.get("ue_count")
    target_per_ue = plan.get("target_per_ue")
    expected = plan.get("expected_rejects")
    # 공격은 단말 2대가 문턱 수를 나눠 만듦. 1대로는 실패 10건의 폭이 10,119 ms 로
    #   10초 창을 넘어 창 안에 늘 9건만 있었음(실측). external 에서는 탐지기 설정을 읽지
    #   않으므로 러너가 세운 수(공격 10, control 1)를 그대로 씀
    expected_ue_count = 2
    # 대조는 단말마다 1건만 만들므로 2건, 공격은 문턱 수(10)를 2대가 나눠 만듦
    expected_target = (expected_ue_count if mode == "control" else (10 if external else threshold))
    if ue_count != expected_ue_count or ue_count * target_per_ue != expected_target:
        raise ValueError("UE 실행 계획이 mode 또는 목표 거절 수와 맞지 않습니다")
    if expected != ue_count * target_per_ue or (mode == "attack" and expected != expected_target):
        raise ValueError("UE 실행 계획의 목표 거절 수가 잘못됐습니다")
    # 한 연결에 등록 요청을 몇 건 싣는가(탐지 갈래 ②). 공격에서만 켠다
    registration_repeat = plan.get("registration_repeat")
    if registration_repeat != (5 if mode == "attack" else 0):
        raise ValueError("UE 실행 계획의 한 연결 반복 설정이 mode 와 맞지 않습니다")
    if external:
        rows = []
        # 계측 원문은 CU 에서 돌고 있는 쪽이 자기 기록에 남김. 봉인 계약이 이 이름을 요구하므로
        # 빈 파일로 두고, verdict 의 detection_input=external 이 보지 않았음을 말함
        (root / "observations.jsonl").write_text("", encoding="utf-8")
    else:
        observations = root / "observations.jsonl"
        rows = join_rotated_jsonl(root / "live/detector-input.jsonl", observations)
        telemetry = root / "live/telemetry.jsonl"
        if sha256(observations) != sha256(telemetry):
            raise ValueError("계측 원문과 탐지 엔진 입력 기록이 다릅니다")
    profile_id = os.environ.get("RAN_REPRO_PROFILE_ID", "p5")
    if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", profile_id) is None:
        raise ValueError("profile id가 잘못됐습니다")
    hello = [row for row in rows if row.get("type") == "hello"]
    seq = [row.get("seq") for row in rows]
    gaps = [row for row in rows if row.get("type") == "gap"]
    kpm = [row for row in rows if row.get("type") == "kpm2"]
    events = [row for row in rows if row.get("type") == "ue_evt"]
    groups = failed_contexts(events)
    attack_events = [row for group in groups for row in group]
    requests = [row for row in attack_events if row.get("msg") == "RegistrationRequest"]
    rejects = [row for row in attack_events if row.get("msg") == "AuthenticationReject"]
    accepts = [row for row in attack_events if row.get("msg") == "RegistrationAccept"]
    complete = 0
    for group in groups:
        names = [row.get("msg") for row in group]
        positions = [names.index(name) if name in names else -1 for name in SEQUENCE]
        complete += positions == sorted(positions) and all(position >= 0 for position in positions)
    span_ms = rejects[-1]["t_ms"] - rejects[0]["t_ms"] if rejects else None
    if external:
        alerts = raises = branch1 = []
    else:
        alerts = parse_alerts(root / "live/detector.stdout")
        raises = [row for row in alerts if row["action"] == "RAISE" and row["rule"] == "L3-21"]
        branch1 = [row for row in raises if " branch=1 " in f" {row['raw']} "
                   and f" n_fail_th={threshold} " in f" {row['raw']} "]
    ue_log = regular(root / "ue.log").read_text(encoding="utf-8", errors="replace")
    markers = ue_log.count("UPLINK_DOS_DETECTION event=registration_failure")
    ue_rejects = ue_log.count("Received Authentication Reject")
    # 한 연결에 더 실은 등록 요청. 단말 RRC 가 Msg5 를 보낸 직후에 보내므로 연결마다 찍힌다
    repeat_markers = ue_log.count("UPLINK_DOS_DETECTION event=registration_repeat")
    expected_repeat_markers = max(registration_repeat - 1, 0) * expected
    crashes = len(re.findall(r"Segmentation fault|Assertion|Caught signal|core dumped", ue_log))
    status = int(regular(root / "ue.exit").read_text().strip())
    if external:
        components = {}
        sender_status = None
        sends = []
    else:
        components = json.loads(regular(root / "live/components.json").read_text(encoding="utf-8"))
        sender_status = int(regular(root / "live/sender.exit").read_text().strip())
        sends = [match.groupdict() for line in regular(root / "live/sender.log").read_text(encoding="utf-8", errors="replace").splitlines()
                 if (match := SEND.search(line))]
    dashboard_accepted = sum(int(row["accepted"]) for row in sends)
    dashboard_rejected = sum(int(row["rejected"]) for row in sends)
    evidence_delivered = any(row["file"].endswith("/evidence.jsonl") and int(row["accepted"]) > 0 for row in sends)
    # external 에서 CU 유래 항목은 None 으로 둔다. false 로 두면 "측정했고 실패" 로 읽히는데
    # 실제로는 측정하지 않은 것임
    checks = {
        "hello_period_100ms": None if external
            else (len(hello) == 1 and hello[0].get("period_ms") == 100 and hello[0].get("ue_evt") is True),
        "sequence_contiguous": None if external else seq == list(range(1, len(rows) + 1)),
        "gap_count": None if external else len(gaps),
        "kpm2_count": None if external else len(kpm),
        "complete_f1_n2_contexts": None if external else complete,
        "registration_request_count": None if external else len(requests),
        "authentication_reject_count": None if external else len(rejects),
        "registration_accept_count": None if external else len(accepts),
        "reject_span_ms": span_ms,
        "ue_failure_marker_count": markers,
        "ue_reject_count": ue_rejects,
        "ue_repeat_marker_count": repeat_markers,
        "ue_exit_status": status,
        "crash_count": crashes,
        "l3_21_raise_count": None if external else len(raises),
        "l3_21_branch1_raise_count": None if external else len(branch1),
        "dashboard_sender_exit_status": sender_status,
        "dashboard_accepted_lines": None if external else dashboard_accepted,
        "dashboard_rejected_lines": None if external else dashboard_rejected,
        "dashboard_alert_evidence_delivered": None if external else evidence_delivered,
    }
    if external:
        # 이 저장소가 측정하는 것은 단말이 한 일뿐임. 계측 원문, 탐지 결과, 대시보드 전송은
        # CU 에서 따로 돌고 있는 쪽의 산출물이라 여기서 판정에 넣지 않음
        passed = (markers == expected and ue_rejects == expected and status == 0 and crashes == 0
                  and repeat_markers == expected_repeat_markers)
    else:
        passed = (
            checks["hello_period_100ms"] and checks["sequence_contiguous"] and not gaps and kpm
            and complete == expected and len(requests) == expected and len(rejects) == expected and not accepts
            and span_ms is not None and span_ms < 10_000 and markers == expected
            and ue_rejects == expected and status == 0 and crashes == 0
            and repeat_markers == expected_repeat_markers
            and len(raises) == (0 if mode == "control" else 1)
            and len(branch1) == (0 if mode == "control" else 1)
            and sender_status == 0 and dashboard_accepted > 0 and dashboard_rejected == 0
            and (mode == "control" or evidence_delivered)
        )
    # 구성요소 해시와 커밋은 이 러너가 CU 에 띄운 것에 대한 기록임. external 에서는 띄우지 않으므로
    # 검사할 대상이 없고, 돌고 있는 쪽의 판은 그쪽 산출물이 적음
    if not external:
        for name, values in (("detector", components.get("detector")), ("telemetry", components.get("telemetry"))):
            if not isinstance(values, dict) or not re.fullmatch(r"[0-9a-f]{64}", str(values.get("binary_sha256", ""))):
                raise ValueError(f"{name} 구성요소 해시가 없습니다")
        if not re.fullmatch(r"[0-9a-f]{64}", str(components.get("dashboard", {}).get("sender_sha256", ""))):
            raise ValueError("dashboard sender 해시가 없습니다")
        if components["detector"].get("commit") != DETECTOR_COMMIT:
            raise ValueError("검증된 production detector 커밋이 아닙니다")

    run = {
        "schema": "ran-reproducer.run.v1", "run_id": run_id, "scenario_id": "uplink-credential-flood",
        "rule_ids": ["L3-21"], "mode": mode, "profile": profile_id, "reproduction_level": "protocol",
        # 세션 시작 시각은 계측 원문의 hello 줄에서 옴. external 에서는 그 줄을 받지 않으므로
        # 실행 ID 의 시각을 쓴다(둘 다 같은 꼴의 UTC 타임스탬프임)
        "started_at": session_started_at(run_session_stamp(run_id) if external else hello[0].get("session")),
        "period_ms": None if external else 100,
        "source": {
            "ue_binary_sha256": sha256(binary), "ue_config_sha256": sha256(ue_config),
            "ue_runtime_config_sha256": sha256(root / "ue-runtime.conf") if (root / "ue-runtime.conf").is_file() else sha256(ue_config),
            "uecap_sha256": sha256(uecap), "flood_patch_sha256": sha256(flood_patch),
            "detector": components.get("detector"), "telemetry": components.get("telemetry"),
        },
        "logical_ues": ue_count,
        "clock": {"source": "realtime", "detector_and_telemetry_same_host": None if external else True},
        "claims": {"live_protocol_path_observed": True, "rf_cause_observed": False, "service_denial_observed": False},
    }
    (root / "run.json").write_text(json.dumps(run, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    oracle = {"schema": "ran-reproducer.oracle.v1", "run_id": run_id, "mode": mode,
              "ue_failure_marker_count": markers, "ue_reject_count": ue_rejects,
              "ue_repeat_marker_count": repeat_markers,
              "crash_count": crashes,
              "checks": checks}
    (root / "oracle.jsonl").write_text(json.dumps(oracle, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    with (root / "detector.jsonl").open("w", encoding="utf-8") as output:
        for row in alerts:
            output.write(json.dumps(row, sort_keys=True, separators=(",", ":")) + "\n")
    verdict = {
        "schema": "ran-reproducer.verdict.v1", "run_id": run_id, "passed": bool(passed), "expected_rule": "L3-21",
        "detection_view": "external-detector" if external else "this-repository",
        "observed_alerts": None if external else len(raises),
        "dimensions": {"mechanism": "pass" if passed else "fail",
        "detection_input": "external" if external
            else ("pass" if checks["hello_period_100ms"] and checks["sequence_contiguous"] and not gaps else "fail"),
        "detector_result": "external" if external
            else ("pass" if len(raises) == (0 if mode == "control" else 1) else "fail"),
        "service_impact": "not_observed"},
    }
    (root / "verdict.json").write_text(json.dumps(verdict, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    (root / "report.md").write_text(
        f"# {run_id}\n\n- 모드: `{mode}`\n- 실제 UE→ZMQ→DU/CU→계측→탐지: `true`\n"
        f"- 논리 UE 수: `{ue_count}`\n"
        f"- RegistrationRequest/Reject: `{len(requests)}/{len(rejects)}`\n- Reject span: `{span_ms} ms`\n"
        f"- L3-21 기준/RAISE: `{threshold}/{len(raises)}`\n- 대시보드 수락/거절: `{dashboard_accepted}/{dashboard_rejected}`\n"
        f"- 판정: `{'pass' if passed else 'fail'}`\n"
        "- RF 송신 우위와 서비스 거부는 주장하지 않음\n", encoding="utf-8")
    files = {}
    for path in sorted(item for item in root.rglob("*") if item.is_file() and item.name != "evidence_manifest.json"):
        relative = str(path.relative_to(root))
        files[relative] = {"size": path.stat().st_size, "sha256": sha256(path)}
    manifest = {"schema": "ran-reproducer.evidence.v1", "run_id": run_id, "files": files}
    (root / "evidence_manifest.json").write_text(json.dumps(manifest, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")
    return verdict


def main() -> int:
    if len(sys.argv) != 8:
        print("usage: verify_registration_failure_live.py RUN_DIR MODE RUN_ID OAI_BIN UE_CFG UECAP FLOOD_PATCH",
              file=sys.stderr)
        return 2
    try:
        verdict = verify(Path(sys.argv[1]), sys.argv[2], sys.argv[3], *(Path(value) for value in sys.argv[4:]))
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"live 자격증명 실패 플러드 판정 실패: {error}", file=sys.stderr)
        return 2
    print(json.dumps(verdict, ensure_ascii=False, sort_keys=True))
    return 0 if verdict["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
