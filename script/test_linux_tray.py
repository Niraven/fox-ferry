"""Check the tray's optional features without a desktop or paired machine."""

import importlib.util
from pathlib import Path
import subprocess
from types import SimpleNamespace
import unittest
from unittest import mock


MODULE = Path(__file__).resolve().parents[1] / "omarchy" / "desktop_link.py"
spec = importlib.util.spec_from_file_location("desktop_link", MODULE)
tray = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tray)


class TypingTests(unittest.TestCase):
    def test_read_does_not_send_a_write_or_touch_the_service(self):
        with mock.patch.object(tray, "peer_call", return_value={
            "ok": True, "supported": True, "enabled": False,
        }) as peer, mock.patch.object(tray, "control") as control:
            self.assertIs(tray.protected_typing(), False)
            peer.assert_called_once_with(payload={"version": 1, "action": "input-typing"})
            control.assert_not_called()

    def test_switch_sends_boolean_and_uses_confirmed_state(self):
        for value in (True, False):
            with self.subTest(value=value), mock.patch.object(tray, "peer_call", return_value={
                "ok": True, "supported": True, "enabled": not value,
            }) as peer:
                self.assertIs(tray.protected_typing(value), not value)
                peer.assert_called_once_with(payload={"version": 1, "action": "input-typing", "enabled": value})

    def test_older_receivers_and_unavailable_modes_hide_the_switch(self):
        for response in ({"ok": True, "supported": False, "enabled": False},
                         {"ok": True, "supported": True, "enabled": "false"}, {}):
            with mock.patch.object(tray, "peer_call", return_value=response):
                self.assertIsNone(tray.protected_typing())
        for failure in (ValueError("unknown action"), FileNotFoundError(), subprocess.TimeoutExpired("peer", 20)):
            with mock.patch.object(tray, "peer_call", side_effect=failure):
                self.assertIsNone(tray.protected_typing())


class ShelfTests(unittest.TestCase):
    def test_outer_edges_ignore_output_order_and_internal_seams(self):
        def monitor(x, width):
            return SimpleNamespace(get_geometry=lambda: SimpleNamespace(x=x, width=width))

        left, middle, right = monitor(-1200, 1200), monitor(0, 1800), monitor(1800, 900)
        screens = [middle, right, left]
        self.assertIs(tray.edge_monitor(screens, "left"), left)
        self.assertIs(tray.edge_monitor(screens, "right"), right)
        self.assertIsNone(tray.edge_monitor([], "right"))

    def test_layer_shell_is_optional(self):
        gi = mock.Mock()
        with mock.patch.dict("os.environ", {}, clear=True):
            self.assertIsNone(tray.load_layer_shell(gi))
            gi.require_version.assert_not_called()
        with mock.patch.dict("os.environ", {"WAYLAND_DISPLAY": "test"}):
            gi.require_version.side_effect = ValueError("No typelib")
            self.assertIsNone(tray.load_layer_shell(gi))

    def test_shortcut_targets_running_tray_or_opens_a_new_shelf(self):
        for side in ("left", "right"):
            with mock.patch("sys.argv", ["desktop-link", "--shelf", side]), \
                    mock.patch.object(tray, "command") as command, mock.patch.object(tray, "open_panel") as panel:
                command.return_value.returncode = 0
                self.assertEqual(tray.main(), 0)
                self.assertIn("shelf-" + side, command.call_args.args)
                panel.assert_not_called()
                command.return_value.returncode = 1
                tray.main()
                panel.assert_called_once_with(True, show_handoff=False, shelf_side=side)
