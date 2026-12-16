"""Offline checks for tools/setup.py (no network). Run: python3 -m unittest tests/test_setup.py"""
import argparse
import contextlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SETUP = ROOT / "tools/setup.py"
spec = importlib.util.spec_from_file_location("rail_setup", SETUP)
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)


def run(*args):
    return subprocess.run([sys.executable, str(SETUP), *args], capture_output=True, text=True, cwd=ROOT)


class Setup(unittest.TestCase):
    def test_lists_packs(self):
        r = run()
        self.assertEqual(r.returncode, 0, r.stderr)
        for pack in ("env", "speech", "meme-sfx"):
            self.assertIn(pack, r.stdout)
        self.assertIn("installed:", r.stdout)

    def test_meme_needs_accept_rights(self):
        with tempfile.TemporaryDirectory() as d:
            r = run("meme-sfx", "--dest", d)
            self.assertEqual(r.returncode, 2)
            self.assertIn("copyrighted", r.stderr)
            self.assertEqual(list(Path(d).iterdir()), [])

    def test_unknown_pack(self):
        r = run("everything")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("unknown pack", r.stderr)

    def test_catalog_rows_are_validated_and_failures_exit_1(self):
        rows = [{"id": "ok", "file": "ok.mp3", "url": "https://www.myinstants.com/media/sounds/ok.mp3"},
                {"id": "escape", "file": "../escape.mp3", "url": "https://www.myinstants.com/media/sounds/x.mp3"},
                {"id": "elsewhere", "file": "elsewhere.mp3", "url": "https://example.com/x.mp3"}]
        self.assertEqual([setup.unsafe(s) is None for s in rows], [True, False, False])
        with tempfile.TemporaryDirectory() as d:
            cat = Path(d) / "index.json"
            cat.write_text(json.dumps({"sounds": rows}))
            args = argparse.Namespace(accept_rights=True, dest=str(Path(d) / "out"), include_vulgar=False,
                                      from_dir=None, limit=None)
            fetched = []
            with mock.patch.object(setup, "CATALOG", cat), mock.patch.object(setup, "time", mock.Mock()), \
                    mock.patch.object(setup, "fetch", side_effect=lambda u, p: fetched.append(u) or 1 / 0), \
                    contextlib.redirect_stdout(io.StringIO()) as out, self.assertRaises(SystemExit) as e:
                setup.meme_install(args)
            self.assertEqual(e.exception.code, 1)
            self.assertEqual(set(fetched), {rows[0]["url"]})  # the unsafe rows were never fetched
            self.assertIn("3 failed", out.getvalue())

    def test_venv_python_per_platform(self):
        self.assertEqual(setup.VENV_PY.parts[-2:], ("Scripts", "python.exe") if sys.platform == "win32" else ("bin", "python"))


if __name__ == "__main__":
    unittest.main()
