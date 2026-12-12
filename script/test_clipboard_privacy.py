#!/usr/bin/env python3
"""Check the clipboard privacy gate against stand-in wl-clipboard tools."""

import base64
from hashlib import sha256
import importlib.util
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
import time
import unittest

PEER = Path(__file__).resolve().parents[1] / "peer/desktop_link_peer.py"
CLEAN_TYPES = "text/plain\ntext/plain;charset=utf-8\n"
HINTS = ("passwordmanagerhint", "org.nspasteboard.concealedtype", "org.nspasteboard.transienttype")
LIMIT = 64 * 1024

WL_COPY = """#!/bin/sh
mime="text/plain;charset=utf-8"
if [ "$1" = "--type" ] && [ -n "$2" ]; then
    mime="$2"
fi
cat > "$STATE/clipboard.bin"
printf '%s\n' "$mime" > "$STATE/types"
touch "$STATE/copied"
"""

WL_PASTE = """#!/bin/sh
if [ "$1" = "--list-types" ]; then
    cat "$STATE/types" 2>/dev/null
    exit 0
fi
if [ "$2" = "--type" ]; then
    test -f "$STATE/hang" && sleep 30
    cat "$STATE/clipboard.bin" 2>/dev/null
    exit 0
fi
if [ "$2" = "--watch" ]; then
    shift 2
    "$@" < /dev/null
    while [ ! -f "$STATE/copied" ]; do sleep 0.05; done
    sleep 0.1
    "$@" < "$STATE/clipboard.bin"
    while [ ! -f "$STATE/changed" ]; do sleep 0.05; done
    "$@" < "$STATE/clipboard.bin"
    exit 0
fi
exit 1
"""


XCLIP = """#!/bin/sh
printf '%s\\n' "$*" >> "$STATE/xclip.calls"
case " $* " in
    *" -out "*) test -f "$STATE/xclip.out" && cat "$STATE/xclip.out" ;;
    *) cat > "$STATE/xclip.in" ;;
esac
"""


def load_peer_module():
    spec = importlib.util.spec_from_file_location("desktop_link_peer_under_test", PEER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class X11ImageClipboardTests(unittest.TestCase):
    """xclip provides the same image clipboard parity as wl-clipboard."""

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-x11-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.state = self.root / "state"
        self.state.mkdir()
        tool = self.bin / "xclip"
        tool.write_text(XCLIP)
        tool.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": os.pathsep.join((str(self.bin), "/bin", "/usr/bin")),
            "DISPLAY": ":99",
            "STATE": str(self.state),
            "XDG_STATE_HOME": str(self.state),
        }
        self.env.pop("WAYLAND_DISPLAY", None)

    def calls(self):
        return (self.state / "xclip.calls").read_text().splitlines()

    def test_put_and_read_image_use_xclip_targets(self):
        peer = load_peer_module()
        png = b"\x89PNG\r\n\x1a\nx11-image-bytes"
        peer.put_clipboard_image(png, self.env)
        self.assertEqual((self.state / "xclip.in").read_bytes(), png)
        self.assertIn("-selection clipboard -t image/png -i", self.calls())

        (self.state / "xclip.out").write_bytes(png)
        self.assertEqual(peer.read_clipboard_image(self.env), png)
        self.assertIn("-selection clipboard -out -target image/png", self.calls())

    def test_pair_reports_the_x11_mode(self):
        run = subprocess.run(
            [sys.executable, str(PEER)], env=self.env, capture_output=True, timeout=20,
            input=json.dumps({"version": 1, "action": "pair"}).encode(),
        )
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        reply = json.loads(run.stdout)
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(reply["clipboardMode"], "x11")
        self.assertTrue(reply["clipboardAvailable"])
        self.assertFalse(reply["clipboardImageAvailable"])


class ClipboardPrivacyTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-clip-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.state = self.root / "state"
        self.state.mkdir()
        for name, body in (("wl-copy", WL_COPY), ("wl-paste", WL_PASTE)):
            tool = self.bin / name
            tool.write_text(body)
            tool.chmod(0o755)
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "WAYLAND_DISPLAY": "wayland-stand-in",
            "STATE": str(self.state),
        }
        self.env.pop("DISPLAY", None)
        self.set_types(CLEAN_TYPES)
        self.set_clipboard(b"")

    def set_types(self, types):
        (self.state / "types").write_text(types)

    def set_clipboard(self, body):
        (self.state / "clipboard.bin").write_bytes(body)

    def request(self, action, **fields):
        run = subprocess.run(
            [sys.executable, str(PEER)], env=self.env, capture_output=True, timeout=20,
            input=json.dumps({"version": 1, "action": action, **fields}).encode(),
        )
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        return json.loads(run.stdout)

    def test_clipboard_get_refuses_every_sensitivity_hint(self):
        self.set_clipboard(b"hunter2")
        clean = self.request("clipboard-get")
        self.assertTrue(clean["ok"], clean)
        self.assertEqual(clean["text"], "hunter2")
        for hint in HINTS:
            with self.subTest(hint=hint):
                self.set_types(CLEAN_TYPES + hint + "\n")
                reply = self.request("clipboard-get")
                self.assertFalse(reply["ok"], reply)
                self.assertIn("sensitive", reply["error"])
        self.set_types(CLEAN_TYPES)

    def test_watch_helper_ignores_marked_items(self):
        marker = self.state / "marker"
        marker.touch()
        self.set_clipboard(b"hunter2")

        def invoke():
            run = subprocess.run(
                [sys.executable, str(PEER), "--clipboard-event", str(marker)],
                env=self.env, capture_output=True, timeout=20, input=b"hunter2",
            )
            return run.stdout.decode()

        self.assertEqual(invoke().strip(), '{"kind": "clipboard", "text": "hunter2"}')
        for hint in HINTS:
            with self.subTest(hint=hint):
                self.set_types(CLEAN_TYPES + hint + "\n")
                self.assertEqual(invoke().strip(), "")
        self.set_types(CLEAN_TYPES)

    def test_clipboard_put_refuses_oversized_and_nul_text(self):
        self.set_clipboard(b"unchanged")
        oversized = self.request("clipboard-put", text="a" * (LIMIT + 1))
        self.assertFalse(oversized["ok"], oversized)
        binary = self.request("clipboard-put", text="pass\x00word")
        self.assertFalse(binary["ok"], binary)
        self.assertEqual((self.state / "clipboard.bin").read_bytes(), b"unchanged")
        accepted = self.request("clipboard-put", text="a" * LIMIT)
        self.assertTrue(accepted["ok"], accepted)
        self.assertEqual(len((self.state / "clipboard.bin").read_bytes()), LIMIT)

    def test_clipboard_get_refuses_oversized_text(self):
        self.set_clipboard(b"a" * (LIMIT + 4096))
        reply = self.request("clipboard-get")
        self.assertFalse(reply["ok"], reply)
        self.assertIn("64 KiB", reply["error"])

    def test_clipboard_get_gives_up_on_a_stalled_paste(self):
        (self.state / "hang").touch()
        started = time.monotonic()
        reply = self.request("clipboard-get")
        elapsed = time.monotonic() - started
        self.assertFalse(reply["ok"], reply)
        self.assertIn("too long", reply["error"])
        self.assertLess(elapsed, 15)

    def test_watcher_does_not_echo_the_frame_it_wrote(self):
        process = subprocess.Popen(
            [sys.executable, str(PEER), "--watch-clipboard"], env=self.env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.addCleanup(lambda: (process.kill(), process.wait(), process.stdout.close(),
                                 process.stderr.close()))
        pending = bytearray()

        def frame(seconds):
            deadline_at = time.monotonic() + seconds
            while b"\n" not in pending:
                remaining = deadline_at - time.monotonic()
                if remaining <= 0 or process.poll() is not None:
                    return None
                if select.select([process.stdout.fileno()], [], [], remaining)[0]:
                    chunk = os.read(process.stdout.fileno(), 8192)
                    if not chunk:
                        return None
                    pending.extend(chunk)
            at = pending.index(b"\n")
            line = bytes(pending[:at])
            del pending[:at + 1]
            return json.loads(line)

        self.assertEqual(frame(15), {"kind": "ready"})
        process.stdin.write(b'{"kind": "clipboard", "text": "from the mac"}\n')
        process.stdin.flush()
        self.assertIsNone(frame(1.5), "the watcher echoed the frame it wrote to the clipboard")

        self.set_clipboard(b"typed on linux")
        (self.state / "changed").touch()
        received = frame(15)
        self.assertEqual(received, {"kind": "clipboard", "text": "typed on linux"})
        process.stdin.close()
        process.wait(timeout=10)

    def test_coalesced_mac_writes_do_not_swallow_linux_recopy(self):
        # Wayland only reported the last write. Copying the first value again
        # is a fresh Linux selection, even within the echo timeout.
        script = WL_PASTE[:WL_PASTE.index('    while [ ! -f "$STATE/copied"')] + """
    while ! grep -qx second "$STATE/clipboard.bin"; do sleep 0.02; done
    "$@" < "$STATE/clipboard.bin"
    printf first | "$@"
    printf sentinel | "$@"
    exit 0
fi
"""
        (self.bin / "wl-paste").write_text(script)
        with subprocess.Popen(
            [sys.executable, str(PEER), "--watch-clipboard"], env=self.env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0,
        ) as process:
            def receive():
                self.assertTrue(select.select([process.stdout], [], [], 5)[0])
                return json.loads(process.stdout.readline())

            try:
                self.assertEqual(receive(), {"kind": "ready"})
                process.stdin.write(b'{"kind":"clipboard","text":"first"}\n'
                                    b'{"kind":"clipboard","text":"second"}\n')
                self.assertEqual(receive(), {"kind": "clipboard", "text": "first"})
                self.assertEqual(receive(), {"kind": "clipboard", "text": "sentinel"})
            finally:
                process.stdin.close()
                process.wait(timeout=5)

    def test_screenshot_uses_event_bytes_even_if_selection_has_changed(self):
        marker = self.state / "ready"
        marker.touch()
        png = b"\x89PNG\r\n\x1a\n" + b"\xff" * (LIMIT + 1)
        self.set_clipboard(b"\x89PNG\r\n\x1a\nnewer selection")
        self.set_types("image/png\ntext/plain\n")
        for metadata in ({"CLIPBOARD_TYPE": "image/png"}, {}):
            with self.subTest(metadata=metadata):
                run = subprocess.run(
                    [sys.executable, str(PEER), "--clipboard-event", str(marker)],
                    env=self.env | metadata, input=png, capture_output=True, timeout=10,
                )
                frame = json.loads(run.stdout)
                self.assertEqual(frame["sha256"], sha256(png).hexdigest())
                self.assertEqual(base64.b64decode(frame["data"]), png)

    def test_screenshot_rejects_protected_file_and_invalid_events(self):
        marker = self.state / "ready"
        marker.touch()
        png = b"\x89PNG\r\n\x1a\ntest"
        self.set_clipboard(png)
        cases = [(hint, png) for hint in ("text/uri-list", *HINTS)]
        cases.extend([("", b"invalid"), ("", png + bytes(16 * 1024 * 1024))])
        for hint, data in cases:
            with self.subTest(hint=hint, size=len(data)):
                self.set_types("image/png\n" + hint)
                run = subprocess.run(
                    [sys.executable, str(PEER), "--clipboard-event", str(marker)],
                    env=self.env | {"CLIPBOARD_TYPE": "image/png"},
                    input=data, capture_output=True, timeout=10,
                )
                self.assertEqual(run.returncode, 0)
                self.assertEqual(run.stdout, b"")

    def test_clipboard_event_drains_oversized_and_image_stdin(self):
        marker = self.state / "ready"
        marker.touch()
        oversized = b"a" * (LIMIT + 128 * 1024)
        run = subprocess.run(
            [sys.executable, str(PEER), "--clipboard-event", str(marker)],
            env=self.env, input=oversized, capture_output=True, timeout=10,
        )
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        self.assertEqual(run.stdout, b"")

        # Image selection: emits clipboard-image frame and drains stdin cleanly.
        png = b"\x89PNG\r\n\x1a\nfake-png-payload"
        self.set_types("image/png\n")
        self.set_clipboard(png)
        run = subprocess.run(
            [sys.executable, str(PEER), "--clipboard-event", str(marker)],
            env=self.env | {"CLIPBOARD_TYPE": "image/png"},
            input=png, capture_output=True, timeout=10,
        )
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        emitted = json.loads(run.stdout.decode())
        self.assertEqual(emitted["kind"], "clipboard-image")
        self.assertEqual(emitted["mime"], "image/png")
        self.assertEqual(emitted["sha256"], sha256(png).hexdigest())
        self.assertEqual(base64.b64decode(emitted["data"]), png)

    def test_watcher_respawns_after_crash_and_syncs_images(self):
        crash_watch = """#!/bin/sh
if [ "$1" = "--list-types" ]; then
    cat "$STATE/types" 2>/dev/null
    exit 0
fi
if [ "$2" = "--type" ]; then
    cat "$STATE/clipboard.bin" 2>/dev/null
    exit 0
fi
if [ "$2" = "--watch" ]; then
    shift 2
    n=$(cat "$STATE/spawns" 2>/dev/null || echo 0)
    n=$((n + 1))
    echo "$n" > "$STATE/spawns"
    "$@" < "$STATE/clipboard.bin"
    if [ "$n" -eq 1 ]; then
        exit 1
    fi
    while [ ! -f "$STATE/copied" ]; do sleep 0.05; done
    sleep 0.1
    CLIPBOARD_TYPE=image/png "$@" < "$STATE/clipboard.bin"
    while [ ! -f "$STATE/changed" ]; do sleep 0.05; done
    CLIPBOARD_TYPE=image/png "$@" < "$STATE/clipboard.bin"
    exit 0
fi
exit 1
"""
        tool = self.bin / "wl-paste"
        tool.write_text(crash_watch)
        tool.chmod(0o755)
        self.set_clipboard(b"stale pre-existing text")

        process = subprocess.Popen(
            [sys.executable, str(PEER), "--watch-clipboard"], env=self.env,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.addCleanup(lambda: (process.kill(), process.wait(), process.stdout.close(),
                                 process.stderr.close()))
        pending = bytearray()

        def frame(seconds):
            deadline_at = time.monotonic() + seconds
            while b"\n" not in pending:
                remaining = deadline_at - time.monotonic()
                if remaining <= 0 or process.poll() is not None:
                    return None
                if select.select([process.stdout.fileno()], [], [], remaining)[0]:
                    chunk = os.read(process.stdout.fileno(), 65536)
                    if not chunk:
                        return None
                    pending.extend(chunk)
            at = pending.index(b"\n")
            line = bytes(pending[:at])
            del pending[:at + 1]
            return json.loads(line)

        self.assertEqual(frame(15), {"kind": "ready"})
        # Wait for the first watcher to crash and the stream to respawn it cleanly.
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if (self.state / "spawns").exists() and int((self.state / "spawns").read_text().strip()) >= 2:
                break
            time.sleep(0.05)
        self.assertGreaterEqual(int((self.state / "spawns").read_text().strip()), 2)
        self.assertIsNone(frame(0.8), "respawn exported stale pre-existing clipboard")

        # Mac -> Linux image should not echo back.
        mac_png = b"\x89PNG\r\n\x1a\nmac-screenshot-bytes"
        msg = json.dumps({
            "kind": "clipboard-image",
            "mime": "image/png",
            "sha256": sha256(mac_png).hexdigest(),
            "data": base64.b64encode(mac_png).decode("ascii"),
        }).encode() + b"\n"
        process.stdin.write(msg)
        process.stdin.flush()
        self.assertIsNone(frame(1.2), "the watcher echoed the image frame it wrote")
        self.assertEqual((self.state / "clipboard.bin").read_bytes(), mac_png)

        # Linux -> Mac image arrives cleanly.
        linux_png = b"\x89PNG\r\n\x1a\nlinux-screenshot-bytes"
        self.set_types("image/png\n")
        self.set_clipboard(linux_png)
        (self.state / "changed").touch()
        received = frame(15)
        self.assertEqual(received["kind"], "clipboard-image")
        self.assertEqual(received["mime"], "image/png")
        self.assertEqual(received["sha256"], sha256(linux_png).hexdigest())
        self.assertEqual(base64.b64decode(received["data"]), linux_png)

        process.stdin.close()
        process.wait(timeout=10)


if __name__ == "__main__":
    unittest.main()
