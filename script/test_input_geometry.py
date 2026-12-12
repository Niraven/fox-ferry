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

    def test_dock_and_undock_with_rotated_output_and_negative_origin(self):
        laptop = {"width": 1600, "height": 1000, "x": 0, "y": 0, "mirrorOf": "none"}
        portrait = {"width": 2560, "height": 1440, "scale": 2, "transform": 1,
                    "x": -720, "y": -280}
        self.install_hyprctl(json.dumps([laptop, portrait, dict(laptop, x=1600, mirrorOf="0")]))
        self.assertEqual(self.geometry(self.request()), {
            "width": 2320, "height": 1280, "leftStart": 0, "leftEnd": 100,
            "rightStart": 22, "rightEnd": 100,
        })
        self.install_hyprctl(json.dumps([laptop, dict(portrait, disabled=True)]))
        self.assertEqual(self.geometry(self.request()), {
            "width": 1600, "height": 1000, "leftStart": 0, "leftEnd": 100,
            "rightStart": 0, "rightEnd": 100,
        })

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

    def test_only_largest_contiguous_edge_is_used_across_a_gap(self):
        self.install_hyprctl(json.dumps([
            {"x": 0, "y": 1400, "width": 1000, "height": 600},
            {"x": 0, "y": 0, "width": 1000, "height": 500},
            {"x": 0, "y": 500, "width": 1000, "height": 500},
            {"x": 1000, "y": 0, "width": 1000, "height": 2000},
        ]))
        self.assertEqual(self.geometry(self.request()), {
            "width": 2000, "height": 2000, "leftStart": 0, "leftEnd": 50,
            "rightStart": 0, "rightEnd": 100,
        })

    def test_invalid_hotplug_samples_never_claim_the_whole_edge(self):
        panel = {"x": 0, "y": 0, "width": 1000, "height": 1000}
        for monitors in ([], [dict(panel, disabled=True)], [dict(panel, width=0)],
                         [dict(panel, scale=float("nan"))], [dict(panel, transform=8)],
                         [panel, dict(panel, x=1000, height=1)]):
            with self.subTest(monitors=monitors):
                self.install_hyprctl(json.dumps(monitors))
                self.assertEqual(self.request().get("error"), LAYOUT_ERROR)

    def test_ssh_uses_the_user_session_hyprland_instance(self):
        self.env.pop("HYPRLAND_INSTANCE_SIGNATURE", None)
        self.env.pop("WAYLAND_DISPLAY", None)
        self.env.pop("DISPLAY", None)
        manager = self.bin / "systemctl"
        manager.write_text("#!/bin/sh\necho HYPRLAND_INSTANCE_SIGNATURE=example\necho OTHER=private\n")
        manager.chmod(0o755)
        self.install_hyprctl('[{"x":0,"y":0,"width":1280,"height":720}]')
        tool = self.bin / "hyprctl"
        tool.write_text(tool.read_text().replace("sys.stdout.write(",
                        "assert os.environ['HYPRLAND_INSTANCE_SIGNATURE'] == 'example'\n"
                        "assert os.environ.get('OTHER') != 'private'\nsys.stdout.write("))
        self.assertEqual(self.geometry(self.request())["width"], 1280)
        self.env["DISPLAY"] = ":test"
        self.assertEqual(self.geometry(self.request())["width"], 1280)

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
