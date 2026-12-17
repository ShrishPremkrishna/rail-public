"""Public CLI and project history against a disposable workspace."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class RailTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        self.project = self.home / "projects/demo"
        self.clip = self.home / "take.mp4"
        self.clip.write_bytes(b"synthetic")
        self.rail("new", "demo")

    def rail(self, *args, stdin=None, ok=True):
        cli = Path(__file__).resolve().parents[1] / "tools/rail.py"
        result = subprocess.run([sys.executable, "-B", cli, *args], cwd=self.home, text=True,
                                input=stdin, capture_output=True,
                                env=dict(os.environ, RAIL_PROJECTS=str(self.home / "projects")))
        self.assertEqual(result.returncode == 0, ok, result.stderr)
        return result.stdout

    def test_any_title_makes_a_project(self):
        for title, folder in (("Museum trip!", "museum-trip"), ("Été à Paris", "ete-a-paris"), ("東京", "project")):
            self.rail("new", title)
            saved = json.loads((self.home / "projects" / folder / "project.json").read_text())
            self.assertEqual(saved["displayName"], title)

    def test_no_half_imports(self):
        missing = self.home / "missing.png"
        self.rail("add", "demo", self.clip, missing, ok=False)
        self.assertEqual(list((self.project / "inputs").iterdir()), [])
        self.rail("new", "failed", "--files", self.clip, missing, ok=False)
        self.assertFalse((self.project.parent / "failed").exists())

    def test_concurrent_imports_no_colliding_transcripts(self):
        other = self.home / "TAKE.mov"
        other.write_bytes(b"another")
        with ThreadPoolExecutor(2) as pool:
            list(pool.map(lambda clip: self.rail("add", "demo", clip), [self.clip, other]))
        clips = json.loads((self.project / "project.json").read_text())["clips"]
        self.assertEqual(len({c["id"] for c in clips}), 2)
        self.assertEqual(len({c["transcript"].casefold() for c in clips}), 2)
        self.assertEqual({(self.project / c["file"]).read_bytes() for c in clips}, {b"synthetic", b"another"})

    @unittest.skipUnless(shutil.which("git"), "needs Git")
    def test_decisions_and_nondestructive_restore(self):
        self.rail("note", "demo", "keep exact words")
        self.assertEqual((self.project / "decisions.md").read_text(), "keep exact words\n")
        recipe = self.project / "versions/v1.json"
        recipe.parent.mkdir(exist_ok=True)
        original = '{"schema":1,"layers":[]}'
        recipe.write_text(original)
        self.rail("history", "demo", "--save", "first")
        saved = json.loads(self.rail("history", "demo", "--json", "--version", "v1"))[0]
        recipe.write_text('{"layers":[{}]}')
        self.rail("history", "demo", "--restore", saved["id"], "v1", "v2")
        self.assertEqual(recipe.with_name("v2.json").read_text(), original)
        self.rail("history", "demo", "--restore", saved["id"], "v1", "v1", ok=False)
        self.assertEqual(recipe.read_text(), '{"layers":[{}]}')

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs FFmpeg")
    def test_save_refuses_to_replace_a_newer_recipe(self):
        clip = self.home / "sample.mp4"
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                        "color=blue:s=160x240:d=1", clip], check=True)
        self.rail("add", "demo", clip)
        recipe = {"schema": 1, "layers": [{"id": "a", "type": "video", "src": "inputs/sample.mp4",
                                          "in": 0, "start": 0, "end": 1, "x": 0.5, "y": 0.5}]}
        self.rail("save", "demo", "v1", stdin=json.dumps(recipe))
        version = self.project / "versions/v1.json"
        original = version.read_bytes()
        digest = hashlib.sha256(original).hexdigest()
        self.rail("save", "demo", "v1", stdin=json.dumps(recipe), ok=False)
        recipe["layers"][0]["end"] = 0.5
        self.rail("save", "demo", "v1", "--replace-hash", digest, stdin=json.dumps(recipe))
        self.rail("save", "demo", "v1", "--replace-hash", digest, stdin=original.decode(), ok=False)
        self.assertEqual(json.loads(version.read_text())["layers"][0]["end"], 0.5)

    def test_dot_means_the_project_you_are_in(self):
        env = {**os.environ, "RAIL_PROJECTS": str(self.project.parent)}
        here = subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / "tools/rail.py"), "note", ".", "from here"],
                              cwd=self.project, env=env, capture_output=True, text=True)
        self.assertEqual(here.returncode, 0, here.stderr)
        self.assertEqual((self.project / "decisions.md").read_text(), "from here\n")
        outside = subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / "tools/rail.py"), "note", ".", "no"],
                                 cwd=self.home, env=env, capture_output=True, text=True)
        self.assertNotEqual(outside.returncode, 0)
