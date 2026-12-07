#!/usr/bin/env python3
"""Check how the Linux tray prepares dropped files and folders for the Mac."""

import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile


MODULE = Path(__file__).resolve().parents[1] / "omarchy" / "desktop_link.py"


def load_desktop_link():
    specification = importlib.util.spec_from_file_location("desktop_link", MODULE)
    module = importlib.util.module_from_spec(specification)
    specification.loader.exec_module(module)
    return module


desktop_link = load_desktop_link()


class DropPreparationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="handoff-fox-drop-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.scratch = self.root / "scratch"
        self.scratch.mkdir()
        # Keep every archive in one place so leftovers are easy to prove absent.
        patcher = mock.patch("tempfile.tempdir", str(self.scratch))
        patcher.start()
        self.addCleanup(patcher.stop)

    def keep(self, prepared):
        for _send_path, staging in prepared:
            if staging is not None:
                self.addCleanup(shutil.rmtree, staging, True)
        return prepared

    def folder(self, name="project", files=None):
        folder = self.root / name
        for relative, content in (files or {"notes.txt": "hello"}).items():
            member = folder / relative
            member.parent.mkdir(parents=True, exist_ok=True)
            if isinstance(content, bytes):
                member.write_bytes(content)
            else:
                member.write_text(content)
        return folder

    def assert_no_leftovers(self):
        self.assertEqual(list(self.scratch.iterdir()), [])

    def test_imports_without_initializing_gtk(self):
        script = (
            "import importlib.util, sys\n"
            f"spec = importlib.util.spec_from_file_location('desktop_link', {str(MODULE)!r})\n"
            "module = importlib.util.module_from_spec(spec)\n"
            "spec.loader.exec_module(module)\n"
            "assert callable(module.prepare_drop_paths)\n"
            "assert 'gi' not in sys.modules, 'GTK was imported at module level'\n"
        )
        result = subprocess.run([sys.executable, "-B", "-c", script],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_single_file_passes_through(self):
        sample = self.root / "report.txt"
        sample.write_text("numbers")
        prepared = self.keep(desktop_link.prepare_drop_paths([sample]))
        self.assertEqual(prepared, [(sample, None)])
        self.assertEqual(sample.read_text(), "numbers")

    def test_multiple_files_pass_through_in_order(self):
        samples = [self.root / "one.txt", self.root / "two.pdf"]
        for sample in samples:
            sample.write_bytes(b"payload")
        prepared = self.keep(desktop_link.prepare_drop_paths([str(path) for path in samples]))
        self.assertEqual([path for path, _staging in prepared], samples)
        self.assertEqual([staging for _path, staging in prepared], [None, None])

    def test_folder_is_archived_with_relative_paths(self):
        folder = self.folder("project", {
            "notes.txt": "hello",
            "docs/readme.md": "# readme",
            "docs/assets/logo.txt": "logo",
            ".DS_Store": "junk",
            "docs/.DS_Store": "junk",
        })
        prepared = self.keep(desktop_link.prepare_drop_paths([folder]))
        self.assertEqual(len(prepared), 1)
        archive, staging = prepared[0]
        self.assertEqual(archive.name, "project.zip")
        self.assertEqual(archive.parent, staging)
        self.assertEqual(staging.parent, self.scratch)
        self.assertEqual(staging.stat().st_mode & 0o777, 0o700)
        with zipfile.ZipFile(archive) as bundle:
            self.assertEqual(sorted(bundle.namelist()),
                             ["docs/assets/logo.txt", "docs/readme.md", "notes.txt"])
            self.assertEqual(bundle.read("docs/readme.md"), b"# readme")

    def test_symlinks_inside_folder_are_skipped(self):
        outside = self.root / "outside"
        outside.mkdir()
        (outside / "secrets.txt").write_text("not for the Mac")
        folder = self.folder("project", {"notes.txt": "hello"})
        (folder / "linked.txt").symlink_to(outside / "secrets.txt")
        (folder / "linked-dir").symlink_to(outside, target_is_directory=True)
        prepared = self.keep(desktop_link.prepare_drop_paths([folder]))
        archive, _staging = prepared[0]
        with zipfile.ZipFile(archive) as bundle:
            self.assertEqual(bundle.namelist(), ["notes.txt"])
            self.assertNotIn("not for the Mac", bundle.read("notes.txt").decode())
        self.assertTrue((outside / "secrets.txt").is_file())

    def test_credentials_inside_folder_are_rejected(self):
        for extension in (".pem", ".key", ".p12", ".kdbx"):
            with self.subTest(extension=extension):
                folder = self.folder(f"keys{extension.replace('.', '')}",
                                     {"notes.txt": "hello", f"server{extension}": "private"})
                with self.assertRaises(ValueError) as raised:
                    desktop_link.prepare_drop_paths([folder])
                self.assertIn("credential", str(raised.exception))
                self.assert_no_leftovers()
                shutil.rmtree(folder)

    def test_empty_folder_is_rejected_after_cleanup(self):
        folder = self.root / "empty"
        folder.mkdir()
        with self.assertRaises(ValueError) as raised:
            desktop_link.prepare_drop_paths([folder])
        self.assertIn("no files", str(raised.exception))
        self.assert_no_leftovers()

    def test_folder_of_only_skipped_files_is_rejected(self):
        folder = self.folder("thin", {".DS_Store": "junk"})
        with self.assertRaises(ValueError) as raised:
            desktop_link.prepare_drop_paths([folder])
        self.assertIn("no files", str(raised.exception))
        self.assert_no_leftovers()

    def test_oversized_folder_is_rejected_after_cleanup(self):
        folder = self.folder("big", {"notes.txt": "hello", "blob.bin": os.urandom(4096)})
        with self.assertRaises(ValueError) as raised:
            desktop_link.prepare_drop_paths([folder], max_bytes=1024)
        self.assertIn("larger", str(raised.exception))
        self.assert_no_leftovers()

    def test_failed_later_folder_removes_earlier_archive(self):
        good = self.folder("good", {"notes.txt": "hello"})
        bad = self.root / "bad"
        bad.mkdir()
        with self.assertRaises(ValueError):
            desktop_link.prepare_drop_paths([good, bad])
        self.assert_no_leftovers()

    def test_archive_name_keeps_hidden_folder_sendable(self):
        folder = self.folder(".config", {"app.conf": "setting"})
        prepared = self.keep(desktop_link.prepare_drop_paths([folder]))
        self.assertEqual(prepared[0][0].name, "config.zip")

    def test_drop_limit_is_ten_gibibytes(self):
        self.assertEqual(desktop_link.MAX_DROP_BYTES, 10 * 1024 * 1024 * 1024)
        self.assertEqual(desktop_link.drop_size_limit(desktop_link.MAX_DROP_BYTES), "10 GiB")
        self.assertEqual(desktop_link.drop_size_limit(2 * 2**30), "2 GiB")
        self.assertEqual(desktop_link.drop_size_limit(128 * 2**20), "128 MiB")
        self.assertEqual(desktop_link.drop_size_limit(1024), "1024 bytes")

    def test_peer_call_accepts_a_generous_timeout(self):
        completed = mock.Mock(stdout='{"ok": true}')
        with mock.patch("subprocess.run", return_value=completed) as run:
            desktop_link.peer_call("--queue", "file", "big.bin", timeout=600)
            self.assertEqual(run.call_args.kwargs["timeout"], 600)
            desktop_link.peer_call("--queue", "desktop")
            self.assertEqual(run.call_args.kwargs["timeout"], 20)


if __name__ == "__main__":
    unittest.main()
