#!/usr/bin/env python3
"""matched 3세트(control 3회, emulation 3회)를 판정한다."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def load_verdict(path: Path) -> dict:
    if path.is_symlink() or not path.is_file():
        raise ValueError(f"판정 파일이 없습니다: {path}")
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict) or value.get("schema") != "uplink-imsi.verdict.v1":
        raise ValueError(f"판정 스키마가 잘못됐습니다: {path}")
    return value


def verify(run_root: Path, campaign: str) -> dict:
    sets = []
    for index in (1, 2, 3):
        control = load_verdict(run_root / f"{campaign}-control-{index}" / "verdict.json")
        emulation = load_verdict(run_root / f"{campaign}-emulation-{index}" / "verdict.json")
        if control.get("mode") != "control" or emulation.get("mode") != "emulation":
            raise ValueError(f"{index}세트의 mode가 잘못됐습니다")
        sets.append({
            "set": index,
            "control_passed": control.get("passed") is True,
            "control_healthy": control.get("control_healthy") is True,
            "emulation_passed": emulation.get("passed") is True,
            "identity_request_observed": emulation.get("identity_request_observed") is True,
            "control_identity_request_count": control["checks"]["identity_request_count"],
            "emulation_identity_request_count": emulation["checks"]["identity_request_count"],
        })
    # control 에서 0건, emulation 에서 ue_count 건이어야 두 경로가 갈린 것이다
    separated = all(row["control_identity_request_count"] == 0 and row["emulation_identity_request_count"] > 0 for row in sets)
    passed = separated and all(row["control_passed"] and row["emulation_passed"] for row in sets)
    return {"schema": "uplink-imsi.campaign.v1", "campaign": campaign, "passed": passed, "control_and_emulation_separated": separated, "sets": sets}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("run_root", type=Path)
    parser.add_argument("campaign")
    args = parser.parse_args()
    try:
        verdict = verify(args.run_root.resolve(), args.campaign)
    except (OSError, ValueError, KeyError, json.JSONDecodeError) as error:
        print(f"uplink-imsi 캠페인 판정 실패: {error}", file=sys.stderr)
        return 2
    print(json.dumps(verdict, ensure_ascii=False, indent=2, sort_keys=True))
    return 0 if verdict["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
