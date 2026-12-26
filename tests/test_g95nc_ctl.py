#!/usr/bin/env python3
"""Automated tests for g95nc-ctl against a mocked ddcutil. No hardware required."""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CTL = ROOT / "bin" / "g95nc-ctl"
MOCK = ROOT / "tests" / "mock_ddcutil"


class CtlTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.state = self.dir / "state.json"
        self.log = self.dir / "log.jsonl"
        self.env = os.environ.copy()
        self.env.update({
            "G95NC_DDCUTIL": str(MOCK),
            "G95NC_SETTLE": "0",
            "G95NC_SKIP_I2C_CHECK": "1",
            "G95NC_CONFIG": str(self.dir / "missing-config.json"),
            "MOCK_DDCUTIL_STATE": str(self.state),
            "MOCK_DDCUTIL_LOG": str(self.log),
            "HOME": str(self.dir),
            "XDG_CONFIG_HOME": str(self.dir / "config"),
        })
        self.env.pop("G95NC_BUS", None)
        self.env.pop("G95NC_FIRMWARE", None)
        MOCK.chmod(MOCK.stat().st_mode | stat.S_IEXEC)
        CTL.chmod(CTL.stat().st_mode | stat.S_IEXEC)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def run_ctl(self, *args: str, extra_env: dict | None = None, check: bool = False) -> subprocess.CompletedProcess[str]:
        env = self.env.copy()
        if extra_env:
            env.update(extra_env)
        proc = subprocess.run(
            [sys.executable, str(CTL), *args],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )
        if check and proc.returncode != 0:
            self.fail(f"g95nc-ctl {' '.join(args)} failed ({proc.returncode}): {proc.stderr}\n{proc.stdout}")
        return proc

    def commands(self) -> list[list[str]]:
        if not self.log.is_file():
            return []
        return [json.loads(line) for line in self.log.read_text(encoding="utf-8").splitlines() if line.strip()]

    def setvcp_writes(self) -> list[tuple[int, int]]:
        writes = []
        for argv in self.commands():
            if "setvcp" in argv:
                i = argv.index("setvcp")
                writes.append((int(argv[i + 1], 0), int(argv[i + 2], 0)))
        return writes

    def json_out(self, proc: subprocess.CompletedProcess[str]) -> dict:
        self.assertTrue(proc.stdout.strip(), proc.stderr)
        return json.loads(proc.stdout)

    def test_detect_sam_747b(self) -> None:
        proc = self.run_ctl("detect", "--json", check=True)
        data = self.json_out(proc)
        self.assertTrue(data["ok"])
        mon = data["monitor"]
        self.assertEqual(mon["bus"], 7)
        self.assertEqual(mon["mfg"], "SAM")
        self.assertEqual(mon["product"], 0x747B)
        self.assertTrue(mon["is_g95nc"])
        detect_cmds = [c for c in self.commands() if "detect" in c]
        self.assertTrue(detect_cmds)

    def test_detect_model_fallback(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "fallback"}, check=True)
        data = self.json_out(proc)
        self.assertEqual(data["monitor"]["bus"], 11)
        self.assertTrue(data["monitor"]["is_g95nc"])

    def test_bus_override_cli_and_env(self) -> None:
        proc = self.run_ctl("--bus", "11", "layout", "single", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "none"})
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        writes = self.setvcp_writes()
        self.assertIn((0xE2, 0x00), writes)
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(buses)
        self.assertTrue(all(b == "11" for b in buses))

        self.log.write_text("", encoding="utf-8")
        proc = self.run_ctl("audio", "1", "--json", extra_env={"G95NC_BUS": "9", "MOCK_DDCUTIL_DETECT": "none"})
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(all(b == "9" for b in buses))

    def test_plugin_config_bus(self) -> None:
        cfg = self.dir / "g95nc.json"
        cfg.write_text(json.dumps({"bus": 5}), encoding="utf-8")
        proc = self.run_ctl(
            "input", "dp", "--json",
            extra_env={"G95NC_CONFIG": str(cfg), "MOCK_DDCUTIL_DETECT": "none"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(all(b == "5" for b in buses))

    def test_layout_hex_encoding(self) -> None:
        cases = {
            "single": 0x00,
            "pbp": 0x01,
            "5050": 0x03,
            "219": 0x04,
            "uneven": 0x05,
            "3pbp-square": 0x06,
            "3pbp-502525": 0x07,
            "3pbp-255025": 0x08,
            "3pbp-252550": 0x09,
            "pip": 0x10,
        }
        for name, value in cases.items():
            self.log.write_text("", encoding="utf-8")
            # Start from an existing 2-way split so 0x03/04/05 are single-step.
            self.state.write_text(json.dumps({
                "e2": 0x3901, "e3": 0x1000, "e8": 0, "60": 0x0F,
                "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x01,
            }), encoding="utf-8")
            proc = self.run_ctl("layout", name, "--json")
            self.assertEqual(proc.returncode, 0, f"{name}: {proc.stderr} {proc.stdout}")
            writes = self.setvcp_writes()
            self.assertEqual(writes[-1], (0xE2, value), name)
            self.assertNotIn((0xE2, 0x02), writes)

    def test_reject_layout_02(self) -> None:
        proc = self.run_ctl("layout", "0x02", "--json")
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertEqual(data["code"], "forbidden_layout")
        self.assertEqual(self.setvcp_writes(), [])

        proc = self.run_ctl("layout", "2", "--json")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.json_out(proc)["code"], "forbidden_layout")

    def test_two_step_from_single_pip_unknown(self) -> None:
        for start_e2, start_cmd in ((0x3900, 0x00), (0x390F, 0x10), (0x1234, 0x00)):
            for target in ("5050", "219", "uneven"):
                self.log.write_text("", encoding="utf-8")
                self.state.write_text(json.dumps({
                    "e2": start_e2, "e3": 0x1000, "e8": 0, "60": 0x0F,
                    "f8": 1, "f9": 3, "fa": 8, "layout_cmd": start_cmd,
                }), encoding="utf-8")
                proc = self.run_ctl("layout", target, "--json")
                self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
                writes = [v for (code, v) in self.setvcp_writes() if code == 0xE2]
                self.assertEqual(writes[0], 0x01, f"from {start_e2:#x} to {target}: {writes}")
                self.assertEqual(writes[1], {"5050": 0x03, "219": 0x04, "uneven": 0x05}[target])
                self.assertNotIn(0x02, writes)

    def test_single_step_when_already_2pbp(self) -> None:
        self.state.write_text(json.dumps({
            "e2": 0x3901, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x01,
        }), encoding="utf-8")
        proc = self.run_ctl("layout", "5050", "--json", check=True)
        writes = [v for (code, v) in self.setvcp_writes() if code == 0xE2]
        self.assertEqual(writes, [0x03])

    def test_pane_input_16bit_encoding(self) -> None:
        cases = [
            ("left", "hdmi1", 0x0000),
            ("left", "hdmi2", 0x0001),
            ("left", "hdmi3", 0x0002),
            ("left", "dp", 0x0010),
            ("middle", "dp", 0x0110),
            ("right", "hdmi2", 0x0201),
            ("0", "hdmi1", 0x0000),
            ("2", "hdmi3", 0x0202),
        ]
        for pane, source, encoded in cases:
            self.log.write_text("", encoding="utf-8")
            proc = self.run_ctl("pane-input", pane, source, "--json", check=True)
            data = self.json_out(proc)
            self.assertEqual(int(data["encoded"], 16), encoded)
            self.assertIn((0xE3, encoded), self.setvcp_writes())

    def test_audio_and_single_input_and_lighting(self) -> None:
        self.run_ctl("audio", "2", "--json", check=True)
        self.assertIn((0xE8, 0x02), self.setvcp_writes())

        self.log.write_text("", encoding="utf-8")
        self.run_ctl("input", "hdmi1", "--json", check=True)
        self.assertIn((0x60, 0x11), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("input", "hdmi2", "--json", check=True)
        self.assertIn((0x60, 0x12), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("input", "dp", "--json", check=True)
        self.assertIn((0x60, 0x0F), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("input", "hdmi3", "--json", check=True)
        self.assertIn((0x60, 0x32), self.setvcp_writes())

        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "power", "off", "--json", check=True)
        self.assertIn((0xF8, 0x00), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "power", "manual", "--json", check=True)
        self.assertIn((0xF8, 0x01), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "effect", "5", "--json", check=True)
        self.assertIn((0xF9, 0x05), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "effect", "Breathing", "--json", check=True)
        self.assertIn((0xF9, 0x05), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "color", "51", "--json", check=True)
        self.assertIn((0xFA, 0x33), self.setvcp_writes())
        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "color", "0", "--json", check=True)
        self.assertIn((0xFA, 0x00), self.setvcp_writes())

    def test_status_json(self) -> None:
        proc = self.run_ctl("status", "--json", check=True)
        data = self.json_out(proc)
        self.assertIn("layout", data)
        self.assertIn("lighting", data)
        self.assertEqual(data["monitor"]["bus"], 7)
        self.assertEqual(data["layout"]["family"], "single")

    def test_missing_ddcutil(self) -> None:
        proc = self.run_ctl("diagnose", "--json", extra_env={"G95NC_DDCUTIL": str(self.dir / "no-such-ddcutil")})
        data = self.json_out(proc)
        self.assertFalse(data["ok"])
        codes = {i["code"] for i in data["issues"]}
        self.assertIn("missing_ddcutil", codes)

    def test_i2c_permission_denied(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_FAIL": "permission"})
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertEqual(data["code"], "i2c_permission")

    def test_monitor_not_found(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "none"})
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertEqual(data["code"], "not_found")

    def test_unsupported_vcp_firmware(self) -> None:
        proc = self.run_ctl("layout", "pip", "--json", extra_env={"MOCK_DDCUTIL_FAIL": "unsupported"})
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertIn(data["code"], {"unsupported_vcp", "firmware"})

        proc = self.run_ctl("diagnose", "--json", extra_env={"MOCK_DDCUTIL_FAIL": "unsupported"})
        data = self.json_out(proc)
        codes = {i["code"] for i in data["issues"]}
        self.assertTrue({"firmware", "unsupported_vcp"} & codes or data.get("firmware", {}).get("vcpSupported") is False)

    def test_firmware_env_below_1009_2(self) -> None:
        proc = self.run_ctl("layout", "pip", "--json", extra_env={"G95NC_FIRMWARE": "1008.2"})
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.json_out(proc)["code"], "firmware")

    def test_ddcutil_flag_override(self) -> None:
        proc = self.run_ctl("--ddcutil", str(MOCK), "detect", "--json", check=True)
        self.assertTrue(self.json_out(proc)["ok"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
