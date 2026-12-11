#!/usr/bin/env python3
"""Check the receiver's input-reconnect action against a fake systemctl."""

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
  *" restart "*)
    exit "${SYSTEMCTL_EXIT:-0}"
    ;;
  *) exit 0 ;;
esac
"""


class InputReconnectTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-reconnect-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "systemctl.log"
        self.systemctl = self.bin / "systemctl"
        self.systemctl.write_text(FAKE_SYSTEMCTL)
        self.systemctl.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": f"{self.bin}:{os.environ.get('PATH', '')}",
            "SYSTEMCTL_LOG": str(self.log),
            "WAYLAND_DISPLAY": "wayland-test",
        }
        self.env.pop("HANDOFF_FOX_INPUT_UNIT", None)

    def request(self, exit_code="0", units="", list_exit="0", unit=None):
        self.env["SYSTEMCTL_EXIT"] = exit_code
        self.env["SYSTEMCTL_UNITS"] = units
        self.env["SYSTEMCTL_LIST_EXIT"] = list_exit
        if unit is None:
            self.env.pop("HANDOFF_FOX_INPUT_UNIT", None)
        else:
            self.env["HANDOFF_FOX_INPUT_UNIT"] = unit
        result = subprocess.run(
            [sys.executable, RECEIVER],
            input=json.dumps({"version": 1, "action": "input-reconnect"}).encode(),
            capture_output=True, env=self.env, check=True, timeout=10,
        )
        return json.loads(result.stdout)

    def restarts(self):
        return [line for line in self.log.read_text().splitlines()
                if line.startswith("--user restart -- ")]

    def test_reconnect_prefers_an_explicit_environment_unit(self):
        answer = self.request(unit="handoff-waynergy@lab.service",
                              units="citadel-waynergy.service loaded active running")
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- handoff-waynergy@lab.service"])
        self.assertNotIn("list-units", self.log.read_text())

    def test_reconnect_ignores_an_empty_environment_override(self):
        answer = self.request(unit="   ",
                              units="citadel-waynergy.service loaded active running Waynergy")
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- citadel-waynergy.service"])

    def test_reconnect_ignores_an_invalid_environment_override(self):
        for bad in ("*", "../evil.service", "waynergy.service/../x", "a b.service", "waynergy"):
            with self.subTest(unit=bad):
                answer = self.request(unit=bad,
                                      units="citadel-waynergy.service loaded active running")
                self.assertTrue(answer["ok"], answer)
                self.assertIn("--user restart -- citadel-waynergy.service", self.log.read_text())
                self.assertNotIn(f"--user restart -- {bad}", self.log.read_text())

    def test_reconnect_uses_the_exact_unit_when_running(self):
        answer = self.request(units=(
            "citadel-hermes.service loaded active running Hermes\n"
            "another-waynergy.service loaded active running Other\n"
            "citadel-waynergy.service loaded active running Waynergy"))
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- citadel-waynergy.service"])

    def test_reconnect_picks_a_differently_named_waynergy_unit(self):
        answer = self.request(units=(
            "citadel-hermes.service loaded active running Hermes\n"
            "handoff-waynergy@nino.service loaded active running Waynergy"))
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- handoff-waynergy@nino.service"])

    def test_reconnect_falls_back_when_no_unit_matches(self):
        answer = self.request(units="citadel-hermes.service loaded active running Hermes")
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- citadel-waynergy.service"])

    def test_reconnect_falls_back_when_the_unit_list_fails(self):
        answer = self.request(units="", list_exit="1")
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.restarts(), ["--user restart -- citadel-waynergy.service"])

    def test_reconnect_reports_a_failure(self):
        answer = self.request(exit_code="1",
                              units="citadel-waynergy.service loaded active running Waynergy")
        self.assertFalse(answer["ok"], answer)
        self.assertIn("Could not reconnect", answer["error"])


if __name__ == "__main__":
    unittest.main()
