import hashlib
import json
import tempfile
import unittest
from pathlib import Path

from analysis.verify_run import verify, write_manifest

UE_COUNT = 5
IDENTITY_REQUEST = "Received IDENTITY REQUEST for identity type: FGS_MOBILE_IDENTITY_SUCI"
EXPOSED = "UPLINK_ID_EXPOSURE 등록 요청"
FORGED_FIRST = "UPLINK_ID_EXPOSURE 첫 등록에 가짜"
GUTI = "5G-GUTI: AMF pointer"
MODULE = Path(__file__).resolve().parents[1]


def make_run(root: Path, mode: str, identity_requests: int | None = None, wire_requests: int | None = None) -> None:
    enabled = mode == "emulation"
    if identity_requests is None:
        identity_requests = UE_COUNT if enabled else 0
    if wire_requests is None:
        wire_requests = identity_requests
    pcap = b"pcap" * 10
    (root / "f1.pcap").write_bytes(pcap)
    run = {
        "schema": "uplink-imsi.run.v1", "run_id": "r1", "mode": mode,
        "registration_identifier_mismatch_emulated": enabled,
        "mitm_relay_observed": False, "radio_overshadowing_observed": False,
        "suci_concealment_scheme": "null-scheme-testbed", "ue_count": UE_COUNT,
        "f1_pcap_sha256": hashlib.sha256(pcap).hexdigest(),
        "source_commit": "1" * 40, "ue_patch_sha256": "2" * 64, "ue_binary_sha256": "3" * 64,
        "gnb_config_sha256": "4" * 64, "core_config_sha256": "5" * 64, "ue_config_sha256": "6" * 64,
    }
    (root / "run.json").write_text(json.dumps(run))
    (root / "process.json").write_text(json.dumps({"schema": "uplink-imsi.process.v1", "crash_count": 0, "forced_kill_count": 0}))
    (root / "service.json").write_text(json.dumps({"schema": "uplink-imsi.service.v1", "registration_ok": True, "pdu_session_ok": True, "ping_ok": True}))
    exposed = identity_requests if enabled else 0
    (root / "oracle.json").write_text(json.dumps({
        "schema": "uplink-imsi.oracle.v1", "first_registration_count": UE_COUNT,
        "reregistration_count": UE_COUNT, "identity_request_count": identity_requests,
        "exposed_marker_count": exposed}))
    lines = [f"{GUTI} 1"] * (UE_COUNT * 2) + [IDENTITY_REQUEST] * identity_requests + [f"[NAS] {EXPOSED} 0x1 -> 0x2"] * exposed
    (root / "ue.log").write_text("\n".join(lines) + "\n")
    (root / "cu.log").write_text("cu\n")
    rows = ["frame\ttime_epoch\tsrc\tdst\tmessage_type\tsecurity_header"]
    for index in range(UE_COUNT):
        rows.append(f"{index + 1}\t1\t10.0.0.1\t10.0.0.2\t0x41\t1")
    for index in range(wire_requests):
        rows.append(f"{index + 100}\t2\t10.0.0.2\t10.0.0.1\t0x5b\t0")
        rows.append(f"{index + 200}\t3\t10.0.0.1\t10.0.0.2\t0x5c\t0")
    (root / "nas.tsv").write_text("\n".join(rows) + "\n")


class VerifyRunTest(unittest.TestCase):
    def test_control_passes_without_identity_request(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "control")
            verdict = verify(root)
            self.assertTrue(verdict["passed"])
            self.assertTrue(verdict["control_healthy"])
            self.assertFalse(verdict["identity_request_observed"])

    def test_control_passes_when_reregistration_never_reaches_network(self):
        # 망이 등록 직후 단말을 해제하는 배치에서는 재등록이 망에 닿지 않음(실측 2026-11-30,
        #   대기를 150초로 늘려도 0건). 재등록 수를 control 관문에 넣으면 만족시킬 방법이 없음
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "control")
            oracle = json.loads((root / "oracle.json").read_text())
            oracle["reregistration_count"] = 0
            oracle["first_registration_count"] = UE_COUNT * 2
            (root / "oracle.json").write_text(json.dumps(oracle))
            verdict = verify(root)
            self.assertTrue(verdict["passed"])
            self.assertTrue(verdict["control_healthy"])

    def test_emulation_passes_with_five_identity_requests(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "emulation")
            verdict = verify(root)
            self.assertTrue(verdict["passed"])
            self.assertTrue(verdict["identity_request_observed"])
            self.assertEqual(verdict["checks"]["wire_identity_request_count"], UE_COUNT)

    def test_emulation_passes_when_forged_on_first_registration_only(self):
        """재등록이 0건이어도 첫 등록에 가짜를 실었으면 성립한다.

        망이 등록 직후 단말을 해제하는 배치에서는 재등록이 일어나지 않음. 성립 조건에
        재등록을 넣으면 그 배치에서 기전이 동작하는데도 실패로 적힌다."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            make_run(root, "emulation")
            oracle = json.loads((root / "oracle.json").read_text())
            oracle["reregistration_count"] = 0
            oracle["first_registration_count"] = UE_COUNT * 2
            (root / "oracle.json").write_text(json.dumps(oracle))
            log = (root / "ue.log").read_text().replace(EXPOSED, FORGED_FIRST)
            (root / "ue.log").write_text(log)
            verdict = verify(root)
            self.assertTrue(verdict["passed"])
            self.assertTrue(verdict["identity_request_observed"])

    def test_emulation_fails_below_rule_threshold(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "emulation", identity_requests=UE_COUNT - 1)
            verdict = verify(root)
            self.assertFalse(verdict["passed"])

    def test_emulation_fails_when_wire_disagrees_with_ue_log(self):
        # 단말 로그만 5건이고 와이어가 비면 망이 실제로 요구했다고 볼 수 없다
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "emulation", wire_requests=0)
            verdict = verify(root)
            self.assertFalse(verdict["passed"])

    def test_control_fails_when_identity_request_appears(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "control", identity_requests=UE_COUNT)
            verdict = verify(root)
            self.assertFalse(verdict["passed"])

    def test_clean_build_applies_the_sdap_guard_after_the_ue_patch(self):
        # 재등록으로 ue_id 가 바뀌면 PDU 세션 수락 처리가 옛 ue_id 의 SDAP 엔티티를 찾지 못해
        # DevAssert 로 단말이 끝남. 관문 패치를 스택에서 빼면 재등록 구간에서 실행이 죽음
        # (실측 2026-11-29: nr_sdap_entity.c:865 set_qfi, 그 다음 nr_sdap.c:298 start_sdap_tun_ue)
        source = (MODULE / "bin/uplink-imsi-build").read_text()
        expected = [
            "ru-sharing-w38.patch",
            "normal-multi-ru.patch",
            "same-cell-ra-gate-w38.patch",
            "normal-reconnect-w38.patch",
            "uplink-imsi-ue-w38.patch",
            "uplink-imsi-ue-w38-sdap-guard.patch",
        ]
        positions = [source.index(name) for name in expected]
        self.assertEqual(positions, sorted(positions))
        guard = (MODULE / "patch/uplink-imsi-ue-w38-sdap-guard.patch").read_text()
        self.assertIn("skipping QFI update", guard)
        self.assertIn("skipping UE TUN attach", guard)

    def test_manifest_lists_every_sealed_file(self):
        with tempfile.TemporaryDirectory() as name:
            root = Path(name)
            make_run(root, "emulation")
            (root / "verdict.json").write_text(json.dumps(verify(root)))
            write_manifest(root)
            files = json.loads((root / "evidence_manifest.json").read_text())["files"]
            self.assertEqual(set(files), {"run.json", "ue.log", "cu.log", "f1.pcap", "nas.tsv", "oracle.json", "service.json", "process.json", "verdict.json"})


if __name__ == "__main__":
    unittest.main()
