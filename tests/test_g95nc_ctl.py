#!/usr/bin/env python3
"""Automated tests for g95nc-ctl against a mocked ddcutil. No hardware required."""

from __future__ import annotations

import fcntl
import importlib.machinery
import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CTL = ROOT / "bin" / "g95nc-ctl"
MOCK = ROOT / "tests" / "mock_ddcutil"


def load_ctl():
    loader = importlib.machinery.SourceFileLoader("g95nc_ctl", str(CTL))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


CTL_MOD = load_ctl()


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
            "XDG_RUNTIME_DIR": str(self.dir / "runtime"),
            "G95NC_LOCK_FILE": str(self.dir / "g95nc.lock"),
            "G95NC_REENUM_TIMEOUT": "0.4",
        })
        (self.dir / "runtime").mkdir(parents=True, exist_ok=True)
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
        proc = self.run_ctl("--bus", "11", "layout", "single", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "bus11"})
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        writes = self.setvcp_writes()
        self.assertIn((0xE2, 0x00), writes)
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(buses)
        self.assertTrue(all(b == "11" for b in buses))

        self.log.write_text("", encoding="utf-8")
        proc = self.run_ctl("audio", "1", "--json", extra_env={"G95NC_BUS": "9", "MOCK_DDCUTIL_DETECT": "bus9"})
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(all(b == "9" for b in buses))

    def test_plugin_config_bus(self) -> None:
        cfg = self.dir / "g95nc.json"
        cfg.write_text(json.dumps({"bus": 5}), encoding="utf-8")
        proc = self.run_ctl(
            "input", "dp", "--json",
            extra_env={"G95NC_CONFIG": str(cfg), "MOCK_DDCUTIL_DETECT": "bus5"},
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

    def test_parse_detect_skips_invalid_busy_phantom_removed(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "skip"}, check=True)
        data = self.json_out(proc)
        buses = [d.get("bus") for d in data["displays"]]
        self.assertNotIn(4, buses)
        self.assertNotIn(5, buses)
        self.assertNotIn(6, buses)
        self.assertNotIn(8, buses)
        self.assertEqual(data["monitor"]["bus"], 7)
        self.assertTrue(data["monitor"]["responsive"])
        parsed = CTL_MOD.parse_detect(
            "Invalid display\n   I2C bus: /dev/i2c-4\n   Mfg id: SAM\n   Model: Odyssey G95NC\n"
            "Busy\n   I2C bus: /dev/i2c-5\n"
            "Phantom display\n   I2C bus: /dev/i2c-6\n   Mfg id: SAM\n"
            "Removed display\n   I2C bus: /dev/i2c-8\n"
            "Display 1\n   I2C bus: /dev/i2c-7\n   Mfg id: SAM\n   Model: Odyssey G95NC\n"
            "   Product code: 29819 (0x747b)\n   VCP version: 2.2\n"
        )
        self.assertEqual([d["bus"] for d in parsed], [7])
        self.assertTrue(parsed[0]["is_g95nc"])
        self.assertTrue(parsed[0]["responsive"])

    def test_needs_arm_from_3pbp_single_pip_unknown(self) -> None:
        starts = (
            (0x3907, 0x06),
            (0x3900, 0x00),
            (0x390F, 0x10),
            (0x1234, 0x00),
        )
        for start_e2, start_cmd in starts:
            self.log.write_text("", encoding="utf-8")
            self.state.write_text(json.dumps({
                "e2": start_e2, "e3": 0x1000, "e8": 0, "60": 0x0F,
                "f8": 1, "f9": 3, "fa": 8, "layout_cmd": start_cmd,
            }), encoding="utf-8")
            proc = self.run_ctl("layout", "5050", "--json")
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            writes = [v for (code, v) in self.setvcp_writes() if code == 0xE2]
            self.assertEqual(writes[0], 0x01, f"from {start_e2:#x}: {writes}")
            self.assertEqual(writes[1], 0x03)
            self.assertNotIn(0x02, writes)

    def test_no_double_arm_when_already_2way(self) -> None:
        self.state.write_text(json.dumps({
            "e2": 0x3901, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x03,
        }), encoding="utf-8")
        proc = self.run_ctl("layout", "219", "--json", check=True)
        writes = [v for (code, v) in self.setvcp_writes() if code == 0xE2]
        self.assertEqual(writes, [0x04])

    def test_bus_override_rejects_non_samsung_unless_force(self) -> None:
        proc = self.run_ctl("--bus", "3", "detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "none"})
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertIn(data["code"], {"bus_mismatch", "not_found"})

        proc = self.run_ctl("--bus", "3", "--force", "detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "none"})
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        forced = self.json_out(proc)
        self.assertTrue(forced["ok"])
        self.assertTrue(forced["monitor"].get("forced") or forced.get("warning"))

        proc = self.run_ctl("--bus", "11", "detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "none"})
        self.assertNotEqual(proc.returncode, 0)

    def test_decode_pane_sources_displayport_and_middle(self) -> None:
        two = CTL_MOD.decode_pane_sources(0x1000, {"family": "2pbp"})
        self.assertIsNone(two["left"])
        self.assertIsNone(two["right"])
        self.assertEqual(two.get("marker"), "2pbp")
        self.assertNotEqual(two["left"], 0x10)
        swapped = CTL_MOD.decode_pane_sources(0x0010, {"family": "2pbp"})
        self.assertEqual(swapped["left"], 0x00)
        self.assertEqual(swapped["right"], 0x10)
        hdmi = CTL_MOD.decode_pane_sources(0x0002, {"family": "pip"})
        self.assertEqual(hdmi["left"], 0x00)
        self.assertEqual(hdmi["right"], 0x02)
        middle = CTL_MOD.decode_pane_sources(0x0110, {"family": "3pbp"})
        self.assertEqual(middle["middle"], 0x10)
        self.assertEqual(middle["labels"]["middle"], "DisplayPort")
        marker = CTL_MOD.decode_pane_sources(0xC010, {"family": "3pbp"})
        self.assertIsNone(marker["left"])
        self.assertIsNone(marker["middle"])
        self.assertIsNone(marker["right"])
        self.assertEqual(marker.get("marker"), "3pbp")
        left = CTL_MOD.decode_pane_sources(0x0001, {"family": "3pbp"})
        self.assertEqual(left["left"], 0x01)

        self.state.write_text(json.dumps({
            "e2": 0x3901, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x03,
            "left": 0x10, "middle": 0x01, "right": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", check=True)
        panes = self.json_out(proc)["paneSources"]
        self.assertIsNone(panes["left"])
        self.assertIsNone(panes["right"])
        self.assertNotEqual(panes["left"], 0x10)

        cfg = self.dir / "panes.json"
        cfg.write_text(json.dumps({"paneSources": {"left": 0x10, "right": 0x00}}), encoding="utf-8")
        proc = self.run_ctl("status", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        panes = self.json_out(proc)["paneSources"]
        self.assertEqual(panes["left"], 0x10)
        self.assertEqual(panes["right"], 0x00)

        self.log.write_text("", encoding="utf-8")
        self.state.write_text(json.dumps({
            "e2": 0x3909, "e3": 0xC001, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x07,
            "left": 0x00, "middle": 0x10, "right": 0x01,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", check=True)
        panes = self.json_out(proc)["paneSources"]
        self.assertIsNone(panes["middle"])
        proc = self.run_ctl("pane-input", "middle", "dp", "--json", check=True)
        data = self.json_out(proc)
        self.assertEqual(int(data["encoded"], 16), 0x0110)

    def test_retry_on_transient_busy(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_FAIL_TIMES": "2"}, check=True)
        self.assertTrue(self.json_out(proc)["ok"])
        detects = [c for c in self.commands() if "detect" in c]
        self.assertGreaterEqual(len(detects), 3)

        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_FAIL": "busy"})
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertIn(data["code"], {"busy", "not_found"})

    def test_flock_serializes_invocations(self) -> None:
        lock_file = Path(self.env["G95NC_LOCK_FILE"])
        lock_file.parent.mkdir(parents=True, exist_ok=True)
        holder = open(lock_file, "a+", encoding="utf-8")
        fcntl.flock(holder.fileno(), fcntl.LOCK_EX)
        env = self.env.copy()
        env["MOCK_DDCUTIL_HOLD_MS"] = "0"
        proc = subprocess.Popen(
            [sys.executable, str(CTL), "detect", "--json"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        time.sleep(0.25)
        self.assertIsNone(proc.poll(), "g95nc-ctl should wait for the cross-process lock")
        fcntl.flock(holder.fileno(), fcntl.LOCK_UN)
        holder.close()
        out, err = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 0, err + out)
        self.assertTrue(json.loads(out)["ok"])

    def test_post_write_not_found_recovers_or_pending(self) -> None:
        proc = self.run_ctl(
            "layout", "pip", "--json",
            extra_env={"MOCK_DDCUTIL_FAIL_AFTER_WRITE": "2", "G95NC_REENUM_TIMEOUT": "1.5"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        data = self.json_out(proc)
        self.assertTrue(data["ok"])
        self.assertTrue(data.get("pending") or (data.get("layout") or {}).get("family") == "pip")

        self.log.write_text("", encoding="utf-8")
        if self.state.is_file():
            self.state.unlink()
        proc = self.run_ctl(
            "input", "hdmi1", "--json",
            extra_env={"MOCK_DDCUTIL_FAIL_AFTER_WRITE": "99", "G95NC_REENUM_TIMEOUT": "0.2"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        data = self.json_out(proc)
        self.assertTrue(data["ok"])
        self.assertTrue(data.get("pending"))

        self.log.write_text("", encoding="utf-8")
        if self.state.is_file():
            self.state.unlink()
        proc = self.run_ctl(
            "pane-input", "left", "dp", "--json",
            extra_env={"MOCK_DDCUTIL_FAIL_AFTER_WRITE": "99", "G95NC_REENUM_TIMEOUT": "0.2"},
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        self.assertTrue(self.json_out(proc).get("pending"))

    def test_flock_timeout_returns_busy(self) -> None:
        lock_file = Path(self.env["G95NC_LOCK_FILE"])
        lock_file.parent.mkdir(parents=True, exist_ok=True)
        holder = open(lock_file, "a+", encoding="utf-8")
        fcntl.flock(holder.fileno(), fcntl.LOCK_EX)
        try:
            proc = self.run_ctl("detect", "--json", extra_env={"G95NC_LOCK_TIMEOUT": "0.2"})
        finally:
            fcntl.flock(holder.fileno(), fcntl.LOCK_UN)
            holder.close()
        self.assertNotEqual(proc.returncode, 0)
        data = self.json_out(proc)
        self.assertEqual(data["code"], "busy")
        self.assertEqual(data["error_code"], "busy")
        self.assertIn("busy", data["error"].lower())
        self.assertNotIn("VCP 0x", data["error"])

    def test_plain_language_error_messages(self) -> None:
        proc = self.run_ctl("layout", "pip", "--json", extra_env={"MOCK_DDCUTIL_FAIL": "unsupported"})
        self.assertNotEqual(proc.returncode, 0)
        error = self.json_out(proc)["error"]
        self.assertNotIn("VCP 0x", error)
        self.assertNotIn("0xE2", error)
        self.assertNotIn("0xE3", error)
        self.assertIn("1009.2", error)

        proc = self.run_ctl("layout", "0x02", "--json")
        error = self.json_out(proc)["error"]
        self.assertNotIn("0x02", error)
        self.assertNotIn("VCP 0x", error)

        for message in (
            CTL_MOD.read_fail_message(0xE2),
            CTL_MOD.write_fail_message(0xE3),
            CTL_MOD.read_fail_message(0x60),
        ):
            self.assertNotIn("VCP 0x", message)
            self.assertNotIn("0xE2", message)
            self.assertNotIn("0xE3", message)

    def test_config_persists_bus(self) -> None:
        cfg = self.dir / "saved.json"
        proc = self.run_ctl("config", "--set-bus", "7", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        data = self.json_out(proc)
        self.assertEqual(data["config"]["bus"], 7)
        saved = json.loads(cfg.read_text(encoding="utf-8"))
        self.assertEqual(saved["bus"], 7)

        proc = self.run_ctl("config", "--set-bus", "0", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        data = self.json_out(proc)
        self.assertEqual(data["config"]["bus"], 0)
        saved = json.loads(cfg.read_text(encoding="utf-8"))
        self.assertEqual(saved["bus"], 0)

    def test_e3_marker_keeps_raw_and_estimated_metadata(self) -> None:
        two = CTL_MOD.decode_pane_sources(0x1001, {"family": "2pbp"})
        self.assertEqual(two["raw"], 0x1001)
        self.assertEqual(two.get("marker"), "2pbp")
        self.assertIsNone(two["left"])
        self.assertNotEqual(two["left"], 0x10)
        self.assertFalse(two.get("live"))
        self.assertTrue(two.get("estimated"))

        three = CTL_MOD.decode_pane_sources(0xC010, {"family": "3pbp"})
        self.assertEqual(three["raw"], 0xC010)
        self.assertEqual(three.get("marker"), "3pbp")
        self.assertIsNone(three["left"])
        self.assertFalse(three.get("live"))
        self.assertTrue(three.get("estimated"))

        live = CTL_MOD.decode_pane_sources(0x0010, {"family": "2pbp"})
        self.assertEqual(live["left"], 0x00)
        self.assertEqual(live["right"], 0x10)
        self.assertTrue(live.get("live"))
        self.assertFalse(live.get("estimated"))

        self.state.write_text(json.dumps({
            "e2": 0x3901, "e3": 0x1001, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x01,
            "left": 0x10, "middle": 0x01, "right": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", extra_env={"MOCK_DDCUTIL_TERSE": "live"}, check=True)
        data = self.json_out(proc)
        panes = data["paneSources"]
        self.assertEqual(panes["raw"], 0x1001)
        self.assertEqual(panes.get("marker"), "2pbp")
        self.assertIsNone(panes["left"])
        self.assertNotEqual(panes.get("left"), 0x10)
        self.assertFalse(data.get("paneSourcesLive"))
        self.assertTrue(data.get("paneSourcesEstimated"))
        self.assertFalse(panes.get("live"))
        self.assertTrue(panes.get("estimated"))

        cfg = self.dir / "panes.json"
        cfg.write_text(json.dumps({"paneSources": {"left": 0x10, "right": 0x00}}), encoding="utf-8")
        proc = self.run_ctl(
            "status", "--json",
            extra_env={"G95NC_CONFIG": str(cfg), "MOCK_DDCUTIL_TERSE": "live"},
            check=True,
        )
        data = self.json_out(proc)
        panes = data["paneSources"]
        self.assertEqual(panes["raw"], 0x1001)
        self.assertEqual(panes["left"], 0x10)
        self.assertEqual(panes["labels"]["left"], "DisplayPort")
        self.assertFalse(data.get("paneSourcesLive"))
        self.assertTrue(data.get("paneSourcesEstimated"))

    def test_qml_audit_contracts(self) -> None:
        service = (ROOT / "Service.qml").read_text(encoding="utf-8")
        popup = (ROOT / "ui" / "PopupBody.qml").read_text(encoding="utf-8")
        self.assertIn("property bool mutating", service)
        self.assertIn("property bool polling", service)
        self.assertIn("syncBusyFlags", service)
        self.assertIn("mutateAttempt", service)
        self.assertIn("interval: 600", service)
        self.assertIn('errCode === "busy"', service)
        self.assertIn("hasGoodStatus", service)
        self.assertIn("controlsEnabled: !!service", popup)
        self.assertNotIn("controlsEnabled: !!(service && !service.mutating)", popup)
        self.assertNotIn("controlsEnabled: !!(service && !service.busy)", popup)
        self.assertNotIn("pointCursor", popup)
        self.assertNotIn("onHovered", popup)
        self.assertIn("pendingDomains", service)
        self.assertIn("coalesceMutation", service)
        self.assertIn("applyOptimistic", service)
        self.assertIn("mergeStatus", service)
        self.assertIn("popoverOpen", service)
        self.assertIn("colorHintVisible", popup)
        self.assertIn("last set", popup)
        apply_bus = popup.split("function applyBus", 1)[-1].split("function nudgeColor", 1)[0]
        self.assertNotIn("n > 0", apply_bus)
        self.assertIn("persistBus(n)", apply_bus)

    def test_parse_live_ddcutil_terse_cnc_and_snc(self) -> None:
        cases = (
            (0xF8, "VCP F8 CNC x00 x11 x00 x01", 0x0001, 0x0011),
            (0xF9, "VCP F9 CNC x00 x05 x00 x00", 0x0000, 0x0005),
            (0xFA, "VCP FA CNC x00 x33 x00 xfd", 0x00FD, 0x0033),
            (0xE2, "VCP E2 CNC x00 x7f x39 x01", 0x3901, 0x007F),
            (0xE3, "VCP E3 CNC x51 x51 x10 x01", 0x1001, 0x5151),
            (0xE8, "VCP E8 CNC x00 x02 x00 x00", 0x0000, 0x0002),
            (0x60, "VCP 60 SNC x0f", 0x0F, 0),
        )
        for code, line, current, maximum in cases:
            parsed = CTL_MOD.parse_getvcp(line, code)
            self.assertEqual(parsed, (current, maximum), line)
            parsed_0x = CTL_MOD.parse_getvcp(line.replace(" x", " 0x"), code)
            self.assertEqual(parsed_0x, (current, maximum), f"0x-prefixed {line}")

        # Generic terse must keep working for C / SNC forms.
        self.assertEqual(CTL_MOD.parse_getvcp("VCP E2 C 14593 127", 0xE2), (14593, 127))
        self.assertEqual(CTL_MOD.parse_getvcp("VCP 60 SNC x0f", 0x60), (0x0F, 0))

        # Partial / malformed CNC must not silently return mh as current.
        self.assertIsNone(CTL_MOD.parse_getvcp("VCP F8 CNC x00 x11", 0xF8))
        self.assertIsNone(CTL_MOD.parse_getvcp("VCP F8 CNC x00 x11 x00", 0xF8))
        self.assertIsNone(CTL_MOD.parse_getvcp("VCP E2 CNC x00 x7f", 0xE2))
        self.assertNotEqual(CTL_MOD.parse_getvcp("VCP F8 CNC x00 x11 x00 x01", 0xF8), (0x00, 0x11))

    def test_status_live_terse_and_fa_sentinel(self) -> None:
        proc = self.run_ctl("status", "--json", extra_env={"MOCK_DDCUTIL_TERSE": "live"}, check=True)
        data = self.json_out(proc)
        self.assertEqual(data["layout"]["raw"], 0x3901)
        self.assertEqual(data["layout"]["family"], "2pbp")
        self.assertEqual(data["layout"]["label"], "2-way PBP")
        self.assertEqual(data["paneSources"]["raw"], 0x1001)
        self.assertEqual(data["paneSources"].get("marker"), "2pbp")
        self.assertEqual(data["audio"]["raw"], 0)
        self.assertEqual(data["input"]["raw"], 0x0F)
        lighting = data["lighting"]
        self.assertEqual(lighting["power"], 1)
        self.assertEqual(lighting["powerLabel"], "Manual")
        self.assertEqual(lighting["effect"], 0)
        self.assertEqual(lighting["effectLabel"], "Aurora")
        self.assertIsNone(lighting["color"])
        self.assertFalse(lighting["colorApplicable"])

        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 0xFD, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", check=True)
        lighting = self.json_out(proc)["lighting"]
        self.assertEqual(lighting["effect"], 3)
        self.assertIsNone(lighting["color"])
        self.assertFalse(lighting["colorApplicable"])

        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 52, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", check=True)
        lighting = self.json_out(proc)["lighting"]
        self.assertIsNone(lighting["color"])
        self.assertFalse(lighting["colorApplicable"])

        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", check=True)
        lighting = self.json_out(proc)["lighting"]
        self.assertEqual(lighting["color"], 8)
        self.assertTrue(lighting["colorApplicable"])

    def test_detect_sam_73d3(self) -> None:
        proc = self.run_ctl("detect", "--json", extra_env={"MOCK_DDCUTIL_DETECT": "sam73d3"}, check=True)
        data = self.json_out(proc)
        self.assertTrue(data["ok"])
        mon = data["monitor"]
        self.assertEqual(mon["bus"], 12)
        self.assertEqual(mon["mfg"], "SAM")
        self.assertEqual(mon["product"], 0x73D3)
        self.assertEqual(mon["pnp"], "SAM73D3")
        self.assertTrue(mon["is_g95nc"])

        parsed = CTL_MOD.parse_detect(
            "Display 1\n   I2C bus: /dev/i2c-12\n   Mfg id: SAM\n"
            "   Model: Odyssey G95NC\n   Product code: 29651 (0x73d3)\n"
            "   VCP version: 2.2\n"
        )
        self.assertEqual(parsed[0]["product"], 0x73D3)
        self.assertEqual(parsed[0]["pnp"], "SAM73D3")
        self.assertTrue(parsed[0]["is_g95nc"])
        self.assertIn(0x73D3, CTL_MOD.G95NC_PRODUCTS)
        self.assertIn("SAM73D3", CTL_MOD.G95NC_PNP)
        pnp_only = CTL_MOD.is_g95nc({"mfg": "SAM", "pnp": "SAM73D3", "model": "", "product": None, "product_hex": ""})
        self.assertTrue(pnp_only)

    def setvcp_commands(self) -> list[list[str]]:
        return [argv for argv in self.commands() if "setvcp" in argv]

    def getvcp_codes(self) -> list[int]:
        codes = []
        for argv in self.commands():
            if "getvcp" in argv:
                codes.append(int(argv[argv.index("getvcp") + 1], 0))
        return codes

    def test_noverify_on_status_marker_and_lighting_writes(self) -> None:
        self.run_ctl("layout", "single", "--json", check=True)
        layout_cmds = [c for c in self.setvcp_commands() if int(c[c.index("setvcp") + 1], 0) == 0xE2]
        self.assertTrue(layout_cmds)
        self.assertTrue(all("--noverify" in c for c in layout_cmds))

        self.log.write_text("", encoding="utf-8")
        self.run_ctl("pane-input", "left", "dp", "--json", check=True)
        pane_cmds = [c for c in self.setvcp_commands() if int(c[c.index("setvcp") + 1], 0) == 0xE3]
        self.assertTrue(pane_cmds)
        self.assertTrue(all("--noverify" in c for c in pane_cmds))

        for action, value, vcp in (("power", "manual", 0xF8), ("effect", "3", 0xF9), ("color", "12", 0xFA)):
            self.log.write_text("", encoding="utf-8")
            self.run_ctl("lighting", action, value, "--json", check=True)
            cmds = [c for c in self.setvcp_commands() if int(c[c.index("setvcp") + 1], 0) == vcp]
            self.assertTrue(cmds, action)
            self.assertTrue(all("--noverify" in c for c in cmds), action)

    def test_targeted_readback_skips_full_status(self) -> None:
        self.run_ctl("status", "--json", check=True)
        cases = (
            (("lighting", "color", "12"), {0xFA}),
            (("lighting", "effect", "5"), {0xF9, 0xFA}),
            (("lighting", "power", "off"), {0xF8}),
            (("audio", "2"), {0xE8}),
            (("input", "hdmi1"), {0x60}),
        )
        for args, expected in cases:
            self.log.write_text("", encoding="utf-8")
            proc = self.run_ctl(*args, "--json", check=True)
            data = self.json_out(proc)
            self.assertTrue(data["ok"])
            self.assertTrue(data.get("partial"))
            cmds = self.commands()
            self.assertFalse(any("detect" in c for c in cmds), args)
            reads = self.getvcp_codes()
            allowed = set(expected) | {0xF8, 0xF9, 0xE2}
            self.assertTrue(set(reads).issubset(allowed), f"{args}: {reads}")
            self.assertLess(len(reads), 7, f"{args}: {reads}")
            self.assertNotEqual(sorted(set(reads)), [0x60, 0xE2, 0xE3, 0xE8, 0xF8, 0xF9, 0xFA])

        self.log.write_text("", encoding="utf-8")
        self.run_ctl("lighting", "color", "18", "--json", check=True)
        cmds = self.commands()
        set_at = max(i for i, c in enumerate(cmds) if "setvcp" in c)
        after = [c for c in cmds[set_at + 1 :] if "getvcp" in c]
        self.assertGreaterEqual(len(after), 1)
        self.assertLessEqual(len(after), 2)
        self.assertFalse(any("detect" in c for c in cmds))

    def test_i2c_bus_cache_and_redetect_fallback(self) -> None:
        cfg = self.dir / "cache.json"
        proc = self.run_ctl("status", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        self.assertEqual(self.json_out(proc)["bus"], 7)
        saved = json.loads(cfg.read_text(encoding="utf-8"))
        self.assertEqual(saved.get("cachedBus"), 7)
        self.assertTrue(any("detect" in c for c in self.commands()))

        self.log.write_text("", encoding="utf-8")
        proc = self.run_ctl("status", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        self.assertEqual(self.json_out(proc)["layout"]["family"], "single")
        self.assertFalse(any("detect" in c for c in self.commands()))
        buses = [c[c.index("--bus") + 1] for c in self.commands() if "--bus" in c]
        self.assertTrue(buses)
        self.assertTrue(all(b == "7" for b in buses))

        cfg.write_text(json.dumps({"cachedBus": 99}), encoding="utf-8")
        self.log.write_text("", encoding="utf-8")
        proc = self.run_ctl(
            "status", "--json",
            extra_env={"G95NC_CONFIG": str(cfg), "MOCK_DDCUTIL_REQUIRE_BUS": "7"},
            check=True,
        )
        self.assertEqual(self.json_out(proc)["bus"], 7)
        self.assertTrue(any("detect" in c for c in self.commands()))
        saved = json.loads(cfg.read_text(encoding="utf-8"))
        self.assertEqual(saved.get("cachedBus"), 7)

        proc = self.run_ctl("config", "--set-bus", "0", "--json", extra_env={"G95NC_CONFIG": str(cfg)}, check=True)
        saved = json.loads(cfg.read_text(encoding="utf-8"))
        self.assertEqual(saved.get("bus"), 0)
        self.assertNotIn("cachedBus", saved)

    def test_partial_status_merge_keeps_valid_fields(self) -> None:
        previous = {
            "layout": {"family": "2pbp", "command": 0x03, "label": "2-way 50/50", "raw": 0x3901},
            "lighting": {"power": 1, "effect": 3, "color": 8, "colorApplicable": True, "coresync": False},
            "audio": {"raw": 0, "pane": 0, "label": "Left / main"},
            "input": {"raw": 0x0F, "label": "DisplayPort"},
            "paneSources": {"left": 0x10, "right": 0x00, "labels": {"left": "DisplayPort", "right": "HDMI 1"}},
        }
        incoming = {
            "layout": {"family": "unknown", "command": None, "label": "Unknown", "raw": None},
            "lighting": {"power": None, "effect": None, "color": None, "colorApplicable": False, "coresync": False},
            "audio": {"raw": None, "pane": None, "label": None},
            "input": {"raw": None, "label": None},
            "paneSources": {"left": None, "right": None, "raw": None, "labels": {}},
        }
        merged = CTL_MOD.merge_status(previous, incoming)
        self.assertEqual(merged["layout"]["family"], "2pbp")
        self.assertEqual(merged["layout"]["command"], 0x03)
        self.assertEqual(merged["lighting"]["power"], 1)
        self.assertEqual(merged["lighting"]["effect"], 3)
        self.assertEqual(merged["lighting"]["color"], 8)
        self.assertEqual(merged["audio"]["pane"], 0)
        self.assertEqual(merged["input"]["raw"], 0x0F)
        self.assertEqual(merged["paneSources"]["left"], 0x10)
        self.assertEqual(merged["paneSources"]["right"], 0x00)

        pending = CTL_MOD.merge_status(previous, {"lighting": {"power": 1, "effect": 5, "color": 12, "colorApplicable": True}}, {"color": True})
        self.assertEqual(pending["lighting"]["color"], 8)

        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 3, "fa": 8, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("status", "--json", extra_env={"MOCK_DDCUTIL_FAIL_VCP": "fa"}, check=True)
        lighting = self.json_out(proc)["lighting"]
        self.assertIsNone(lighting["color"])
        recovered = CTL_MOD.merge_status(previous, self.json_out(proc))
        self.assertEqual(recovered["lighting"]["color"], 8)
        self.assertEqual(recovered["lighting"]["effect"], 3)

    def test_color_pick_switches_non_color_effect_and_blocks_coresync(self) -> None:
        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 0, "fa": 0xFD, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("lighting", "color", "18", "--json", check=True)
        data = self.json_out(proc)
        writes = self.setvcp_writes()
        self.assertIn((0xF9, 0x03), writes)
        self.assertIn((0xFA, 0x12), writes)
        self.assertLess(writes.index((0xF9, 0x03)), writes.index((0xFA, 0x12)))
        self.assertEqual(data["lighting"]["effect"], 3)
        self.assertEqual(data["lighting"]["color"], 18)
        self.assertTrue(data.get("switchedEffect"))

        self.log.write_text("", encoding="utf-8")
        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 1, "f9": 4, "fa": 0xFD, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("lighting", "color", "4", "--json", check=True)
        writes = self.setvcp_writes()
        self.assertEqual(writes[0], (0xF9, 0x03))
        self.assertIn((0xFA, 0x04), writes)

        self.log.write_text("", encoding="utf-8")
        self.state.write_text(json.dumps({
            "e2": 0x3900, "e3": 0x1000, "e8": 0, "60": 0x0F,
            "f8": 3, "f9": 3, "fa": 8, "layout_cmd": 0x00,
        }), encoding="utf-8")
        proc = self.run_ctl("lighting", "color", "8", "--json")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.json_out(proc)["code"], "coresync")
        self.assertEqual(self.setvcp_writes(), [])
        proc = self.run_ctl("lighting", "effect", "5", "--json")
        self.assertNotEqual(proc.returncode, 0)
        self.assertEqual(self.setvcp_writes(), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
