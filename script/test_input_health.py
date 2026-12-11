#!/usr/bin/env python3
"""Check the receiver's input-health action against fake systemctl, ss, and pgrep."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


RECEIVER = Path(__file__).resolve().parents[1] / "peer" / "desktop_link_peer.py"

FAKE_SYSTEMCTL = """#!/bin/sh
printf '%s\\n' "$*" >> "$SYSTEMCTL_LOG"
case " $* " in
  *" list-units "*)
    if [ -n "$SYSTEMCTL_UNITS" ]; then printf '%s\\n' "$SYSTEMCTL_UNITS"; fi
    exit "${SYSTEMCTL_LIST_EXIT:-0}"
    ;;
  *" show "*)
    printf 'ActiveState=%s\\n' "${SYSTEMCTL_ACTIVE:-inactive}"
    printf 'MainPID=%s\\n' "${SYSTEMCTL_PID:-0}"
    exit "${SYSTEMCTL_SHOW_EXIT:-0}"
    ;;
  *) exit 0 ;;
esac
"""

FAKE_SS = """#!/bin/sh
printf '%s\\n' "$*" >> "$SS_LOG"
if [ -n "$SS_OUTPUT" ]; then printf '%s\\n' "$SS_OUTPUT"; fi
exit "${SS_EXIT:-0}"
"""

FAKE_PGREP = """#!/bin/sh
printf '%s\\n' "$*" >> "$PGREP_LOG"
case " $* " in
  *" -x "*)
    if [ -n "$PGREP_EXACT" ]; then printf '%s\\n' "$PGREP_EXACT"; exit 0; fi
    exit 1
    ;;
  *)
    if [ -n "$PGREP_FUZZY" ]; then printf '%s\\n' "$PGREP_FUZZY"; exit 0; fi
    exit 1
    ;;
esac
"""


class InputHealthTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-health-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.systemctl_log = self.root / "systemctl.log"
        self.ss_log = self.root / "ss.log"
        self.pgrep_log = self.root / "pgrep.log"
        for name, body in (("systemctl", FAKE_SYSTEMCTL), ("ss", FAKE_SS), ("pgrep", FAKE_PGREP)):
            tool = self.bin / name
            tool.write_text(body)
            tool.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": f"{self.bin}:{os.environ.get('PATH', '')}",
            "SYSTEMCTL_LOG": str(self.systemctl_log),
            "SS_LOG": str(self.ss_log),
            "PGREP_LOG": str(self.pgrep_log),
            "WAYLAND_DISPLAY": "wayland-test",
        }
        for name in ("HANDOFF_FOX_INPUT_UNIT", "SYSTEMCTL_UNITS", "SYSTEMCTL_ACTIVE",
                     "SYSTEMCTL_PID", "SYSTEMCTL_LIST_EXIT", "SYSTEMCTL_SHOW_EXIT",
                     "SS_OUTPUT", "SS_EXIT", "PGREP_EXACT", "PGREP_FUZZY"):
            self.env.pop(name, None)

    def without_systemctl(self):
        """A PATH that keeps ss and pgrep but cannot resolve systemctl anywhere."""
        masked = self.root / "masked"
        masked.mkdir(exist_ok=True)
        for name in ("ss", "pgrep"):
            link = masked / name
            if not link.exists():
                link.symlink_to(self.bin / name)
        # Only the masked directory: a real /usr/bin/systemctl must stay unreachable.
        self.env["PATH"] = str(masked)
        self.assertFalse((masked / "systemctl").exists())

    def request(self, **values):
        self.env.update({key: value for key, value in values.items() if value is not None})
        for key, value in values.items():
            if value is None:
                self.env.pop(key, None)
        result = subprocess.run(
            [sys.executable, RECEIVER],
            input=json.dumps({"version": 1, "action": "input-health"}).encode(),
            capture_output=True, env=self.env, check=True, timeout=10,
        )
        return json.loads(result.stdout)

    def test_health_reports_a_connected_unit(self):
        answer = self.request(
            SYSTEMCTL_UNITS=("citadel-hermes.service loaded active running Hermes\n"
                             "citadel-waynergy.service loaded active running Waynergy"),
            SYSTEMCTL_ACTIVE="active",
            SYSTEMCTL_PID="4242",
            SS_OUTPUT=("ESTAB 0 0 127.0.0.1:24800 127.0.0.1:52344 "
                       'users:(("waynergy",pid=4242,fd=7))'),
            PGREP_EXACT="4242",
        )
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(set(answer), {"version", "ok", "unit", "active", "mainPID",
                                       "socket", "waynergy"})
        self.assertEqual(answer["unit"], "citadel-waynergy.service")
        self.assertIs(answer["active"], True)
        self.assertEqual(answer["mainPID"], 4242)
        self.assertIs(answer["socket"], True)
        self.assertIs(answer["waynergy"], True)

    def test_health_reports_a_differently_named_waynergy_unit(self):
        answer = self.request(
            SYSTEMCTL_UNITS=("citadel-hermes.service loaded active running Hermes\n"
                             "handoff-waynergy@lab.service loaded active running Waynergy"),
            SYSTEMCTL_ACTIVE="active",
            SYSTEMCTL_PID="5151",
            PGREP_FUZZY="/usr/bin/waynergy --daemon",
        )
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(answer["unit"], "handoff-waynergy@lab.service")
        self.assertIs(answer["active"], True)
        self.assertEqual(answer["mainPID"], 5151)
        self.assertIs(answer["waynergy"], True)
        self.assertIs(answer["socket"], False)

    def test_health_matches_the_socket_by_pid(self):
        answer = self.request(
            SYSTEMCTL_UNITS="citadel-waynergy.service loaded active running Waynergy",
            SYSTEMCTL_ACTIVE="active",
            SYSTEMCTL_PID="6161",
            # A wrapper keeps the unit's pid but not the process name.
            SS_OUTPUT=("ESTAB 0 0 127.0.0.1:24800 127.0.0.1:52345 "
                       'users:(("gliff-client",pid=6161,fd=3))'),
        )
        self.assertTrue(answer["ok"], answer)
        self.assertIs(answer["socket"], True)
        self.assertIs(answer["waynergy"], False)

    def test_health_reports_an_inactive_unit(self):
        answer = self.request(
            SYSTEMCTL_UNITS="citadel-waynergy.service loaded active running Waynergy",
            SYSTEMCTL_ACTIVE="inactive",
            SYSTEMCTL_PID="0",
        )
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(answer["unit"], "citadel-waynergy.service")
        self.assertIs(answer["active"], False)
        self.assertIsNone(answer["mainPID"])
        self.assertIs(answer["socket"], False)
        self.assertIs(answer["waynergy"], False)

    def test_health_honours_an_explicit_unit(self):
        answer = self.request(HANDOFF_FOX_INPUT_UNIT="handoff-waynergy@{lab}.service",
                              SYSTEMCTL_ACTIVE="active", SYSTEMCTL_PID="7373")
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(answer["unit"], "handoff-waynergy@{lab}.service")
        self.assertEqual(answer["mainPID"], 7373)
        log = self.systemctl_log.read_text()
        self.assertNotIn("list-units", log)
        self.assertIn("--user show -p ActiveState -p MainPID -- handoff-waynergy@{lab}.service", log)

    def test_health_stays_honest_without_systemctl(self):
        self.request(SYSTEMCTL_UNITS="citadel-waynergy.service loaded active running Waynergy",
                     SYSTEMCTL_ACTIVE="active", SYSTEMCTL_PID="8484", PGREP_EXACT="8484")
        self.without_systemctl()
        answer = self.request()
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(answer["unit"], "citadel-waynergy.service")
        self.assertIs(answer["active"], False)
        self.assertIsNone(answer["mainPID"])
        self.assertIs(answer["socket"], False)
        self.assertIs(answer["waynergy"], True)

    def test_health_tolerates_failing_tools(self):
        answer = self.request(
            SYSTEMCTL_SHOW_EXIT="1",
            SS_EXIT="1",
            SS_OUTPUT=('ESTAB 0 0 127.0.0.1:24800 127.0.0.1:52346 '
                       'users:(("waynergy",pid=999,fd=2))'),
        )
        self.assertTrue(answer["ok"], answer)
        self.assertIs(answer["active"], False)
        self.assertIsNone(answer["mainPID"])
        self.assertIs(answer["socket"], False)

    def test_health_survives_missing_probes(self):
        self.without_systemctl()
        (self.root / "masked" / "ss").unlink()
        (self.root / "masked" / "pgrep").unlink()
        answer = self.request()
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(answer["unit"], "citadel-waynergy.service")
        self.assertIs(answer["active"], False)
        self.assertIs(answer["socket"], False)
        self.assertIs(answer["waynergy"], False)


if __name__ == "__main__":
    unittest.main()
