"""Drive the updater with a disposable home, upstream repository and fake OS services."""

import fcntl
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = "https://github.com/Niraven/fox-ferry.git"


class PreviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="preview tests ")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.state = self.home / ".local/state/fox-ferry"
        self.source = self.home / "upstream"
        self.repo = self.home / "working copy"
        self.bin = self.home / "bin"
        self.bin.mkdir()
        self.env = dict(TEST_SYSTEM="Linux", HOME=str(self.home), PATH=f"{self.bin}:/usr/bin:/bin",
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
                        GIT_ALLOW_PROTOCOL="file", REAL_GIT=shutil.which("git"))
        self.git(self.home, "init", "-b", "main", self.source)
        for name in ("script/test_transfer_receipts.py", "script/test_linux_drop.py",
                     "peer/desktop_link_peer.py", "omarchy/desktop_link.py"):
            target = self.source / name
            target.parent.mkdir(exist_ok=True)
            shutil.copyfile(ROOT / name, target)
        (self.source / "assets").mkdir()
        for name in ("TrayFox", "FoxRest", "FoxAlert", "DesktopLink"):
            (self.source / f"assets/{name}.png").write_text(name)
        self.old = self.commit()
        self.git(self.home, "clone", self.source, self.repo)
        self.git(self.repo, "remote", "set-url", "origin", ORIGIN)
        self.peer = self.home / ".local/bin/desktop-link-peer"
        self.peer.parent.mkdir(parents=True)
        self.peer.write_text("previous")
        self.tray = self.peer.with_name("desktop-link")
        self.stub("ps", 'if [ -f "$HOME/processes" ]; then cat "$HOME/processes"; else echo init; fi')
        # Only the fetch transport is replaced. All Git operations run against real objects.
        self.stub("git", f'''if [ "$GIT_ALLOW_PROTOCOL" = https ]; then
  [ "$7" = fetch ]
  [ "${{11}}" = "{ORIGIN}" ]
  export GIT_ALLOW_PROTOCOL=file
  echo fetch >> "$HOME/log"
  exec "$REAL_GIT" "$1" "$2" "$3" "$4" "$5" "$6" fetch "$8" "$9" "${{10}}" "$HOME/upstream" "${{12}}"
fi
exec "$REAL_GIT" "$@"''')

    def stub(self, name, script):
        binary = self.bin / name
        binary.write_text("#!/bin/sh\nset -eu\n" + script + "\n")
        binary.chmod(0o755)

    def git(self, cwd, *args):
        return subprocess.check_output([self.env["REAL_GIT"], "-c", "user.name=Tests",
                                        "-c", "user.email=test@example.org", *args],
                                       cwd=cwd, env=self.env, text=True, stderr=subprocess.PIPE).strip()

    def commit(self):
        self.git(self.source, "add", ".")
        self.git(self.source, "commit", "--allow-empty", "-m", "preview")
        return self.git(self.source, "rev-parse", "HEAD")

    def update(self, action="run", *, ok=True):
        driver = ("import os, platform, runpy, sys; platform.system=lambda: os.environ['TEST_SYSTEM']; "
                  "sys.argv.pop(0); runpy.run_path(sys.argv[0], run_name='__main__')")
        result = subprocess.run([sys.executable, "-B", "-c", driver, ROOT / "script/update_preview.py", action],
                                cwd=self.repo, env=self.env, capture_output=True, text=True, timeout=45)
        self.assertEqual(result.returncode == 0, ok, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def test_linux_fast_forward_preserves_running_tray_and_installs_tested_receiver(self):
        self.tray.write_text("old tray")
        (self.home / "processes").write_text("python3 .local/bin/desktop-link --tray")
        latest = self.commit()
        self.update()
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), latest)
        self.assertEqual(self.peer.read_bytes(), (self.source / "peer/desktop_link_peer.py").read_bytes())
        self.assertEqual(self.tray.read_bytes(), (self.source / "omarchy/desktop_link.py").read_bytes())
        self.assertTrue(os.access(self.peer, os.X_OK))
        self.assertTrue((self.home / ".local/share/desktop-link/FoxAlert.png").is_file())
        self.assertFalse((self.home / ".config/autostart").exists())
        self.assertIn("current", self.update())

    def test_idle_pairing_does_not_block_updates(self):
        sessions = ("python3 .local/bin/desktop-link-peer\n"
                    "ssh -T host .local/bin/desktop-link-peer --watch-clipboard\n"
                    "ssh -N -R 127.0.0.1:24800:127.0.0.1:24800 host")
        commands = self.home / "processes"
        commands.write_text(sessions)
        self.assertIn("current", self.update("check"))
        for active in (" --download ticket", " --queue file sample", " --upload"):
            commands.write_text(sessions + "\npython3 .local/bin/desktop-link-peer" + active)
            self.assertIn("busy", self.update("check"))
        commands.write_text(sessions + " -L 1234:localhost:80")
        self.assertIn("busy", self.update("check"))

    def test_paused_busy_dirty_and_non_main_skip_before_fetch(self):
        self.update("pause")
        self.assertIn("paused", self.update())
        self.update("resume")
        with (self.state / "sync.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("busy", self.update())
        for command in ("python .local/bin/desktop-link-peer --upload-ticket",
                        "ssh -L 127.0.0.1:1234:localhost:80", "mac-gliff --headless", "gliff-server"):
            (self.home / "processes").write_text(command)
            self.assertIn("busy", self.update())
        (self.home / "processes").write_text("init")
        self.git(self.repo, "checkout", "-b", "work")
        self.assertIn("main", self.update())
        self.git(self.repo, "checkout", "main")
        (self.repo / "notes").write_text("keep")
        self.assertIn("dirty", self.update())
        self.git(self.repo, "add", "notes")
        self.assertIn("dirty", self.update())
        self.assertEqual((self.repo / "notes").read_text(), "keep")
        self.assertFalse((self.home / "log").exists())

    def test_unknown_or_rewritten_origin_never_fetches(self):
        for url in (ORIGIN + ".invalid", str(self.source), "git@github.com:Niraven/fox-ferry.git"):
            self.git(self.repo, "remote", "set-url", "origin", url)
            self.assertIn("origin", self.update(ok=False))
        self.git(self.repo, "remote", "set-url", "origin", ORIGIN)
        self.git(self.repo, "config", "url.file:///unexpected.insteadOf", "https://github.com/")
        self.assertIn("origin", self.update(ok=False))
        self.assertFalse((self.home / "log").exists())

    def test_check_divergence_and_offline_keep_checkout_and_install(self):
        latest = self.commit()
        self.assertIn(latest, self.update("check"))
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), self.old)
        self.git(self.repo, "commit", "--allow-empty", "-m", "keep")
        local = self.git(self.repo, "rev-parse", "HEAD")
        self.assertIn("fast-forward", self.update(ok=False))
        self.source.rename(self.home / "offline")
        self.assertIn("fetch", self.update(ok=False))
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), local)
        self.assertEqual(self.peer.read_text(), "previous")

    def test_failed_receiver_test_and_mid_test_edit_do_not_publish(self):
        test = self.source / "script/test_transfer_receipts.py"
        test.write_text('raise RuntimeError("bad candidate")')
        self.commit()
        self.assertIn("test", self.update(ok=False))
        test.write_text(f'from pathlib import Path\nPath({str(self.repo / "work")!r}).write_text("keep")')
        self.commit()
        self.assertIn("dirty", self.update())
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), self.old)
        self.assertEqual(self.peer.read_text(), "previous")
        self.assertFalse(self.tray.exists())

    def mac(self):
        self.env["TEST_SYSTEM"] = "Darwin"
        self.app = self.home / "Applications/Fox Ferry.app"
        (self.app / "Contents").mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "io.github.niraven.handofffox",
        }))
        (self.app / "old").touch()
        self.stub("ditto", '''[ "$1" = -x ] && [ "$2" = -k ]
mkdir -p "$4/Fox Ferry.app/Contents"
cp "$HOME/Applications/Fox Ferry.app/Contents/Info.plist" "$4/Fox Ferry.app/Contents/"
cp "$3" "$4/Fox Ferry.app/new"''')
        self.stub("codesign", 'test ! -f "$HOME/bad-signature"')
        (self.source / "script/check_mac.sh").write_text('test ! -f "$HOME/broken"')
        (self.source / "script/build_and_run.sh").write_text('''set -eu
test "$1" = --package
mkdir dist
echo package > "dist/Fox Ferry.zip"
''')
        return self.commit()

    def test_mac_packages_beside_running_app_and_applies_only_when_quit(self):
        latest = self.mac()
        (self.home / "processes").write_text("/Applications/Fox Ferry.app/Contents/MacOS/DesktopLink")
        (self.home / "broken").touch()
        self.assertIn("Mac", self.update(ok=False))
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), self.old)
        (self.home / "broken").rename(self.home / "repaired")
        self.assertIn("staged", self.update())
        self.assertIn("staged", self.update())
        self.assertIn(latest, self.update("status"))
        self.assertIn("busy", self.update("apply"))
        self.assertTrue((self.app / "old").exists())
        (self.home / "processes").write_text("init")
        (self.home / "bad-signature").touch()
        self.update("apply", ok=False)
        self.assertTrue((self.app / "old").exists())
        (self.home / "bad-signature").rename(self.home / "good-signature")
        self.source.rename(self.home / "offline")
        self.assertIn("installed", self.update("apply"))
        self.assertEqual((self.app / "new").read_text(), "package\n")
        self.assertFalse((self.app / "old").exists())
        self.assertIn(latest, self.update("status"))

    def test_linux_opt_in_uses_private_copy_and_disables(self):
        self.stub("systemctl", 'echo "$@" >> "$HOME/services"')
        self.update("enable")
        units = self.home / ".config/systemd/user"
        timer = units / "fox-ferry-preview.timer"
        self.assertIn("Persistent=true", timer.read_text())
        self.assertIn("--user enable --now fox-ferry-preview.timer", (self.home / "services").read_text())
        service = timer.with_suffix(".service").read_text()
        self.assertIn(str(self.state / "update_preview.py"), service)
        self.assertIn(str(self.repo), service)
        (self.repo / "script/update_preview.py").write_text("raise RuntimeError()")
        self.assertIn("dirty", self.scheduled())
        self.update("disable")
        self.assertIn("--user disable --now fox-ferry-preview.timer", (self.home / "services").read_text())
        self.assertIn("disabled", self.scheduled())
        self.assertFalse((self.home / "log").exists())

    def scheduled(self):
        return subprocess.check_output([sys.executable, self.state / "update_preview.py", "scheduled"],
                                       env=self.env, cwd=self.repo, text=True)

    def test_launch_agent_only_manages_updater(self):
        self.mac()
        self.stub("launchctl", 'echo "$@" >> "$HOME/services"\n[ "$1" != print ]')
        self.update("enable")
        agents = self.home / "Library/LaunchAgents"
        plist, = agents.glob("*.plist")
        agent = plistlib.loads(plist.read_bytes())
        self.assertEqual(agent["WorkingDirectory"], str(self.repo))
        self.assertEqual(agent["ProgramArguments"][-1], "scheduled")
        self.assertGreater(agent["StartInterval"], 0)
        self.assertNotEqual(agent["Label"], "io.github.niraven.handofffox")
        self.update("disable")
        self.assertFalse(plist.exists())
        self.assertIn("bootstrap", (self.home / "services").read_text())
        self.assertIn("disabled", self.update("status"))

    def test_incompatible_receiver_and_linked_tray_leave_previous_install(self):
        # Fast fixture for the separate protocol and rollback checks.
        (self.source / "script/test_transfer_receipts.py").write_text("")
        peer = self.source / "peer/desktop_link_peer.py"
        valid = peer.read_bytes()
        peer.write_text('print(\'{"ok": true, "version": 2}\')')
        self.commit()
        self.assertIn("protocol", self.update(ok=False))
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), self.old)
        peer.write_bytes(valid)
        self.commit()
        self.tray.symlink_to(self.peer)
        self.assertIn("linked", self.update(ok=False))
        self.assertEqual(self.peer.read_text(), "previous")
        self.assertTrue(self.tray.is_symlink())
        self.assertFalse((self.state / "preview-applied").exists())

    def test_mac_refuses_tampered_archive_and_rebuilds(self):
        self.mac()
        self.update()
        (self.state / "Fox Ferry.zip").write_bytes(b"tampered")
        self.update("apply", ok=False)
        self.assertTrue((self.app / "old").exists())
        self.assertIn("staged", self.update())
        self.assertEqual((self.state / "Fox Ferry.zip").read_text(), "package\n")
