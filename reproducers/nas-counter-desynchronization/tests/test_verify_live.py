import importlib.util
import unittest
from pathlib import Path


MODULE = Path(__file__).parents[1] / "analysis" / "verify_live.py"
SPEC = importlib.util.spec_from_file_location("verify_live", MODULE)
verify_live = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(verify_live)


class ExternalEvidenceTest(unittest.TestCase):
    def test_session_stamp_is_found_by_shape_not_position(self):
        # 화면 UI 는 같은 초의 겹침을 막으려고 run id 끝에 난수 네 자리를 붙임. 마지막 토막을
        # 시각으로 읽으면 그 난수가 잡혀 external 판정이 통째로 실패함
        self.assertEqual(
            verify_live.run_session_stamp("sc-l3-06-emulation-20261129T205103Z-24ad"),
            "20261129T205103Z",
        )
        self.assertEqual(
            verify_live.run_session_stamp("sc-l3-06-emulation-20261129T205103Z"),
            "20261129T205103Z",
        )
        self.assertEqual(verify_live.run_session_stamp("sc-no-stamp"), "sc-no-stamp")
        with self.assertRaises(ValueError):
            verify_live.session_started_at(verify_live.run_session_stamp("sc-no-stamp"))

    def test_cu_derived_checks_are_none_in_external_mode(self):
        # external 은 CU 에서 이미 돌고 있는 계측기와 탐지기가 판정을 냄. CU 유래 항목을
        # false 로 두면 "측정했고 실패" 로 읽히므로 None 이어야 하고, 판정식에서도 빠져야 함
        source = MODULE.read_text(encoding="utf-8")
        self.assertIn('external = os.environ.get("CU_EVIDENCE", "cu-remote") == "external"', source)
        for name in ("hello_period_100ms", "gap_count", "kpm2_count", "l3_06_raise_count",
                     "dashboard_accepted_lines", "dashboard_rejected_lines"):
            self.assertRegex(source, rf'"{name}": None if external')
        self.assertIn("passed = mechanism_ok and process_ok and control_service_ok", source)
        # 단말 쪽 판정도 CU 유래 행을 보면 안 됨. rows 는 external 에서 비므로 그 자리를 보면
        # "측정했고 0건" 으로 읽혀 멀쩡한 실행이 실패로 떨어짐(실측 2026-11-29)
        self.assertIn("mechanism_ok = (reject_markers == expected", source)
        self.assertIn('"detection_view": "external-detector" if external', source)


class UnsolicitedRejectTest(unittest.TestCase):
    def test_live_result_uses_selected_profile_and_reseals_public_output(self):
        source = MODULE.read_text()
        runner = (MODULE.parents[1] / "bin" / "nas-counter-desync-run").read_text()
        self.assertIn('os.environ.get("RAN_REPRO_PROFILE_ID", "p5")', source)
        self.assertNotIn('"profile": "p5"', source)
        self.assertIn('tools/reproctl.py" seal "$FINAL" "$RUN_ID"', runner)
        self.assertNotIn('report.md evidence_manifest.json', runner)

    def test_reject_without_prior_command_is_counted(self):
        events = [
            {"t_ms": 10, "cell_id": 1, "du_ue_id": 2, "cu_ue_id": 3, "crnti": 4,
             "msg": "AuthenticationRequest"},
            {"t_ms": 20, "cell_id": 1, "du_ue_id": 2, "cu_ue_id": 3, "crnti": 4,
             "msg": "SecurityModeReject"},
        ]
        self.assertEqual(verify_live.unsolicited_rejects(events), [events[1]])

    def test_reject_after_command_is_not_counted(self):
        events = [
            {"t_ms": 10, "cell_id": 1, "du_ue_id": 2, "cu_ue_id": 3, "crnti": 4,
             "msg": "SecurityModeCommand"},
            {"t_ms": 20, "cell_id": 1, "du_ue_id": 2, "cu_ue_id": 3, "crnti": 4,
             "msg": "SecurityModeReject"},
        ]
        self.assertEqual(verify_live.unsolicited_rejects(events), [])


if __name__ == "__main__":
    unittest.main()
