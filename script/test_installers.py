#!/usr/bin/env python3
"""Check the three Linux installers into a throwaway home directory.

Nothing here touches the machine it runs on: every installer is pointed at a
temporary HOME, a temporary XDG_DATA_HOME, and a temporary XDG_CONFIG_HOME, and
the commands they expect from the desktop session are stand-ins on PATH.
"""

import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
HYPRELAND_RELOAD = "#!/bin/sh\nexit 0\n"
DROPIN = """[Service]
Restart=always
RestartSec=2
RuntimeMaxSec=12h
"""
# The installers ask systemd what is running. This stand-in answers from a
# file, so the suite never talks to the machine's real user manager.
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
    sys.exit(0)
if args[:2] == ["--user", "show"]:
    state = os.environ.get("SYSTEMCTL_STATE")
    if state:
        with open(state, encoding="utf-8") as handle:
            sys.stdout.write(handle.read())
    sys.exit(0)
sys.exit(0)
"""


class InstallerTestCase(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-install-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        for directory in (self.home, self.bin):
            directory.mkdir()
        self.systemctl_log = self.root / "systemctl.log"
        self.units = self.root / "units.txt"
        self.units.write_text("citadel-waynergy.service loaded active running test\n")
        systemctl = self.bin / "systemctl"
        systemctl.write_text(FAKE_SYSTEMCTL)
        systemctl.chmod(0o755)
        self.env = {
            "HOME": str(self.home),
            "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
            "XDG_DATA_HOME": str(self.home / ".local/share"),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "SYSTEMCTL_LOG": str(self.systemctl_log),
            "SYSTEMCTL_UNITS": str(self.units),
        }

    def run_installer(self, name, **overrides):
        return subprocess.run(
            ["bash", str(REPO / "script" / name)], env=self.env | overrides,
            capture_output=True, text=True, timeout=120,
        )

    def assert_executable(self, path):
        mode = path.stat().st_mode
        self.assertTrue(path.is_file(), f"{path} was not installed")
        self.assertTrue(mode & stat.S_IXUSR, f"{path} is not executable")


class PeerInstallerTests(InstallerTestCase):
    def test_installs_a_receiver_that_answers(self):
        run = self.run_installer("install_peer.sh")
        self.assertEqual(run.returncode, 0, run.stderr)
        installed = self.home / ".local/bin/desktop-link-peer"
        self.assert_executable(installed)
        self.assertEqual(installed.read_bytes(), (REPO / "peer/desktop_link_peer.py").read_bytes())

        reply = subprocess.run(
            ["bash", "-c", ".local/bin/desktop-link-peer"], cwd=self.home, env=self.env,
            input=b'{"version": 1, "action": "pair"}', capture_output=True, timeout=60,
        )
        self.assertEqual(reply.returncode, 0, reply.stderr.decode(errors="replace"))
        self.assertTrue(json.loads(reply.stdout.decode().splitlines()[-1])["ok"])

    def test_runs_twice_without_complaint(self):
        for _ in range(2):
            run = self.run_installer("install_peer.sh")
            self.assertEqual(run.returncode, 0, run.stderr)
        self.assert_executable(self.home / ".local/bin/desktop-link-peer")


class TrayInstallerTests(InstallerTestCase):
    def install(self):
        run = self.run_installer("install_omarchy.sh")
        self.assertEqual(run.returncode, 0, run.stderr)
        return run

    def test_installs_every_file_the_tray_needs(self):
        self.install()
        data = Path(self.env["XDG_DATA_HOME"])
        self.assert_executable(self.home / ".local/bin/desktop-link")
        self.assertEqual((self.home / ".local/bin/desktop-link").read_bytes(),
                         (REPO / "omarchy/desktop_link.py").read_bytes())
        for asset in ("TrayFox.png", "FoxRest.png", "FoxAlert.png"):
            installed = data / "desktop-link" / asset
            self.assertTrue(installed.is_file(), f"{asset} is missing")
            self.assertEqual(installed.read_bytes(), (REPO / "assets" / asset).read_bytes(),
                             f"{asset} is not the file it claims to be")
        icons = list((data / "icons/hicolor/512x512/apps").glob("*.png"))
        self.assertEqual(len(icons), 1, "the tray icon was not installed")
        self.assertEqual(icons[0].read_bytes(), (REPO / "assets/DesktopLink.png").read_bytes())

    def test_writes_a_launcher_and_an_autostart_entry(self):
        self.install()
        data = Path(self.env["XDG_DATA_HOME"])
        config = Path(self.env["XDG_CONFIG_HOME"])
        applications = list((data / "applications").glob("*.desktop"))
        autostart = list((config / "autostart").glob("*.desktop"))
        self.assertEqual(len(applications), 1)
        self.assertEqual(len(autostart), 1)
        for entry in [applications[0], autostart[0]]:
            self.assertEqual(entry.name, "io.github.niraven.handofffox.desktop")
            self.assertIn("Name=Fox Ferry", entry.read_text().splitlines())
        launcher = str(self.home / ".local/bin/desktop-link")
        self.assertIn(f'Exec="{launcher}"', applications[0].read_text())
        self.assertIn(f'Exec="{launcher}" --tray', autostart[0].read_text())
        icon = Path(applications[0].read_text().split("Icon=", 1)[1].splitlines()[0])
        self.assertEqual(len(list((data / "icons/hicolor/512x512/apps").glob(f"{icon.name}.png"))), 1,
                         "the launcher names an icon that was not installed")

    def test_reports_status_after_installing(self):
        run = self.install()
        self.assertEqual(json.loads(run.stdout.strip().splitlines()[-1]),
                         {"active": False, "connected": False})

    def test_installs_the_input_watchdog_limits(self):
        self.install()
        dropin = (Path(self.env["XDG_CONFIG_HOME"])
                  / "systemd/user/citadel-waynergy.service.d/fox-ferry-runtime.conf")
        self.assertTrue(dropin.is_file())
        self.assertEqual(dropin.read_text(), DROPIN)
        self.assertIn("--user daemon-reload", self.systemctl_log.read_text().splitlines())

    def test_skips_the_watchdog_without_a_waynergy_unit(self):
        self.units.write_text("hermes-gateway.service loaded active running test\n")
        run = self.install()
        self.assertNotIn("Waynergy", run.stderr)
        user_units = Path(self.env["XDG_CONFIG_HOME"]) / "systemd/user"
        self.assertFalse(list(user_units.glob("*.service.d")), "a drop-in was written without a unit")
        self.assert_executable(self.home / ".local/bin/desktop-link")

    def test_tray_install_survives_a_watchdog_failure(self):
        # An unsafe override forces the watchdog to exit nonzero. The tray is
        # already installed by then, so the failure must not undo it.
        run = self.run_installer("install_omarchy.sh",
                                 HANDOFF_FOX_INPUT_UNIT="../../etc/passwd")
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertIn("watchdog", run.stderr.lower())
        self.assert_executable(self.home / ".local/bin/desktop-link")
        self.assertFalse((Path(self.env["XDG_CONFIG_HOME"]) / "etc").exists())


class HotkeyInstallerTests(InstallerTestCase):
    def setUp(self):
        super().setUp()
        hypr = Path(self.env["XDG_CONFIG_HOME"]) / "hypr"
        hypr.mkdir(parents=True)
        self.bindings = hypr / "bindings.lua"
        self.bindings.write_text('hl.bind("SUPER + Q", hl.dsp.window.close())\n')
        reload = self.bin / "hyprctl"
        reload.write_text(HYPRELAND_RELOAD)
        reload.chmod(0o755)

    def test_adds_the_binding_once(self):
        for _ in range(2):
            run = self.run_installer("install_hypr_hotkey.sh")
            self.assertEqual(run.returncode, 0, run.stderr)
        module = Path(self.env["XDG_CONFIG_HOME"]) / "hypr/handoff-fox.lua"
        self.assertTrue(module.is_file())
        text = module.read_text()
        self.assertIn("CTRL + ALT + J", text)
        self.assertIn(str(self.home / ".local/bin/desktop-link"), text)
        self.assertEqual(self.bindings.read_text().count('require("hypr.handoff-fox")'), 1,
                         "the binding was added twice")
        self.assertIn('hl.bind("SUPER + Q"', self.bindings.read_text())

    def test_refuses_without_a_hyprland_configuration(self):
        self.bindings.unlink()
        run = self.run_installer("install_hypr_hotkey.sh")
        self.assertNotEqual(run.returncode, 0)

    def test_repeat_tuning_is_scoped_to_the_waynergy_keyboard(self):
        for _ in range(2):
            run = self.run_installer("install_hypr_hotkey.sh")
            self.assertEqual(run.returncode, 0, run.stderr)
        module = self.bindings.with_name("handoff-fox.lua").read_text()
        self.assertEqual(module.count("hl.device("), 1)
        self.assertNotIn("hl.config(", module)
        self.assertRegex(module, r'hl\.device\(\{\s*name = "hl-virtual-keyboard-waynergy",'
                                 r'\s*repeat_delay = 550,\s*repeat_rate = 25,\s*\}\)')


if __name__ == "__main__":
    unittest.main()
