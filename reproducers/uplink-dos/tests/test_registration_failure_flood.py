import hashlib
import json
import tempfile
import unittest
from pathlib import Path

from analysis.generate_l3_21_replay import generate
from analysis.verify_registration_failure_live import (
    failed_contexts,
    join_rotated_jsonl,
    run_session_stamp,
    session_started_at,
)
from analysis.verify_registration_failure_run import verify

MODULE_ROOT = Path(__file__).resolve().parents[1]


class RegistrationFailureFloodTest(unittest.TestCase):
    def test_same_cell_ra_gate_is_built_and_passed_fail_closed(self):
        build = (MODULE_ROOT / "bin/uplink-build").read_text()
        runner = (MODULE_ROOT / "bin/uplink-credential-flood-run").read_text()

        self.assertIn("workloads/normal-ue/patch/same-cell-ra-gate-w38.patch", build)
        self.assertLess(
            build.index('git -C "$OAI" apply "$FLOOD_PATCH"'),
            build.index('git -C "$OAI" apply --check "$SAME_CELL_GATE_PATCH"'),
        )
        self.assertIn("grep -Faq 'OAI_SAME_CELL_GATE_FILE' \"$BIN\"", build)

        self.assertIn('SAME_CELL_UE_GATE_FILE=${SAME_CELL_UE_GATE_FILE:-}', runner)
        self.assertIn('[[ $SAME_CELL_UE_GATE_FILE == /* ]]', runner)
        self.assertIn('[[ -f $SAME_CELL_UE_GATE_FILE && ! -L $SAME_CELL_UE_GATE_FILE ]]', runner)
        self.assertIn("grep -Faq 'OAI_SAME_CELL_GATE_FILE' \"$OAI_BIN\"", runner)
        self.assertIn('OAI_SAME_CELL_GATE_FILE="$SAME_CELL_UE_GATE_FILE"', runner)
        self.assertIn('tools/reproctl.py" seal "$FINAL" "$RUN_ID"', runner)
        self.assertNotIn('report.md evidence_manifest.json', runner)

    def test_live_session_start_is_normalized(self):
        self.assertEqual(session_started_at("20261116T030405Z"), "2026-11-16T03:04:05Z")
        with self.assertRaises(ValueError):
            session_started_at("2026-11-16T03:04:05Z")

    def test_live_session_stamp_is_found_by_shape_not_position(self):
        # 화면 UI 는 같은 초의 겹침을 막으려고 run id 끝에 난수 네 자리를 붙임. 자리로 세면
        # 그 난수가 시각으로 읽혀 외부 판정 경로가 통째로 실패함(실측 2026-11-29)
        self.assertEqual(
            run_session_stamp("sc-uplink-credential-flood-attack-20261129T202638Z-7a82"),
            "20261129T202638Z",
        )
        # ctl.sh 기본값은 시각으로 끝남
        self.assertEqual(
            run_session_stamp("sc-uplink-credential-flood-attack-20261129T202638Z"),
            "20261129T202638Z",
        )
        # 함수만 시험하면 호출 자리가 옛 꼴로 돌아가도 이 시험은 통과함(실측: 되돌린 사본이 0 FAIL).
        # 그래서 외부 판정이 이 함수를 실제로 지나는지 소스에서 같이 본다
        source = (MODULE_ROOT / "analysis/verify_registration_failure_live.py").read_text(encoding="utf-8")
        self.assertIn("session_started_at(run_session_stamp(run_id) if external", source)
        self.assertNotIn('run_id.rsplit("-", 1)', source)
        # 시각이 없으면 run id 를 그대로 돌려 session_started_at 가 거부함
        self.assertEqual(run_session_stamp("sc-no-stamp"), "sc-no-stamp")
        with self.assertRaises(ValueError):
            session_started_at(run_session_stamp("sc-no-stamp"))

    def test_live_input_rotation_is_joined_in_order(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            current = root / "detector-input.jsonl"
            (root / "detector-input.jsonl.20261118-180000").write_text('{"seq":1}\n')
            current.write_text('{"seq":2}\n')
            rows = join_rotated_jsonl(current, root / "observations.jsonl")
        self.assertEqual([row["seq"] for row in rows], [1, 2])

    def test_live_result_uses_the_selected_profile(self):
        source = (MODULE_ROOT / "analysis/verify_registration_failure_live.py").read_text()
        self.assertIn('os.environ.get("RAN_REPRO_PROFILE_ID", "p5")', source)
        self.assertNotIn('"profile": "p5"', source)

    def make_run(self, root: Path, mode: str) -> None:
        generate(mode, f"test-{mode}", root)
        replay = root / "detector-input.jsonl"
        (root / "run.json").write_text(json.dumps({
            "schema": "uplink-dos.registration-failure-emulation.v1", "run_id": f"test-{mode}", "mode": mode,
            "registration_failure_flood_emulated": mode == "emulation", "rf_overshadowing_observed": False,
            "live_protocol_path_observed": False, "detector_input_sha256": hashlib.sha256(replay.read_bytes()).hexdigest(),
        }))
        raises = 1 if mode == "emulation" else 0
        (root / "l3-21-verdict.json").write_text(json.dumps({
            "schema": "uplink-dos.l3-21-verdict.v1", "run_id": f"test-{mode}", "mode": mode,
            "passed": True, "l3_21_raise_count": raises, "l3_21_branch1_raise_count": raises,
            "detector_sha256": "a" * 64, "detector_config_sha256": "b" * 64,
        }))

    def test_emulation_generates_ten_contexts_and_passes(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_run(root, "emulation")
            observations = [json.loads(line) for line in (root / "observations.jsonl").read_text().splitlines()]
            replay = [json.loads(line) for line in (root / "detector-input.jsonl").read_text().splitlines()]
            verdict = verify(root)
        self.assertEqual(sum(row["message"] == "RegistrationReject" for row in observations), 10)
        self.assertEqual([row["seq"] for row in replay], list(range(1, len(replay) + 1)))
        self.assertTrue(verdict["passed"])
        self.assertTrue(verdict["l3_21_signal_emulated"])

    def test_control_generates_nine_failures_without_alert(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_run(root, "control")
            verdict = verify(root)
        self.assertTrue(verdict["passed"])
        self.assertFalse(verdict["l3_21_signal_emulated"])
        self.assertEqual(verdict["checks"]["registration_reject_count"], 9)
        self.assertEqual(verdict["checks"]["l3_21_raise_count"], 0)

    def test_live_verifier_ignores_normal_background_contexts(self):
        normal = [{"cell_id": 1, "du_ue_id": 1, "crnti": 10, "msg": "RegistrationRequest"},
                  {"cell_id": 1, "du_ue_id": 1, "crnti": 10, "msg": "RegistrationAccept"}]
        # 실패 메시지는 인증 거절임 - 등록된 IMSI 에 틀린 키를 쓰므로 망이 인증을 걸고 거절함
        failed = [{"cell_id": 1, "du_ue_id": 2, "crnti": 11, "msg": "RegistrationRequest"},
                  {"cell_id": 1, "du_ue_id": 2, "crnti": 11, "msg": "AuthenticationReject"}]
        self.assertEqual(failed_contexts(normal + failed), [failed])


if __name__ == "__main__":
    unittest.main()

class RegistrationRepeatTest(unittest.TestCase):
    def test_build_applies_the_repeat_patch_after_the_flood_patch(self):
        # 탐지의 갈래 2 는 한 연결에서 등록 요청을 3회 이상 본 단말을 찾음. 그 모양은 연결이
        # 살아 있는 동안에만 만들 수 있고, 와이어에서 그 구간은 Msg5 부터 등록 거절까지 3~5 ms 임
        build = (MODULE_ROOT / "bin/uplink-build").read_text(encoding="utf-8")
        order = [build.index("apply \"$PATCH\""),
                 build.index("apply \"$FLOOD_PATCH\""),
                 build.index("apply \"$REG_REPEAT_PATCH\""),
                 build.index("apply \"$SAME_CELL_GATE_PATCH\"")]
        self.assertEqual(order, sorted(order))
        self.assertIn("UPLINK_DOS_DETECTION event=registration_repeat", build)

    def test_repeat_patch_sends_on_the_connection_that_carried_msg5(self):
        patch = (MODULE_ROOT / "patch/uplink-credential-flood-reg-repeat-w38.patch").read_text(encoding="utf-8")
        # 단말 RRC 가 Msg5 를 보낸 직후에 같은 SRB1 으로 보내야 함. NAS 태스크에서 보내면
        # SRB1 전이라 버려지고(실측 9/9), 거절을 받은 뒤에 보내면 해제가 먼저 닿음(실측 40통, 0건)
        self.assertIn("+++ b/openair2/RRC/NR_UE/rrc_UE.c", patch)
        self.assertIn("nr_pdcp_data_req_srb(rrc->ue_id, srb_id, 0, size, buffer", patch)
        self.assertIn("nr_rrc_ue_send_ul_information_transfer_nas(rrc, repeat_nas_length, repeat_nas)", patch)
        self.assertIn("OAI_UPLINK_DOS_REGISTRATION_REPEAT", patch)
        # Msg5 에 실은 바이트는 바로 free 되므로 복사해 두어야 함
        self.assertIn("memcpy(repeat_nas, initialNasMsg.nas_data, initialNasMsg.length)", patch)
        self.assertIn("free(repeat_nas)", patch)

    def test_runner_enables_the_repeat_only_in_attack_mode(self):
        runner = (MODULE_ROOT / "bin/uplink-credential-flood-run").read_text(encoding="utf-8")
        # 갈래 2 는 한 연결에 3건이면 섬. 1건은 Msg5 에 실리고 나머지가 추가분이며,
        # 그랜트가 나는 만큼만 나가므로 넉넉히 큐에 넣음
        self.assertIn("REGISTRATION_REPEAT=$((ENABLE == 1 ? 5 : 0))", runner)
        self.assertIn("OAI_UPLINK_DOS_REGISTRATION_REPEAT=$REGISTRATION_REPEAT", runner)
        self.assertIn('"$REGISTRATION_REPEAT" <<', runner)

    def test_oracle_requires_the_authentication_reject(self):
        # 등록된 IMSI 에 틀린 키를 쓰면 망이 인증을 걸고 인증 거절로 끝냄. 코어에 없는 IMSI 가
        # 받는 등록 거절은 연결이 3~5 ms 만 살아 있어 한 연결 반복을 만들 수 없었음(와이어 실측)
        source = (MODULE_ROOT / "analysis/verify_registration_failure_live.py").read_text(encoding="utf-8")
        self.assertIn('ue_rejects = ue_log.count("Received Authentication Reject")', source)
        self.assertIn('"AuthenticationReject"', source)
        self.assertNotIn('"RegistrationReject"', source)
        runner = (MODULE_ROOT / "bin/uplink-credential-flood-run").read_text(encoding="utf-8")
        self.assertIn("grep -Fc 'Received Authentication Reject'", runner)
        ctl = (MODULE_ROOT / "../../tools/ctl.sh").read_text(encoding="utf-8")
        self.assertIn("CREDENTIAL_FLOOD_UE_CFG=$ue_dir/wrong-key.conf", ctl)
        render = (MODULE_ROOT / "../../tools/testbed-render").read_text(encoding="utf-8")
        self.assertIn('write_private(out_dir / "wrong-key.conf",', render)
        # 공격 단말 2대가 5회씩 함 - 1대로는 실패 10건의 폭이 10,119 ms 로 10초 창을 넘었음
        self.assertIn("uicc_block(index, attack[index], invalid_key, invalid_opc, dnn, sst)", render)
        runner2 = (MODULE_ROOT / "bin/uplink-credential-flood-run").read_text(encoding="utf-8")
        self.assertIn("UE_COUNT=2", runner2)
        self.assertIn("TARGET_PER_UE=$((ENABLE == 1 ? 5 : 1))", runner2)
        self.assertIn("multi_ru_config.py", runner2)
        harness = (MODULE_ROOT / "../../workloads/normal-ue/bin/same-cell-run").read_text(encoding="utf-8")
        self.assertIn("uplink-credential-flood) ATTACK_SLOTS=2 ;;", harness)

    def test_repeat_patch_also_retries_after_the_authentication_reject(self):
        patch = (MODULE_ROOT / "patch/uplink-credential-flood-reg-repeat-w38.patch").read_text(encoding="utf-8")
        # 인증 거절에서 다음 시도를 걸지 않으면 시도가 1회로 끝남(실측)
        self.assertIn("+++ b/openair3/NAS/NR_UE/nr_nas_msg.c", patch)
        self.assertIn("Received Authentication Reject message from the network", patch)
        self.assertIn("nas->uplink_dos_retry_pending = attempt < target", patch)
        # 보안 컨텍스트를 안 지우면 다음 시도가 인증 실패 왕복으로 600 ms 가 되어
        # 시도 10회가 10초 창을 넘김(실측 11.06초)
        self.assertIn("TS 24.501 §5.4.1.3.7", patch)
        self.assertIn("free(nas->ksi)", patch)
        # 디코드 앞에 두어야 함 - OAI 는 본문 없는 인증 거절을 못 풀고 그대로 반환함(실측)
        body = patch[patch.index("Received Authentication Reject message from the network"):]
        self.assertLess(body.index("event=registration_failure"), body.index("uint8_t eap_msg"))
        self.assertIn("event=registration_failure attempt=%d target=%d", patch)

    def test_verifier_counts_the_repeat_per_connection(self):
        source = (MODULE_ROOT / "analysis/verify_registration_failure_live.py").read_text(encoding="utf-8")
        self.assertIn('repeat_markers = ue_log.count("UPLINK_DOS_DETECTION event=registration_repeat")', source)
        # 연결마다 찍히므로 (반복-1) x 연결 수. 대조 실행은 반복이 0 이라 0 이 됨
        self.assertIn("expected_repeat_markers = max(registration_repeat - 1, 0) * expected", source)
        self.assertEqual(source.count("repeat_markers == expected_repeat_markers"), 2)
        self.assertIn('registration_repeat = plan.get("registration_repeat")', source)
        self.assertIn('if registration_repeat != (5 if mode == "attack" else 0):', source)


