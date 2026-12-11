#!/usr/bin/env python3
"""Check the tray's input unit resolution without starting GTK or systemd."""

import importlib.util
import os
from pathlib import Path
import subprocess
import unittest
from unittest import mock


MODULE = Path(__file__).resolve().parents[1] / "omarchy" / "desktop_link.py"
specification = importlib.util.spec_from_file_location("desktop_link", MODULE)
desktop_link = importlib.util.module_from_spec(specification)
specification.loader.exec_module(desktop_link)


class InputUnitTests(unittest.TestCase):
    def setUp(self):
        self.env = mock.patch.dict(os.environ, {}, clear=False)
        self.env.start()
        self.addCleanup(self.env.stop)
        os.environ.pop("HANDOFF_FOX_INPUT_UNIT", None)

    def listed(self, units):
        return subprocess.CompletedProcess([], 0, "\n".join(units) + "\n", "")

    def test_explicit_valid_unit_wins_without_listing(self):
        os.environ["HANDOFF_FOX_INPUT_UNIT"] = "handoff-waynergy@lab.service"
        with mock.patch.object(desktop_link, "command") as command:
            self.assertEqual(desktop_link.input_unit(), "handoff-waynergy@lab.service")
            command.assert_not_called()

    def test_invalid_override_falls_back_to_the_running_unit(self):
        os.environ["HANDOFF_FOX_INPUT_UNIT"] = "../../etc/passwd"
        with mock.patch.object(desktop_link, "command",
                               return_value=self.listed(["citadel-waynergy.service loaded active running"])):
            self.assertEqual(desktop_link.input_unit(), "citadel-waynergy.service")

    def test_exact_unit_beats_a_fuzzy_match(self):
        with mock.patch.object(desktop_link, "command",
                               return_value=self.listed([
                                   "lab-waynergy.service loaded active running",
                                   "citadel-waynergy.service loaded active running",
                               ])):
            self.assertEqual(desktop_link.input_unit(), "citadel-waynergy.service")

    def test_fuzzy_waynergy_unit_is_used(self):
        with mock.patch.object(desktop_link, "command",
                               return_value=self.listed(["lab-waynergy.service loaded active running"])):
            self.assertEqual(desktop_link.input_unit(), "lab-waynergy.service")

    def test_no_systemd_answer_uses_the_default(self):
        with mock.patch.object(desktop_link, "command",
                               return_value=self.listed([])):
            self.assertEqual(desktop_link.input_unit(), "citadel-waynergy.service")


if __name__ == "__main__":
    unittest.main()
