#!/usr/bin/env python3
"""Check the headless clipboard bridge on a machine with no display server."""

import base64
from hashlib import sha256
import json
import os
from pathlib import Path
import select
from stat import S_IMODE
import subprocess
import sys
import tempfile
import time
import unittest

PEER = Path(__file__).resolve().parents[1] / "peer/desktop_link_peer.py"
TEXT_MIME = "text/plain;charset=utf-8"
LIMIT = 64 * 1024


class HeadlessBridgeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-headless-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.state = self.root / "state"
        self.store = self.state / "desktop-link/headless-clipboard"
        self.env = os.environ | {
            "HOME": str(self.root),
            "PATH": str(self.bin),
            "XDG_CONFIG_HOME": str(self.root / "config"),
            "XDG_STATE_HOME": str(self.state),
        }
        self.env.pop("DISPLAY", None)
        self.env.pop("WAYLAND_DISPLAY", None)

    def invoke(self, *arguments, data=b"", env=None):
        return subprocess.run(
            [sys.executable, str(PEER), *arguments], env=env or self.env,
            input=data, capture_output=True, timeout=20,
        )

    def copy(self, data, media=None):
        options = ["--copy"] + (["--type", media] if media else [])
        return self.invoke(*options, data=data)

    def paste(self, media=None):
        options = ["--paste"] + (["--type", media] if media else [])
        return self.invoke(*options)

    def request(self, action, **fields):
        run = self.invoke(data=json.dumps({"version": 1, "action": action, **fields}).encode())
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        return json.loads(run.stdout)

    def meta(self):
        header, _ = (self.store / "record.bin").read_bytes().split(b"\n", 1)
        return json.loads(header.decode("utf-8"))

    def payload(self):
        _, raw = (self.store / "record.bin").read_bytes().split(b"\n", 1)
        return raw

    def test_copy_and_paste_round_trip_text_without_a_display(self):
        run = self.copy(b"copied on a headless box")
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        self.assertEqual(self.meta()["kind"], "clipboard")
        self.assertEqual(self.meta()["mime"], TEXT_MIME)
        self.assertEqual(self.meta()["sha256"], sha256(b"copied on a headless box").hexdigest())
        self.assertEqual(self.meta()["seq"], 1)
        pasted = self.paste()
        self.assertEqual(pasted.returncode, 0, pasted.stderr.decode(errors="replace"))
        self.assertEqual(pasted.stdout, b"copied on a headless box")
        self.assertEqual(self.copy(b"second copy").returncode, 0)
        self.assertEqual(self.meta()["seq"], 2)
        self.assertEqual(self.paste("text").stdout, b"second copy")

    def test_copy_and_paste_round_trip_image_without_a_display(self):
        png = b"\x89PNG\r\n\x1a\n\x00\x00headless-screenshot"
        run = self.copy(png, "image/png")
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        self.assertEqual(self.meta()["kind"], "clipboard-image")
        self.assertEqual(self.meta()["mime"], "image/png")
        self.assertEqual(self.payload(), png)
        pasted = self.paste("image/png")
        self.assertEqual(pasted.returncode, 0, pasted.stderr.decode(errors="replace"))
        self.assertEqual(pasted.stdout, png)

    def test_store_is_private_and_rejects_empty_or_wrong_typed_pastes(self):
        empty = self.paste()
        self.assertNotEqual(empty.returncode, 0)
        self.assertIn(b"empty", empty.stderr)

        self.assertEqual(self.copy(b"plain text").returncode, 0)
        self.assertEqual(S_IMODE(self.store.stat().st_mode), 0o700)
        for name in ("record.bin", ".lock"):
            self.assertEqual(S_IMODE((self.store / name).stat().st_mode), 0o600, name)
        wrong = self.paste("image/png")
        self.assertNotEqual(wrong.returncode, 0)
        self.assertIn(b"holds text, not an image", wrong.stderr)

        self.assertEqual(self.copy(b"\x89PNG\r\n\x1a\nimage", "image/png").returncode, 0)
        wrong = self.paste("text")
        self.assertNotEqual(wrong.returncode, 0)
        self.assertIn(b"holds an image, not text", wrong.stderr)

    def test_copy_rejects_oversized_and_malformed_input(self):
        self.assertEqual(self.copy(b"kept").returncode, 0)
        oversized = self.copy(b"a" * (LIMIT + 1))
        self.assertNotEqual(oversized.returncode, 0)
        self.assertIn(b"64 KiB", oversized.stderr)
        self.assertEqual(self.paste().stdout, b"kept")
        self.assertNotEqual(self.copy(b"nul\x00text").returncode, 0)
        self.assertNotEqual(self.copy(b"\xff\xfe", "text").returncode, 0)
        self.assertNotEqual(self.copy(b"not a PNG", "image/png").returncode, 0)
        self.assertEqual(self.paste().stdout, b"kept")
        unknown = self.copy(b"data", "text/html")
        self.assertNotEqual(unknown.returncode, 0)

    def test_store_rejects_symlinks(self):
        outside = self.root / "outside"
        outside.mkdir()
        self.store.parent.mkdir(parents=True, exist_ok=True)
        self.store.symlink_to(outside)
        blocked = self.copy(b"nope")
        self.assertNotEqual(blocked.returncode, 0)
        self.assertEqual(list(outside.iterdir()), [])

    def test_pair_reports_the_headless_clipboard_mode(self):
        reply = self.request("pair")
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(reply["clipboardMode"], "headless")
        self.assertTrue(reply["clipboardAvailable"])
        self.assertTrue(reply["clipboardImageAvailable"])

    def test_watch_stream_relays_both_ways_without_echoing(self):
        self.assertEqual(self.copy(b"before the stream").returncode, 0)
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
        self.assertIsNone(frame(1.0), "the stream replayed the older headless clipboard")

        process.stdin.write(b'{"kind": "clipboard", "text": "from the mac"}\n')
        process.stdin.flush()
        self.assertIsNone(frame(1.2), "the stream echoed the text frame it stored")
        self.assertEqual(self.paste().stdout, b"from the mac")

        mac_png = b"\x89PNG\r\n\x1a\nmac-screenshot"
        process.stdin.write(json.dumps({
            "kind": "clipboard-image",
            "mime": "image/png",
            "sha256": sha256(mac_png).hexdigest(),
            "data": base64.b64encode(mac_png).decode("ascii"),
        }).encode() + b"\n")
        process.stdin.flush()
        self.assertIsNone(frame(1.2), "the stream echoed the image frame it stored")
        self.assertEqual(self.meta()["kind"], "clipboard-image")
        self.assertEqual(self.paste("image/png").stdout, mac_png)

        self.assertEqual(self.copy(b"typed on linux").returncode, 0)
        self.assertEqual(frame(15), {"kind": "clipboard", "text": "typed on linux"})

        self.assertEqual(self.copy(b"typed on linux").returncode, 0)
        self.assertEqual(frame(5), {"kind": "clipboard", "text": "typed on linux"})

        linux_png = b"\x89PNG\r\n\x1a\nlinux-screenshot"
        self.assertEqual(self.copy(linux_png, "image/png").returncode, 0)
        relayed = frame(15)
        self.assertEqual(relayed["kind"], "clipboard-image")
        self.assertEqual(relayed["mime"], "image/png")
        self.assertEqual(relayed["sha256"], sha256(linux_png).hexdigest())
        self.assertEqual(base64.b64decode(relayed["data"]), linux_png)

        self.assertEqual(self.copy(linux_png, "image/png").returncode, 0)
        self.assertEqual(frame(5), relayed)

        process.stdin.close()
        process.wait(timeout=10)


if __name__ == "__main__":
    unittest.main()
