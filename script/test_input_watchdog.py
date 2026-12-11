#!/usr/bin/env python3
"""Check the input watchdog installer and the tray doctor against fake tools.

Every test points HOME and XDG_CONFIG_HOME at a temporary directory and puts a
stand-in systemctl, ss, and pgrep first on PATH. Nothing here reads or changes
the machine's real input service.
"""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]
WATCHDOG = REPO / "script/install_input_watchdog.sh"
TRAY = REPO / "omarchy/desktop_link.py"

DROPIN = """[Service]
Restart=always
RestartSec=2
RuntimeMaxSec=12h
"""

FAKE_SYSTEMCTL = """#!/usr/bin/env python3
import os
import sys

args = sys.argv[1:]
log = os.environ.get("SYSTEMCTL_LOG")
if log:
    with open(log, "a", encoding="utf-8") as handle:
        handle.write(" ".join(args) + "\\n")
if args[:2] == ["--user", "list-units"]:
    units = os.environ.get("SYSTEMCTL_UNITS")
    if units:
        with open(units, encoding="utf-8") as handle:
            sys.stdout.write(handle.read())
    sys.exit(int(os.environ.get("SYSTEMCTL_LIST_EXIT", "0")))
if args[:2] == ["--user", "daemon-reload"]:
    sys.exit(int(os.environ.get("SYSTEMCTL_RELOAD_EXIT", "0")))
if args[:2] == ["--user", "show"]:
    key = "SYSTEMCTL_LIMITS" if "RuntimeMaxUSec" in args else "SYSTEMCTL_STATE"
    path = os.environ.get(key)
    if path:
        with open(path, encoding="utf-8") as handle:
            sys.stdout.write(handle.read())
    sys.exit(0)
sys.exit(0)
"""

FAKE_SS = """#!/usr/bin/env python3
import os
import sys

if "sport = :24800" in sys.argv[1:]:
    sys.stdout.write(os.environ.get("SS_LISTEN", ""))
else:
    sys.stdout.write(os.environ.get("SS_ESTABLISHED", ""))
sys.exit(0)
"""

FAKE_PGREP = """#!/usr/bin/env python3
import os
import sys

if os.environ.get("PGREP_EXIT", "0") == "0":
    sys.stdout.write("123\\n")
    sys.exit(0)
sys.exit(1)
"""


class FakeTools(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-input-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.home.mkdir()
        self.log = self.root / "systemctl.log"
        self.units_file = self.root / "units.txt"
        self.write_tool("systemctl", FAKE_SYSTEMCTL)
        self.env = {
            "HOME": str(self.home),
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "SYSTEMCTL_LOG": str(self.log),
            "SYSTEMCTL_UNITS": str(self.units_file),
        }

    def write_tool(self, name, text):
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def running_units(self, *names):
        self.units_file.write_text("".join(f"{name} loaded active running test\n" for name in names))

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def dropin(self, unit):
        return Path(self.env["XDG_CONFIG_HOME"]) / "systemd/user" / f"{unit}.d/fox-ferry-runtime.conf"

    def run_watchdog(self, *args, **overrides):
        return subprocess.run(
            ["bash", str(WATCHDOG), *args], env=self.env | overrides,
            capture_output=True, text=True, timeout=30,
        )


class WatchdogTests(FakeTools):
    def test_prefers_the_citadel_unit(self):
        self.running_units("other-waynergy.service", "citadel-waynergy.service")
        run = self.run_watchdog()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.dropin("citadel-waynergy.service").read_text(), DROPIN)
        self.assertFalse(self.dropin("other-waynergy.service").exists())

    def test_takes_a_waynergy_unit_when_the_preferred_name_is_absent(self):
        self.running_units("ssh-agent.service", "work-waynergy.service")
        run = self.run_watchdog()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.dropin("work-waynergy.service").read_text(), DROPIN)

    def test_explicit_unit_skips_detection(self):
        self.running_units()
        run = self.run_watchdog("--unit", "lab-waynergy.service")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.dropin("lab-waynergy.service").read_text(), DROPIN)
        self.assertFalse(any("list-units" in call for call in self.calls()))

    def test_reads_the_unit_from_the_environment(self):
        self.running_units()
        run = self.run_watchdog(HANDOFF_FOX_INPUT_UNIT="env-waynergy.service")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.dropin("env-waynergy.service").read_text(), DROPIN)

    def test_no_unit_is_not_a_failure(self):
        self.running_units("ssh-agent.service", "hermes-gateway.service")
        run = self.run_watchdog()
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("Waynergy", run.stdout)
        user_units = Path(self.env["XDG_CONFIG_HOME"]) / "systemd/user"
        self.assertFalse(user_units.exists())
        self.assertFalse(any("daemon-reload" in call for call in self.calls()))

    def test_a_missing_user_systemd_is_not_a_failure(self):
        # systemctl is still on PATH, but the call fails the way a host without
        # a user manager does. Detection treats that as no unit.
        run = self.run_watchdog(SYSTEMCTL_LIST_EXIT="1")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("Waynergy", run.stdout)

    def test_reloads_only_after_writing_and_never_restarts(self):
        self.running_units("citadel-waynergy.service")
        run = self.run_watchdog()
        self.assertEqual(run.returncode, 0, run.stderr)
        calls = self.calls()
        self.assertIn("--user daemon-reload", calls)
        self.assertFalse(any(" restart " in f" {call} " for call in calls), calls)

    def test_second_run_is_idempotent(self):
        self.running_units("citadel-waynergy.service")
        for _ in range(2):
            run = self.run_watchdog()
            self.assertEqual(run.returncode, 0, run.stderr)
        dropin = self.dropin("citadel-waynergy.service")
        self.assertEqual(dropin.read_text(), DROPIN)
        self.assertEqual(self.calls().count("--user daemon-reload"), 1)
        self.assertEqual(list(dropin.parent.glob("fox-ferry-runtime.conf.bak.*")), [])

    def test_backs_up_a_different_drop_in_once(self):
        self.running_units("citadel-waynergy.service")
        dropin = self.dropin("citadel-waynergy.service")
        dropin.parent.mkdir(parents=True)
        dropin.write_text("[Service]\nRuntimeMaxSec=1h\n")
        for _ in range(2):
            run = self.run_watchdog()
            self.assertEqual(run.returncode, 0, run.stderr)
        backups = list(dropin.parent.glob("fox-ferry-runtime.conf.bak.*"))
        self.assertEqual(len(backups), 1, backups)
        self.assertEqual(backups[0].read_text(), "[Service]\nRuntimeMaxSec=1h\n")
        self.assertEqual(dropin.read_text(), DROPIN)
        self.assertEqual(self.calls().count("--user daemon-reload"), 1)

    def test_quiet_writes_without_talking(self):
        self.running_units("citadel-waynergy.service")
        run = self.run_watchdog("--quiet")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(run.stdout, "")
        self.assertEqual(self.dropin("citadel-waynergy.service").read_text(), DROPIN)

    def test_rejects_a_unit_name_that_could_escape_the_user_directory(self):
        run = self.run_watchdog("--unit", "../../evil.service")
        self.assertNotEqual(run.returncode, 0)
        self.assertFalse((Path(self.env["XDG_CONFIG_HOME"]) / "evil.service.d").exists())
        self.assertEqual(self.calls(), [])

    def test_reports_a_failed_reload_but_keeps_the_drop_in(self):
        self.running_units("citadel-waynergy.service")
        run = self.run_watchdog(SYSTEMCTL_RELOAD_EXIT="1")
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("daemon-reload", run.stderr)
        self.assertEqual(self.dropin("citadel-waynergy.service").read_text(), DROPIN)


class DoctorTests(FakeTools):
    def setUp(self):
        super().setUp()
        self.write_tool("ss", FAKE_SS)
        self.write_tool("pgrep", FAKE_PGREP)
        self.state = self.root / "show-state.txt"
        self.limits = self.root / "show-limits.txt"
        self.state.write_text("ActiveState=active\nMainPID=123\n")
        self.limits.write_text("RuntimeMaxUSec=12h\nRestart=always\n")
        self.env |= {
            "SYSTEMCTL_STATE": str(self.state),
            "SYSTEMCTL_LIMITS": str(self.limits),
            "SS_ESTABLISHED": 'ESTAB 0 0 127.0.0.1:24800 127.0.0.1:52000 '
                              'users:(("waynergy",pid=123,fd=7))\n',
            "SS_LISTEN": "LISTEN 0 5 127.0.0.1:24800 0.0.0.0:*\n",
            "PGREP_EXIT": "0",
        }

    def run_tray(self, *args, **overrides):
        return subprocess.run(
            [sys.executable, str(TRAY), *args], env=self.env | overrides,
            capture_output=True, text=True, timeout=30,
        )

    def test_reports_the_connected_input_service(self):
        run = self.run_tray("--doctor")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(json.loads(run.stdout), {
            "unit": "citadel-waynergy.service",
            "active": True,
            "connected": True,
            "waynergy": True,
            "socket": True,
            "runtimeMax": "12h",
            "restart": "always",
        })
        self.assertFalse(any("restart" in call or "daemon-reload" in call for call in self.calls()),
                         "the doctor changed the service")

    def test_reports_a_stalled_input_service(self):
        self.state.write_text("ActiveState=active\nMainPID=123\n")
        run = self.run_tray("--doctor", SS_ESTABLISHED="", SS_LISTEN="", PGREP_EXIT="1")
        self.assertEqual(run.returncode, 0, run.stderr)
        answer = json.loads(run.stdout)
        self.assertTrue(answer["active"])
        self.assertFalse(answer["connected"])
        self.assertFalse(answer["waynergy"])
        self.assertFalse(answer["socket"])

    def test_reports_an_inactive_unit_without_limits(self):
        self.state.write_text("ActiveState=inactive\nMainPID=0\n")
        self.limits.write_text("RuntimeMaxUSec=infinity\nRestart=no\n")
        run = self.run_tray("--doctor", SS_ESTABLISHED="", SS_LISTEN="", PGREP_EXIT="1")
        self.assertEqual(run.returncode, 0, run.stderr)
        answer = json.loads(run.stdout)
        self.assertFalse(answer["active"])
        self.assertFalse(answer["connected"])
        self.assertEqual(answer["runtimeMax"], "infinity")
        self.assertEqual(answer["restart"], "no")

    def test_doctor_is_exclusive_with_status(self):
        run = self.run_tray("--doctor", "--status")
        self.assertNotEqual(run.returncode, 0)


if __name__ == "__main__":
    unittest.main()
