"""Search beyond the initial prompt and keep results inside the selected project."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class CatalogTests(unittest.TestCase):
    def setUp(self):
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.root = Path(home.name)
        for name in ("interview", "unrelated"):
            base = self.root / name
            (base / "clips").mkdir(parents=True)
            (base / "transcripts").mkdir()
            clips = []
            for n in range(1, 76):
                clip = f"clips/take-{n:02}.mp4"
                (base / clip).touch()
                clips.append({"file": clip, "transcript": f"transcripts/take-{n:02}.json"})
            (base / "project.json").write_text(json.dumps({"clips": clips}))
            rows = [{"start": i, "end": i + 1, "text": str(i)} for i in range(200)]
            rows[-1]["text"] = "the missing reveal " + name
            (base / clips[-1]["transcript"]).write_text(json.dumps({"segments": rows}))

    def cli(self, *args, data=""):
        return subprocess.run([sys.executable, "-B", ROOT / "tools/rail.py", *args],
                              env=dict(os.environ, RAIL_PROJECTS=str(self.root)),
                              input=data, capture_output=True, text=True)

    def page(self, *args):
        result = self.cli("catalog", "interview", *args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_all_media_and_long_transcript_can_be_paged(self):
        for args, expected in [((), 75), (("--file", "clips/take-75.mp4"), 200)]:
            cursor = 0
            items = []
            while cursor is not None:
                page = self.page(*args, "--offset", str(cursor))
                items.extend(page["items"])
                self.assertTrue(page["next"] is None or page["next"] > cursor)
                cursor = page["next"]
            self.assertEqual(len(items), expected)
            self.assertEqual(len({str(i) for i in items}), expected)
        self.assertEqual(items[-1]["start"], 199)

    def test_scope_range_and_links(self):
        out = self.page("--find", "missing reveal")
        self.assertEqual(out["total"], 1)
        self.assertEqual(out["items"][0]["file"], "clips/take-75.mp4")
        self.assertNotIn("unrelated", str(out))
        self.assertEqual(self.page("--file", "clips/take-75.mp4", "--at", "198.5", "--duration", "1")["total"], 2)
        self.assertNotEqual(self.cli("catalog", "../unrelated").returncode, 0)
        self.assertNotEqual(self.cli("catalog", "interview", "--offset", "-1").returncode, 0)
        (self.root / "interview/transcripts/leak.json").symlink_to(self.root / "unrelated/transcripts/take-75.json")
        self.assertEqual(self.page("--find", "missing reveal"), out)
