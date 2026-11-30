#!/usr/bin/env python3
"""단일 control 또는 상향 식별자 노출 실행을 판정하고 증거를 봉인한다."""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
from pathlib import Path


IDENTITY_REQUEST = "Received IDENTITY REQUEST for identity type: FGS_MOBILE_IDENTITY_SUCI"
EXPOSED = "UPLINK_ID_EXPOSURE 등록 요청"
FORGED_FIRST = "UPLINK_ID_EXPOSURE 첫 등록에 가짜"
GUTI = "5G-GUTI: AMF pointer"
# TS 24.501 표 9.7.1 의 5GMM 메시지 종류. 와이어에서 식별 절차를 세는 데 쓴다
REGISTRATION_REQUEST = 0x41
MM_IDENTITY_REQUEST = 0x5B
MM_IDENTITY_RESPONSE = 0x5C


def regular(path: Path) -> Path:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"필수 일반 파일이 아닙니다: {path.name}")
    return path


def load_object(path: Path) -> dict:
    value = json.loads(regular(path).read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"JSON 객체가 아닙니다: {path.name}")
    return value


def sha256(path: Path) -> str:
    return hashlib.sha256(regular(path).read_bytes()).hexdigest()


def load_nas_rows(path: Path) -> list[dict]:
    """와이어에서 본 5GMM 메시지. 단말 로그와 독립된 둘째 오라클이다."""
    lines = regular(path).read_text(encoding="utf-8", errors="replace").splitlines()
    if not lines or lines[0].split("\t")[0] != "frame":
        raise ValueError("NAS 표의 머리글이 없습니다")
    rows = []
    for line in lines[1:]:
        if not line.strip():
            continue
        fields = line.split("\t")
        if len(fields) < 5:
            raise ValueError("NAS 표의 칸 수가 모자랍니다")
        # tshark 는 한 프레임에 메시지가 여럿이면 쉼표로 이어 적는다
        for token in fields[4].split(","):
            token = token.strip()
            if not token:
                continue
            rows.append({"frame": fields[0], "message_type": int(token, 0)})
    return rows


def verify(run_dir: Path) -> dict:
    if run_dir.is_symlink() or not run_dir.is_dir():
        raise ValueError("실행 디렉터리가 없거나 심볼릭 링크입니다")
    run = load_object(run_dir / "run.json")
    process = load_object(run_dir / "process.json")
    service = load_object(run_dir / "service.json")
    oracle = load_object(run_dir / "oracle.json")
    nas_rows = load_nas_rows(run_dir / "nas.tsv")
    ue_log = regular(run_dir / "ue.log").read_text(encoding="utf-8", errors="replace")
    pcap = regular(run_dir / "f1.pcap")

    mode = run.get("mode")
    enabled = mode == "emulation"
    if run.get("schema") != "uplink-imsi.run.v1" or mode not in {"control", "emulation"}:
        raise ValueError("run 스키마 또는 mode가 잘못됐습니다")
    limits = {
        "registration_identifier_mismatch_emulated": enabled,
        "mitm_relay_observed": False,
        "radio_overshadowing_observed": False,
    }
    if any(run.get(key) is not value for key, value in limits.items()):
        raise ValueError("에뮬레이션 주장 경계가 잘못됐습니다")
    if run.get("suci_concealment_scheme") != "null-scheme-testbed":
        raise ValueError("SUCI 은닉 방식 표기가 잘못됐습니다")
    if process.get("schema") != "uplink-imsi.process.v1":
        raise ValueError("process 스키마가 잘못됐습니다")
    if service.get("schema") != "uplink-imsi.service.v1":
        raise ValueError("service 스키마가 잘못됐습니다")
    if oracle.get("schema") != "uplink-imsi.oracle.v1":
        raise ValueError("oracle 스키마가 잘못됐습니다")
    service_values = [service.get(key) for key in ("registration_ok", "pdu_session_ok", "ping_ok")]
    if any(type(value) is not bool for value in service_values):
        raise ValueError("서비스 판정은 boolean이어야 합니다")

    ue_count = run.get("ue_count")
    if type(ue_count) is not int or not 1 <= ue_count <= 10:
        raise ValueError("단말 수가 잘못됐습니다")

    identity_requests = ue_log.count(IDENTITY_REQUEST)
    exposed_markers = ue_log.count(EXPOSED) + ue_log.count(FORGED_FIRST)
    guti_lines = ue_log.count(GUTI)
    if oracle.get("identity_request_count") != identity_requests or oracle.get("exposed_marker_count") != exposed_markers:
        raise ValueError("UE oracle와 원문 로그가 다릅니다")
    if oracle.get("first_registration_count", 0) + oracle.get("reregistration_count", 0) != guti_lines:
        raise ValueError("등록 수 합이 원문 로그와 다릅니다")

    # 와이어 대조는 tshark 가 있는 호스트에서만 함. 없으면 run.json 이 미측정이라고 적고,
    #   그때 0건을 "와이어에 없었다" 로 읽으면 안 됨 - 세지 못한 것과 없는 것은 다른 뜻임
    wire_measured = run.get("wire_evidence", "measured") == "measured"
    wire_requests = sum(1 for row in nas_rows if row["message_type"] == MM_IDENTITY_REQUEST)
    wire_responses = sum(1 for row in nas_rows if row["message_type"] == MM_IDENTITY_RESPONSE)
    wire_registrations = sum(1 for row in nas_rows if row["message_type"] == REGISTRATION_REQUEST)
    if not wire_measured and nas_rows:
        raise ValueError("미측정이라고 적혔는데 NAS 표에 줄이 있습니다")
    pcap_ok = pcap.stat().st_size > 24 and run.get("f1_pcap_sha256") == sha256(pcap)
    crash_free = process.get("crash_count") == 0 and process.get("forced_kill_count") == 0

    if mode == "control":
        # 재등록 수는 관문이 아니라 관측으로만 적는다. 망이 등록 직후 단말을 해제하는
        #   배치에서는 재등록이 망에 닿지 않아(실측 2026-11-30, 150초로 늘려도 0) 이 조건을
        #   요구하면 control 을 만족시킬 방법이 없어진다
        control_healthy = (identity_requests == 0 and exposed_markers == 0
                           and (wire_requests == 0 if wire_measured else True)) and all(service_values)
        mechanism = False
        passed = control_healthy and pcap_ok and crash_free
    else:
        control_healthy = False
        # 단말 로그와 와이어가 둘 다 ue_count 건을 보여야 성립으로 본다
        wire_ok = (wire_requests >= ue_count and wire_responses >= ue_count) if wire_measured else True
        # 재등록은 성립 조건이 아님. 가짜 5G-GUTI 는 첫 등록에도 실리고, 망이 등록 직후
        #   단말을 해제하는 배치에서는 재등록이 아예 일어나지 않음
        mechanism = (identity_requests >= ue_count and exposed_markers >= ue_count and wire_ok)
        passed = mechanism and pcap_ok and crash_free

    return {
        "schema": "uplink-imsi.verdict.v1",
        "run_id": run.get("run_id"),
        "mode": mode,
        "passed": passed,
        "control_healthy": control_healthy,
        "identity_request_observed": enabled and mechanism,
        "suci_in_cleartext_observed": enabled and mechanism,
        "mitm_relay_observed": False,
        "radio_overshadowing_observed": False,
        "imsi_recovered_by_attacker": False,
        "checks": {
            "ue_count": ue_count,
            "first_registration_count": oracle.get("first_registration_count"),
            "reregistration_count": oracle.get("reregistration_count"),
            "identity_request_count": identity_requests,
            "exposed_marker_count": exposed_markers,
            # 세지 못했으면 수를 적지 않음. 0 을 적으면 "와이어에 없었다" 로 읽힘
            "wire_cross_check": "measured" if wire_measured else "unmeasured",
            "wire_registration_request_count": wire_registrations if wire_measured else None,
            "wire_identity_request_count": wire_requests if wire_measured else None,
            "wire_identity_response_count": wire_responses if wire_measured else None,
            "f1_pcap_nonempty_and_matched": pcap_ok,
            "crash_free": crash_free,
            "registration_ok": service_values[0],
            "pdu_session_ok": service_values[1],
            "ping_ok": service_values[2],
        },
    }


def write_manifest(run_dir: Path) -> None:
    output = run_dir / "evidence_manifest.json"
    if output.exists() or output.is_symlink():
        raise ValueError("기존 evidence manifest는 덮어쓰지 않습니다")
    names = ("run.json", "ue.log", "cu.log", "f1.pcap", "nas.tsv", "oracle.json", "service.json", "process.json", "verdict.json")
    files = {name: {"size": regular(run_dir / name).stat().st_size, "sha256": sha256(run_dir / name)} for name in names}
    output.write_text(json.dumps({"schema": "uplink-imsi.evidence.v1", "files": files}, sort_keys=True, separators=(",", ":")) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("run_dir", type=Path)
    args = parser.parse_args()
    try:
        root = args.run_dir.resolve()
        verdict = verify(root)
        output = root / "verdict.json"
        if output.exists() or output.is_symlink():
            raise ValueError("기존 verdict는 덮어쓰지 않습니다")
        output.write_text(json.dumps(verdict, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        write_manifest(root)
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"uplink-imsi 판정 실패: {error}", file=sys.stderr)
        return 2
    print(json.dumps(verdict, ensure_ascii=False, sort_keys=True))
    return 0 if verdict["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
