#!/usr/bin/env python3
import os
import re
import json
import pathlib
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
CTL = ROOT / "tools" / "ctl.sh"


class ControllerTest(unittest.TestCase):
    def run_ctl(self, *args, env=None):
        return subprocess.run(
            ["bash", str(CTL), *args], cwd=ROOT, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
        )

    def profile(self, root, backend="p5", environment=None):
        value = {
            "schema": "ran-reproducer.profile.v1", "id": "lab", "backend": backend,
            "configured": True, "lab_only": True, "run_root": str(root / "runs"),
            "environment": environment or {},
            "detector": {"binary": "/tmp/detector", "config": "/tmp/detector.json",
                         "repository": "local", "commit": "1" * 40},
            "telemetry": {"binary": "/tmp/portran", "period_ms": 100,
                          "repository": "local", "commit": "2" * 40},
            "limits": {"max_duration_s": 300, "max_ues": 20, "max_tx_gain_db": 0},
            "target_allowlist": ["lab-only"], "rf": None,
        }
        if backend == "p5":
            value["environment"].update({
                "P5_CU_HOST": "cu.lab", "P5_DU_HOST": "du.lab",
                "P5_CU_PRIVATE_IP": "10.0.0.10", "P5_DU_PRIVATE_IP": "10.0.0.11",
            })
        else:
            value["rf"] = {"shielding_confirmed": True, "clock_source": "external",
                           "devices": [{"role": "attacker-ue", "serial": "A"},
                                       {"role": "o-du", "serial": "B"}]}
        (root / "lab.json").write_text(json.dumps(value))

    def test_list_exposes_every_module_and_reproduction_type(self):
        result = self.run_ctl("list")
        self.assertEqual(result.returncode, 0, result.stderr)
        for attack in ("rrc-storm", "blind-dos", "uplink-dos", "uplink-credential-flood", "auth-timeout", "downlink-imsi", "ue-capability"):
            self.assertIn(attack, result.stdout)
        self.assertIn("프로토콜 결과 에뮬레이션", result.stdout)

    def test_capability_dry_run_maps_to_module_runner(self):
        result = self.run_ctl(
            "run", "ue-capability", "emulation", "test-capability", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ue-capability-run", result.stdout)
        self.assertIn("UE_CAPABILITY_CONF", result.stdout)

    def test_l3_06_dry_run_maps_to_live_runner(self):
        result = self.run_ctl(
            "run", "l3-06", "emulation", "test-l3-06", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("nas-counter-desync-run", result.stdout)
        self.assertIn("NAS_DESYNC_CONF", result.stdout)

    def test_active_run_requires_explicit_enable(self):
        result = self.run_ctl("run", "blind-dos", "attack", "test-run", "--dry-run")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--enable", result.stderr)

    def test_dry_run_maps_to_existing_module_runner(self):
        result = self.run_ctl(
            "run", "uplink-dos", "emulation", "test-run", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("uplink-run", result.stdout)
        self.assertIn("emulation", result.stdout)
        self.assertIn("-e 1", result.stdout)

    def test_credential_flood_dry_run_maps_to_detection_runner(self):
        result = self.run_ctl(
            "run", "uplink-credential-flood", "attack", "test-flood", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("uplink-credential-flood-run", result.stdout)
        self.assertIn("attack", result.stdout)

    def test_credential_flood_build_requires_ue_marker(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = pathlib.Path(directory)
            binary = tree / "cmake_targets/ran_build/build/nr-uesoftmodem"
            binary.parent.mkdir(parents=True)
            binary.write_text("UPLINK_DOS_DETECTION event=registration_failure\nOAI_SAME_CELL_GATE_FILE")
            binary.chmod(0o700)
            env = dict(os.environ, UPLINK_OAI=str(tree))
            result = self.run_ctl("build", "uplink-credential-flood", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("빌드 준비됨", result.stdout)

    def test_manifest_scenario_alias_and_generated_campaign_id(self):
        result = self.run_ctl(
            "campaign", "rrc-context-exhaustion", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rss-run", result.stdout)
        self.assertIn("set 1..3", result.stdout)

    def test_explicit_profile_selects_external_module_config(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            config = root / "capability.conf"
            self.profile(root, environment={"UE_CAPABILITY_CONF": str(config)})
            env = dict(os.environ, RAN_REPRO_PROFILE_DIR=str(root))
            result = self.run_ctl(
                "run", "ue-capability", "control", "profile-control", "--profile", "lab", "--dry-run",
                env=env,
            )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(str(config), result.stdout)

    def test_ota_protocol_run_fails_until_adapter_exists(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            self.profile(root, backend="ota")
            env = dict(os.environ, RAN_REPRO_PROFILE_DIR=str(root))
            result = self.run_ctl(
                "run", "ue-capability", "control", "ota-control", "--profile", "lab", "--dry-run",
                env=env,
            )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("OTA 실행 adapter", result.stderr)

    def test_validate_routes_to_manifest_catalog(self):
        result = self.run_ctl("validate")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("13 modules", result.stdout)

    def test_common_signal_doctor_accepts_python_entrypoint_without_execute_bit(self):
        self.assertFalse(os.access(ROOT / "tools/reproctl.py", os.X_OK))
        result = self.run_ctl("doctor", "an-01")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("OK 공통 탐지 입력 runner", result.stdout)

    def test_control_rejects_enable(self):
        result = self.run_ctl(
            "run", "auth-timeout", "control", "test-run", "--enable", "--dry-run"
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("control", result.stderr)

    def test_auth_timeout_dry_run_uses_qualified_two_by_five_runner(self):
        result = self.run_ctl(
            "campaign", "auth-timeout", "auth-qualified", "--enable", "--dry-run"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("auth-stall-cell-run"), 6)
        self.assertNotIn("auth-timeout-run", result.stdout)

    def test_du_only_removes_the_cu_live_path(self):
        for attack, mode in (
            ("rrc-storm", "attack"), ("auth-timeout", "attack"),
            ("downlink-imsi", "emulation"), ("ue-capability", "emulation"),
            ("uplink-identifier-exposure", "emulation"),
        ):
            with self.subTest(attack=attack):
                args = ("same-cell", "run", attack, "--profile", "p5",
                        "--mode", mode, "--enable")
                base = self.run_ctl(*args, "--dry-run")
                du_only = self.run_ctl(*args, "--du-only", "--dry-run")
                self.assertEqual(base.returncode, 0, base.stderr)
                self.assertEqual(du_only.returncode, 0, du_only.stderr)
                self.assertIn("p5-live-e2e", base.stdout)
                self.assertNotIn("p5-live-e2e", du_only.stdout)

    def test_du_only_runs_blind_dos_without_touching_the_cu(self):
        """blind-dos 는 DU 단독 모드에서 CU 에 접속하지 않는다.

        F1AP 은 DU 와 CU 사이의 와이어이고 DU 가 그 SCTP 연관을 자기 주소에 바인드하므로
        같은 패킷이 DU 에서 보인다. NGAP 과 AMF 로그는 DU 에 없으므로 그 자리는 비우고,
        망 쪽 판정은 CU 에서 따로 돌고 있는 탐지 엔진이 낸다. 그래서 CU_EVIDENCE=external
        이 runner 에 넘어가야 한다.
        """
        result = self.run_ctl(
            "same-cell", "run", "blind-dos", "--profile", "p5",
            "--mode", "attack", "--enable", "--du-only", "--dry-run",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CU_EVIDENCE=external", result.stdout)
        self.assertNotIn("CU 를 읽습니다", result.stdout)
        self.assertNotIn("p5-live-e2e", result.stdout)


    def test_du_only_runs_l3_06_without_starting_the_cu_telemetry(self):
        """l3-06 은 DU 단독 모드에서 CU 의 계측기와 탐지기를 띄우지 않는다.

        cu-remote 에서는 이 모듈의 runner 가 CU 에 ssh 로 들어가 계측기와 탐지기를 직접
        띄우고 끝낼 때 다시 끈다. CU 에서 이미 솔루션이 돌고 있는 배치에서는 그것을 끄면
        안 되므로, DU 단독 모드에서는 CU_EVIDENCE=external 로 돌려 CU 에 접속하지 않고
        단말 쪽만 측정한다. 탐지 판정은 CU 에서 돌고 있는 탐지 엔진이 낸다.
        """
        result = self.run_ctl(
            "same-cell", "run", "l3-06", "--profile", "p5",
            "--mode", "emulation", "--enable", "--du-only", "--dry-run",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CU_EVIDENCE=external", result.stdout)
        self.assertNotIn("p5-live-e2e", result.stdout)

    def test_same_cell_suite_dry_run_uses_seven_live_ran_paths(self):
        result = self.run_ctl(
            "same-cell", "campaign", "l3-live", "--campaign-id", "suite",
            "--sets", "3", "--count", "5", "--enable", "--dry-run",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("실행 예정:"), 42)
        self.assertEqual(result.stdout.count("timeout --signal=TERM --kill-after=120s 900s"), 42)
        self.assertEqual(result.stdout.count("LIVE_E2E_WAIT_FOR_BASELINE=1"), 30)
        for runner in (
            "rss-broker-witness", "auth-stall-cell-run", "blind-run",
            "uplink-credential-flood-run", "downlink-imsi-run",
            "ue-capability-run", "nas-counter-desync-run",
        ):
            self.assertIn(runner, result.stdout)
        self.assertNotIn("generate_rule_signal.py", result.stdout)
        self.assertNotIn("uplink-imsi-run", result.stdout)
        rrc_lines = [line for line in result.stdout.splitlines() if "rss-broker-witness" in line]
        self.assertEqual(len(rrc_lines), 6)
        self.assertTrue(all(
            "BROKER_NORMAL_CONF=" in line
            and "BROKER_WITNESS_MULTI_RU=1" in line
            and "BROKER_WITNESS_PHASE_MS=3000" in line
            and "NORMAL_UE_BROKER_ENDPOINTS=11" in line
            and "-d 360" in line
            and "BROKER_NORMAL_PRE_HOLD_S=30" in line
            for line in rrc_lines
        ))

    def test_eval_suite_dry_run_swaps_ue_capability_for_an_02(self):
        result = self.run_ctl(
            "same-cell", "campaign", "eval-live", "--campaign-id", "suite",
            "--sets", "3", "--count", "5", "--enable", "--dry-run",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("실행 예정:"), 42)
        self.assertEqual(result.stdout.count("timeout --signal=TERM --kill-after=120s 900s"), 42)
        self.assertEqual(result.stdout.count("LIVE_E2E_WAIT_FOR_BASELINE=1"), 30)
        for runner in (
            "rss-broker-witness", "auth-stall-cell-run", "blind-run",
            "uplink-credential-flood-run", "downlink-imsi-run",
            "nas-counter-desync-run", "uplink-imsi-run",
        ):
            self.assertIn(runner, result.stdout)
        self.assertNotIn("ue-capability-run", result.stdout)
        self.assertNotIn("generate_rule_signal.py", result.stdout)
        an_lines = [line for line in result.stdout.splitlines() if "uplink-imsi-run" in line]
        self.assertEqual(len(an_lines), 6)
        self.assertTrue(all(
            "tools/p5-live-e2e" in line
            and re.search(r"p5-live-e2e uplink-identifier-exposure \S+ \S+ AN-02 ", line)
            and "LIVE_E2E_WAIT_FOR_BASELINE=1" in line
            for line in an_lines
        ))

    def test_same_cell_campaign_rejects_unknown_suite(self):
        result = self.run_ctl(
            "same-cell", "campaign", "l3-all",
            "--sets", "3", "--count", "5", "--enable", "--dry-run",
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("l3-live, eval-live 또는 final-live", result.stderr)

    def test_same_cell_p1_dry_run_uses_p1_normal_ue_config(self):
        result = self.run_ctl(
            "same-cell", "run", "blind-dos", "--profile", "p1",
            "--mode", "control", "--dry-run",
            env=dict(os.environ, RAN_REPRO_PROFILE_ID="p1"),
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("workloads/normal-ue/conf/p1.conf", result.stdout)

    def test_self_live_runners_use_profile_telemetry_identity(self):
        for relative, old_node in (
            ("reproducers/uplink-dos/bin/uplink-credential-flood-run", "p5-l321"),
            ("reproducers/nas-counter-desynchronization/bin/nas-counter-desync-run", "p5-l306"),
        ):
            source = (ROOT / relative).read_text()
            self.assertIn("PROFILE_TELEMETRY_NODE=${CU_TELEMETRY_NODE:-}", source)
            self.assertIn('--node "$telemetry_node"', source)
            self.assertNotIn(f"--node {old_node}", source)

    def test_same_cell_active_run_requires_enable(self):
        result = self.run_ctl(
            "same-cell", "run", "blind-dos", "--mode", "attack", "--dry-run",
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--enable", result.stderr)

    def test_same_cell_phase_timeout_is_bounded(self):
        for value in ("0", "1801"):
            result = self.run_ctl(
                "same-cell", "run", "blind-dos", "--mode", "control", "--dry-run",
                env=dict(os.environ, SAME_CELL_PHASE_TIMEOUT_S=value),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("1..1800", result.stderr)

    def test_build_reuses_binary_with_module_marker(self):
        with tempfile.TemporaryDirectory() as directory:
            tree = pathlib.Path(directory)
            binary = tree / "cmake_targets/ran_build/build/nr-uesoftmodem"
            binary.parent.mkdir(parents=True)
            binary.write_text("UPLINK_DOS_EMULATION event=service_request_mac_corrupted\nOAI_SAME_CELL_GATE_FILE")
            binary.chmod(0o700)
            env = dict(os.environ, UPLINK_OAI=str(tree))
            result = self.run_ctl("build", "uplink-dos", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("빌드 준비됨", result.stdout)

    def test_non_upstream_oai_baseline_is_rebuilt_from_tracked_patch(self):
        source = (ROOT / "tools" / "ctl.sh").read_text()
        self.assertIn("materialize_local_oai_commit", source)
        self.assertIn("oai-pucch-null-fix.patch", source)
        self.assertIn("로컬 OAI 기준 커밋 재생성 해시가 다릅니다", source)
        self.assertIn("6d6782b48484efd935c14e834832032743f9b138", source)


if __name__ == "__main__":
    unittest.main()
