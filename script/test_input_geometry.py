#!/usr/bin/env python3
"""Check the Linux input-geometry reply. Monitor names stay off the wire."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


PEER = Path(__file__).resolve().parents[1] / "peer" / "desktop_link_peer.py"
LAYOUT_ERROR = "Hyprland monitor layout is unavailable."
KEYS = ("width", "height", "leftStart", "leftEnd", "rightStart", "rightEnd")


class InputGeometryTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-geometry-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.monitors = self.root / "monitors.json"
        self.env = os.environ | {
            "HOME": str(self.root),
            "XDG_CONFIG_HOME": str(self.root / "config"),
            "XDG_STATE_HOME": str(self.root / "state"),
            "PATH": str(self.bin),
            "WAYLAND_DISPLAY": "wayland-test",
            "MONITORS_JSON": str(self.monitors),
        }

    def install_hyprctl(self, body):
        self.monitors.write_text(body)
        script = self.bin / "hyprctl"
        # Absolute interpreter: the receiver's PATH contains only this directory.
        script.write_text(
            f"#!{sys.executable}\n"
            "import os, pathlib, sys\n"
            "sys.stdout.write(pathlib.Path(os.environ['MONITORS_JSON']).read_text())\n"
        )
        script.chmod(0o755)

    def request(self):
        run = subprocess.run(
            [sys.executable, "-B", str(PEER)],
            env=self.env, capture_output=True, timeout=12,
            input=json.dumps({"version": 1, "action": "input-geometry"}).encode(),
        )
        self.assertEqual(run.returncode, 0, run.stderr.decode(errors="replace"))
        return json.loads(run.stdout)

    def geometry(self, reply):
        self.assertTrue(reply["ok"], reply)
        self.assertEqual(set(reply), {"version", "ok", *KEYS})
        return {key: reply[key] for key in KEYS}

    def test_two_monitors_use_logical_pixels_and_edge_spans(self):
        # 1920x1200 at scale 1.5 is 1280x800 logical, beside a 1920x1080 panel.
        # The box is 3200x1080. The left edge covers 800/1080 of that height.
        self.install_hyprctl(json.dumps([
            {"name": "left-panel", "width": 1920, "height": 1200, "scale": 1.5, "x": 0, "y": 0},
            {"name": "right-panel", "width": 1920, "height": 1080, "scale": 1, "x": 1280, "y": 0},
        ]))
        reply = self.request()
        self.assertEqual(self.geometry(reply), {
            "width": 3200,
            "height": 1080,
            "leftStart": 0,
            "leftEnd": 74,
            "rightStart": 0,
            "rightEnd": 100,
        })
        encoded = json.dumps(reply)
        self.assertNotIn("left-panel", encoded)
        self.assertNotIn("right-panel", encoded)

    def test_one_monitor_spans_both_edges(self):
        self.install_hyprctl(json.dumps([
            {"name": "only", "width": 1920, "height": 1080, "scale": 1, "x": 0, "y": 0},
        ]))
        reply = self.request()
        self.assertEqual(self.geometry(reply), {
            "width": 1920,
            "height": 1080,
            "leftStart": 0,
            "leftEnd": 100,
            "rightStart": 0,
            "rightEnd": 100,
        })
        self.assertNotIn("only", json.dumps(reply))

    def test_non_positive_scale_counts_as_one(self):
        for scale in (0, -2):
            with self.subTest(scale=scale):
                self.install_hyprctl(json.dumps([
                    {"width": 800, "height": 600, "scale": scale, "x": 0, "y": 0},
                ]))
                reply = self.geometry(self.request())
                self.assertEqual(reply["width"], 800)
                self.assertEqual(reply["height"], 600)
                self.assertEqual((reply["leftStart"], reply["leftEnd"]), (0, 100))

    def test_missing_hyprctl_is_a_request_error(self):
        reply = self.request()
        self.assertEqual(reply["ok"], False)
        self.assertEqual(reply["error"], LAYOUT_ERROR)

    def test_non_json_hyprctl_is_a_request_error(self):
        self.install_hyprctl("not-json")
        reply = self.request()
        self.assertEqual(reply["ok"], False)
        self.assertEqual(reply["error"], LAYOUT_ERROR)


if __name__ == "__main__":
    unittest.main()
