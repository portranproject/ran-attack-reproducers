import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RunUITest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="run-ui-")
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.profiles = self.directory / "profiles"
        self.profiles.mkdir()
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith("RAN_REPRO_")}
        self.env.update(RAN_REPRO_PROFILE_DIR=str(self.profiles), NO_COLOR="1")

    def write_profile(self, name, *, configured=True, lab_only=True):
        value = {
            "schema": "ran-reproducer.profile.v1", "id": "test-du", "backend": "p5",
            "configured": configured, "lab_only": lab_only,
            "run_root": str(self.directory / "runs"),
            "environment": {
                "P5_CU_HOST": "cu.test.invalid", "P5_DU_HOST": "du.test.invalid",
                "P5_CU_PRIVATE_IP": "192.0.2.10", "P5_DU_PRIVATE_IP": "192.0.2.11",
                "NORMAL_UE_CONF": str(self.directory / "normal ue.conf"),
            },
            "detector": {"commit": "1" * 40},
            "telemetry": {"commit": "2" * 40, "period_ms": 100},
            "limits": {"max_duration_s": 300, "max_ues": 5},
            "target_allowlist": ["du.test.invalid"],
        }
        path = self.profiles / f"{name}.json"
        path.write_text(json.dumps(value), encoding="utf-8")
        return path

    def resolve(self, backend="p5"):
        return subprocess.run(
            [sys.executable, str(ROOT / "tools/reproctl.py"), "local-profile",
             "--backend", backend], cwd=self.directory, env=self.env,
            text=True, capture_output=True, timeout=10,
        )

    def ui(self, keys="", *args):
        # Start outside the repository to check root-relative entrypoint resolution.
        return subprocess.run(
            [str(ROOT / "run.sh"), *args], input=keys, cwd=self.directory,
            env=self.env, text=True, capture_output=True, timeout=30,
        )

    def test_single_ready_profile_ignores_examples_and_unconfigured_profiles(self):
        self.write_profile("sample.example")
        self.write_profile("unfinished", configured=False)
        self.write_profile("local")
        result = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "local")

    def test_du_file_and_explicit_selection_precedence(self):
        explicit = self.write_profile("custom")
        self.write_profile("du")
        result = self.resolve()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "du")
        for selected in ("custom", str(explicit)):
            with self.subTest(selected=selected):
                self.env["RAN_REPRO_PROFILE_ID"] = selected
                result = self.resolve()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), selected)

    def test_missing_and_ambiguous_profiles_fail_without_guessing(self):
        result = self.resolve()
        self.assertEqual(result.returncode, 2)
        self.assertIn("DU 설정이 없습니다", result.stderr)
        self.write_profile("first")
        self.write_profile("second")
        result = self.resolve()
        self.assertEqual(result.returncode, 2)
        self.assertIn("DU 설정이 여러 개", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_relative_profile_paths_survive_controller_directory_change(self):
        path = self.write_profile("local")
        for selection in ("./profiles/local.json", "local"):
            with self.subTest(selection=selection):
                self.env["RAN_REPRO_PROFILE_ID"] = selection
                self.env["RAN_REPRO_PROFILE_DIR"] = "profiles"
                result = self.resolve()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), str(path))
                result = self.ui("1\n3\n2\n\nq\n", "--dry-run")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("끝남 (종료 코드 0)", result.stdout)
                self.assertIn("normal\\ ue.conf", result.stdout)

    def test_invalid_explicit_selection_does_not_fall_back(self):
        self.write_profile("du")
        self.env["RAN_REPRO_PROFILE_ID"] = "missing"
        result = self.resolve()
        self.assertEqual(result.returncode, 2)
        self.assertIn("profile이 없습니다", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_auto_selected_profile_keeps_existing_validation(self):
        self.write_profile("du", configured=False)
        result = self.resolve()
        self.assertEqual(result.returncode, 2)
        self.assertIn("예제 상태", result.stderr)
        self.write_profile("du", lab_only=False)
        result = self.resolve()
        self.assertEqual(result.returncode, 2)
        self.assertIn("lab_only", result.stderr)
        self.write_profile("du")
        result = self.resolve("ota")
        self.assertEqual(result.returncode, 2)
        self.assertIn("backend가 선택한 환경과 다릅니다", result.stderr)

    def test_menu_offers_the_attack_phase_only(self):
        # 공격 한 판이 정상 단말 6대와 한 타임라인으로 돌므로 별도 대조 실행 항목을 두지 않음.
        #	ctl.sh 는 --mode control 을 그대로 받으므로 봉인 증거를 다시 만들 때 쓸 수 있음
        self.write_profile("du")
        result = self.ui("1\n3\n2\n\nq\n", "--dry-run", "--no-anim")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("same-cell run blind-dos --profile du --mode attack", result.stdout)
        self.assertNotIn("정상 대조", result.stdout)
        self.assertNotIn("--mode control", result.stdout)
        self.assertIn("normal\\ ue.conf", result.stdout)
        self.assertIn("끝남 (종료 코드 0)", result.stdout)
        command = next(line for line in result.stdout.splitlines() if "실행:" in line)
        self.assertIn("--enable", command)
        self.assertRegex(command, r"--run-id sc-blind-dos-attack-medium-\d{8}T\d{6}Z-[0-9a-f]{4}")
        self.assertIn("--severity medium", command)
        self.assertIn("(공격 phase 실행 · high)", result.stdout)
        self.assertNotIn("RUN_ID [", result.stdout)
        self.assertIn("--mode control", (ROOT / "tools" / "ctl.sh").read_text())

    def test_active_menu_delegates_every_mode(self):
        self.write_profile("local")
        attacks = [
            ("rrc-storm", "attack"), ("auth-timeout", "attack"),
            ("blind-dos", "attack"), ("uplink-credential-flood", "attack"),
            ("downlink-imsi", "emulation"), ("ue-capability", "emulation"),
            ("uplink-identifier-exposure", "emulation"),
        ]
        for index, (attack, mode) in enumerate(attacks, 1):
            with self.subTest(attack=attack):
                result = self.ui(
                    f"1\n{index}\n2\n\nq\n", "--dry-run")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(f"same-cell run {attack} --profile local --mode {mode}", result.stdout)
                # 일곱 모듈 모두 DU 에서만 돌므로 --du-only 가 붙는다. blind-dos 도 같다 -
                # 표적 5G-S-TMSI 는 단말 로그에서 읽어 CU 에 붙을 이유가 없다.
                tail = "--enable --du-only --dry-run"
                stamp = ""
                if attack in ("rrc-storm", "blind-dos"):
                    stamp = "medium-"
                    tail = f"--severity medium {tail}"
                self.assertRegex(result.stdout, rf"--run-id sc-{attack}-{mode}-{stamp}\d{{8}}T\d{{6}}Z-[0-9a-f]{{4}} {tail}")
                self.assertNotIn("ENABLE 입력", result.stdout)
                self.assertNotIn("RUN_ID [", result.stdout)
                self.assertIn("끝남 (종료 코드 0)", result.stdout)

    def test_dry_doctor_does_not_invoke_runner(self):
        self.write_profile("du")
        result = self.ui("1\n1\n1\n\nq\n", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("same-cell doctor --profile du", result.stdout)
        self.assertIn("doctor 는 실행하지 않음", result.stdout)
        self.assertEqual(result.stderr, "")

    def test_campaign_delegates_to_official_full_campaign(self):
        self.write_profile("du")
        result = self.ui("1\n1\n4\n\nq\n", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("same-cell campaign final-live --profile du --campaign-id l3-", result.stdout)
        # --count 는 주지 않는다. ctl.sh 가 프로필 conf 의 대수로 묶으므로 UI 가 숫자를 적으면
        # 대수를 바꾼 환경에서 그 명령이 거부된다
        self.assertIn("--sets 3 --enable --dry-run", result.stdout)
        self.assertIn("끝남 (종료 코드 0)", result.stdout)
        command = shlex.split(next(line for line in result.stdout.splitlines() if "실행:" in line))
        # UI 는 --count 를 주지 않는다. ctl.sh 가 프로필 conf 의 대수로 묶으므로 UI 가 숫자를
        # 적으면 대수를 바꾼 환경에서 그 명령이 거부된다. ctl.sh 자신의 건조 실행 출력에는
        # 묶은 값이 찍히므로 단정은 UI 가 만든 명령 줄에만 건다
        self.assertNotIn("--count", command)
        self.assertLessEqual(len(command[command.index("--campaign-id") + 1]), 24)
        self.assertNotIn("ENABLE 입력", result.stdout)
        self.assertNotIn("CAMPAIGN_ID [", result.stdout)

    def test_repeated_runs_generate_distinct_ids_without_prompt(self):
        self.write_profile("du")
        result = self.ui("1\n3\n2\n\n2\n\nq\n", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        ids = re.findall(r"--run-id (sc-blind-dos-attack-\S+)", result.stdout)
        self.assertEqual(len(ids), 2)
        self.assertEqual(len(set(ids)), 2)

    def test_missing_profile_returns_to_environment_menu(self):
        result = self.ui("1\n\nq\n", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("DU 설정이 없습니다", result.stderr)
        self.assertNotIn("작업 선택", result.stdout)
        self.assertNotIn("실행:", result.stdout)

    def test_usrp_preview_works_without_profile_or_runner(self):
        for index in range(1, 8):
            with self.subTest(attack=index):
                result = self.ui(f"2\n{index}\n\nq\n", "--no-anim")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stderr, "")
                self.assertIn("USRP ↔ gNB", result.stdout)
                self.assertIn("))▸", result.stdout)
                self.assertIn("◂((", result.stdout)
                self.assertIn("OTA 실행 adapter는 준비 중", result.stdout)
                self.assertNotIn("실행:", result.stdout)

    def test_back_quit_eof_and_help(self):
        self.write_profile("du")
        result = self.ui("1\n1\nb\nb\n2\nb\nq\n", "--no-anim")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.ui().returncode, 1)
        result = self.ui("", "--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("./run.sh", result.stdout)

    def test_frames_export_both_transports_and_bidirectional_motion(self):
        directory = self.directory / "frames"
        result = self.ui("", "--frames", str(directory))
        self.assertEqual(result.returncode, 0, result.stderr)
        # Two transports times the eight same-cell attacks, AN-02 included.
        self.assertEqual(len(list(directory.glob("frames-*.txt"))), 2 * 7)
        for path in directory.glob("frames-usrp-*.txt"):
            with self.subTest(file=path.name):
                content = path.read_text(encoding="utf-8")
                self.assertIn("OTA 실행 adapter 준비 중", content)
                self.assertNotIn("same-cell run", content)
                self.assertNotIn("\x1b", content)
                tx = [line.index("))▸") for line in content.splitlines() if "))▸" in line]
                rx = [line.index("◂((") for line in content.splitlines() if "◂((" in line]
                self.assertEqual(len(tx), 5)
                self.assertEqual(len(rx), 5)
                self.assertLess(tx[0], tx[1])
                self.assertGreater(rx[0], rx[1])


if __name__ == "__main__":
    unittest.main()
