"""Exercise the same receiver protocol used by both compact panels."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


RECEIVER = Path(__file__).resolve().parents[1] / "peer/desktop_link_peer.py"


class TypingTests(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        root = Path(home.name)
        self.option = root / ".config/waynergy/tap_letters"
        self.option.parent.mkdir(parents=True)
        self.option.write_text("true\n")
        self.log = root / "calls"
        self.env = dict(HOME=home.name, PATH=f"{root}:/usr/bin:/bin",
                        WAYLAND_DISPLAY="test", HANDOFF_FOX_INPUT_UNIT="test-waynergy.service")
        ctl = root / "systemctl"
        ctl.write_text('#!/bin/sh\necho "$*" >> "$HOME/calls"\nexit "${FAIL:-0}"\n')
        ctl.chmod(0o755)

    def request(self, **options):
        data = {"version": 1, "action": "input-typing", **options}
        run = subprocess.run([sys.executable, RECEIVER], env=self.env, input=json.dumps(data),
                             text=True, capture_output=True, timeout=5, check=True)
        return json.loads(run.stdout)

    def test_only_changed_setting_requests_a_conditional_restart(self):
        self.assertEqual(self.request(), dict(version=1, ok=True, supported=True, enabled=True))
        self.assertTrue(self.request(enabled=True)["enabled"])
        self.assertFalse(self.log.exists())
        self.assertFalse(self.request(enabled=False)["enabled"])
        self.assertEqual(self.option.read_text(), "false\n")
        self.assertEqual(self.log.read_text(), "--user try-restart -- test-waynergy.service\n")
        self.assertTrue(self.request(enabled=True)["enabled"])

    def test_rejects_coercion_and_restores_original_on_failure(self):
        for invalid in (None, 1, "false", []):
            self.assertFalse(self.request(enabled=invalid)["ok"])
        self.assertFalse(self.log.exists())
        self.env["FAIL"] = "1"
        self.assertFalse(self.request(enabled=False)["ok"])
        self.assertEqual(self.option.read_text(), "true\n")

    def test_unmanaged_or_shadowed_settings_are_left_alone(self):
        other = self.option.with_name("original")
        self.option.rename(other)
        self.assertFalse(self.request()["supported"])
        self.assertFalse(self.request(enabled=True)["ok"])
        self.option.symlink_to(other)
        self.assertFalse(self.request(enabled=False)["ok"])
        self.assertTrue(self.option.is_symlink())
        self.assertEqual(other.read_text(), "true\n")
        other.replace(self.option)
        self.option.with_name("config.ini").write_text("tap_letters = false\n")
        self.assertFalse(self.request()["supported"])
        self.assertFalse(self.request(enabled=False)["ok"])
        self.assertFalse(self.log.exists())
