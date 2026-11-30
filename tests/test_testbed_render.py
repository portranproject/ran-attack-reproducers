"""tools/testbed-render 가 컨트롤러 프로필을 만드는지 본다.

왜 이 시험이 있나: 그 파일은 .gitignore 가 제외하므로 저장소에 둘 수 없고, 렌더러가
만들지 않으면 저장소를 새 호스트에 가져갔을 때 --profile 이 풀리지 않는다. 그 갈래는
컴파일도 다른 시험도 잡지 않는다 - 렌더러에 시험이 하나도 없었다.
"""
from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RENDER = ROOT / "tools/testbed-render"
EXAMPLE = ROOT / "conf/testbed.conf.example"

# 예제의 자리표를 채운 값. 실제 가입자 값이 아니다
FILL = {
    "SUBSCRIBER_KEY": "00112233445566778899aabbccddeeff",
    "SUBSCRIBER_OPC": "ffeeddccbbaa99887766554433221100",
    "INVALID_KEY": "0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f",
    "INVALID_OPC": "f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0",
    "CU_PRIVATE_IP": "10.0.0.1",
    "DU_PRIVATE_IP": "10.0.0.2",
    "PROFILE_ID": "rtest",
    "SSH_USER": "labuser",
}


def load_validator():
    spec = importlib.util.spec_from_file_location("reproctl", ROOT / "tools/reproctl.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.validate_profile


def write_conf(path: Path, work: Path, overrides: dict[str, str]) -> None:
    values = dict(FILL)
    values.update({
        "UE_CONF_DIR": str(work / "ue"),
        "OCUDU_CONFIG_DIR": str(work / "gnb"),
        "NORMAL_UE_OAI_DIR": str(work / "oai"),
        "OCUDU_BUILD_DIR": str(work / "ocudu"),
    })
    values.update(overrides)
    lines = []
    for line in EXAMPLE.read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#") and "=" in line:
            key = line.split("=", 1)[0]
            if key in values:
                line = f"{key}={values[key]}"
        lines.append(line)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    path.chmod(0o600)


def render(work: Path, overrides: dict[str, str]) -> subprocess.CompletedProcess:
    conf = work / "ran-testbed.conf"
    write_conf(conf, work, overrides)
    env = dict(os.environ)
    env["RAN_REPRO_PROFILE_DIR"] = str(work / "profiles")
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    return subprocess.run([sys.executable, "-B", str(RENDER), str(conf)],
                          capture_output=True, text=True, env=env, cwd=ROOT)


class TestbedRenderTest(unittest.TestCase):
    def test_renders_controller_profile_that_passes_validation(self) -> None:
        with tempfile.TemporaryDirectory() as raw:
            work = Path(raw)
            result = render(work, {})
            self.assertEqual(result.returncode, 0, result.stderr)
            target = work / "profiles/rtest.json"
            self.assertTrue(target.is_file(), result.stdout)
            self.assertEqual(target.stat().st_mode & 0o777, 0o600)
            value = json.loads(target.read_text(encoding="utf-8"))
            load_validator()(value, target, True)
            self.assertEqual(value["id"], "rtest")
            self.assertIs(value["configured"], True)
            self.assertEqual(value["target_allowlist"], ["10.0.0.2"])
            self.assertEqual(value["environment"]["P5_CU_HOST"], "labuser@10.0.0.1")
            self.assertEqual(value["environment"]["P5_DU_HOST"], "labuser@10.0.0.2")
            self.assertEqual(value["environment"]["P5_DU_PRIVATE_IP"], "10.0.0.2")
            # 고정 commit 과 상한은 예제에서 와야 한다. 두 곳에 적히면 어긋난다
            template = json.loads((ROOT / "profiles/p5.example.json").read_text(encoding="utf-8"))
            self.assertEqual(value["detector"]["commit"], template["detector"]["commit"])
            self.assertEqual(value["telemetry"]["commit"], template["telemetry"]["commit"])
            self.assertEqual(value["limits"], template["limits"])
            # 자리표가 남아 있으면 안 된다
            self.assertNotIn("replace-with-", json.dumps(value))
            # 화면 문구가 쓰는 대수의 출처. 이 칸이 없으면 run.sh 가 자기 기본값을 그려
            # 6대 실행이 5대로 적힌다. reproctl 의 normal_ue_default_count 가 이 칸을 읽는다
            conf = Path(value["environment"]["NORMAL_UE_CONF"])
            self.assertEqual(conf.name, "profile-rtest.conf")
            self.assertTrue(conf.is_file(), conf)
            self.assertIn("NORMAL_UE_DEFAULT_COUNT=", conf.read_text(encoding="utf-8"))

    def test_profile_name_follows_profile_id(self) -> None:
        with tempfile.TemporaryDirectory() as raw:
            work = Path(raw)
            result = render(work, {"PROFILE_ID": "lab7"})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((work / "profiles/lab7.json").is_file())
            self.assertTrue((work / "ue/profile-lab7.conf").is_file())

    def test_stops_when_rendered_ue_count_exceeds_profile_limit(self) -> None:
        with tempfile.TemporaryDirectory() as raw:
            work = Path(raw)
            result = render(work, {"NORMAL_UE_COUNT": "15", "SUBSCRIBER_COUNT": "30"})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("max_ues", result.stderr)
            self.assertFalse((work / "profiles/rtest.json").exists())

    def test_leaves_repository_profiles_untouched(self) -> None:
        before = sorted(p.name for p in (ROOT / "profiles").iterdir())
        with tempfile.TemporaryDirectory() as raw:
            self.assertEqual(render(Path(raw), {}).returncode, 0)
        self.assertEqual(sorted(p.name for p in (ROOT / "profiles").iterdir()), before)


if __name__ == "__main__":
    unittest.main()
