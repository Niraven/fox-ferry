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


class InputReconnectTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-reconnect-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.log = self.root / "systemctl.log"
        self.systemctl = self.bin / "systemctl"
        self.systemctl.write_text(
            "#!/bin/sh\n"
            "printf '%s\\n' \"$*\" >> \"$SYSTEMCTL_LOG\"\n"
            "exit \"${SYSTEMCTL_EXIT:-0}\"\n"
        )
        self.systemctl.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": f"{self.bin}:{os.environ.get('PATH', '')}",
            "SYSTEMCTL_LOG": str(self.log),
            "WAYLAND_DISPLAY": "wayland-test",
        }

    def request(self, exit_code="0"):
        self.env["SYSTEMCTL_EXIT"] = exit_code
        result = subprocess.run(
            [sys.executable, RECEIVER],
            input=json.dumps({"version": 1, "action": "input-reconnect"}).encode(),
            capture_output=True, env=self.env, check=True, timeout=10,
        )
        return json.loads(result.stdout)

    def test_reconnect_restarts_the_input_unit(self):
        answer = self.request()
        self.assertTrue(answer["ok"], answer)
        self.assertEqual(self.log.read_text().strip(),
                         "--user restart -- citadel-waynergy.service")

    def test_reconnect_reports_a_failure(self):
        answer = self.request("1")
        self.assertFalse(answer["ok"], answer)
        self.assertIn("Could not reconnect", answer["error"])


if __name__ == "__main__":
    unittest.main()
