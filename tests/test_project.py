"""Tests for tools/project.py. Offline; uses a temporary projects root and synthesized media."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TOOL = REPO / "tools" / "project.py"
HAS_FFMPEG = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))


class ProjectTool(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rail-project-test-"))
        self.root = self.tmp / "projects"
        self.root.mkdir()
        self.media = self.tmp / "media"
        self.media.mkdir()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def run_tool(self, *args, ok=True):
        env = {**os.environ, "RAIL_PROJECTS": str(self.root)}
        r = subprocess.run([sys.executable, str(TOOL), *args], capture_output=True, text=True, env=env)
        if ok:
            self.assertEqual(r.returncode, 0, r.stderr)
        return r

    def manifest(self, name):
        return json.loads((self.root / name / "project.json").read_text())

    def test_new_makes_skeleton_and_refuses_overwrite(self):
        self.run_tool("new", "museum", "--summary", "Why small museums are best")
        proj = self.root / "museum"
        for d in ["clips", "broll", "transcripts", "samples", "work", "renders"]:
            self.assertTrue((proj / d).is_dir(), d)
        self.assertIn("museum", (proj / "brief.md").read_text())
        m = self.manifest("museum")
        self.assertEqual((m["name"], m["status"], m["clips"], m["broll"]), ("museum", "planning", [], []))
        self.assertEqual(m["summary"], "Why small museums are best")
        r = self.run_tool("new", "museum", ok=False)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("already exists", r.stderr)
        self.assertNotEqual(self.run_tool("new", "../escape", ok=False).returncode, 0)

    def test_example_manifest_is_valid(self):
        m = json.loads((REPO / "projects" / "_example" / "project.json").read_text())
        for key in ["name", "created", "platform", "status", "summary", "clips", "broll", "music", "sfx", "renders"]:
            self.assertIn(key, m)

    @unittest.skipUnless(HAS_FFMPEG, "needs ffmpeg")
    def test_add_clip_and_broll_records_metadata(self):
        clip = self.media / "talk.mp4"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=108x192:rate=30:duration=1",
                        "-pix_fmt", "yuv420p", str(clip)], check=True)
        photo = self.media / "crater.jpg"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=red:size=64x64",
                        "-frames:v", "1", str(photo)], check=True)
        self.run_tool("new", "museum")
        self.run_tool("add", "museum", str(clip), "--about", "Me at the front desk", "--tags", "talking,desk")
        self.run_tool("add", "museum", str(clip))  # same name again gets a free name
        self.run_tool("add", "museum", str(photo), "--broll", "--about", "Meteor crater from the rim",
                      "--source", "https://example.org/crater", "--license", "CC BY 4.0", "--credit", "Jane Doe")
        m = self.manifest("museum")
        c = m["clips"][0]
        self.assertEqual(c["file"], "clips/talk.mp4")
        self.assertEqual(m["clips"][1]["file"], "clips/talk-2.mp4")
        self.assertAlmostEqual(c["duration"], 1.0, delta=0.1)
        self.assertAlmostEqual(c["fps"], 30.0, delta=0.01)
        self.assertEqual((c["width"], c["height"]), (108, 192))
        self.assertEqual(c["size"], clip.stat().st_size)
        self.assertEqual(c["original"], str(clip.resolve()))
        self.assertEqual(c["tags"], ["talking", "desk"])
        self.assertEqual(c["transcript"], "transcripts/talk.json")
        b = m["broll"][0]
        self.assertEqual((b["file"], b["kind"], b["license"], b["credit"]), ("broll/crater.jpg", "photo", "CC BY 4.0", "Jane Doe"))
        self.assertTrue((self.root / "museum" / "broll" / "crater.jpg").exists())
        self.assertTrue(clip.exists())  # original untouched

    @unittest.skipUnless(HAS_FFMPEG, "needs ffmpeg")
    def test_add_rotated_phone_clip_is_portrait(self):
        flat, clip = self.media / "flat.mp4", self.media / "phone.mov"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=192x108:rate=30:duration=0.5",
                        "-pix_fmt", "yuv420p", str(flat)], check=True)
        subprocess.run(["ffmpeg", "-v", "error", "-display_rotation", "-90", "-i", str(flat), "-c", "copy", str(clip)],
                       check=True)
        self.run_tool("new", "phone")
        self.run_tool("add", "phone", str(clip))
        c = self.manifest("phone")["clips"][0]
        self.assertEqual((c["width"], c["height"]), (108, 192))

    def test_add_errors(self):
        self.assertNotEqual(self.run_tool("add", "nope", __file__, ok=False).returncode, 0)
        self.run_tool("new", "a")
        r = self.run_tool("add", "a", str(self.media / "missing.mov"), ok=False)
        self.assertIn("not a file", r.stderr)

    def test_find_searches_manifests_and_transcripts(self):
        self.run_tool("new", "museum", "--summary", "Small museums are the best")
        self.run_tool("new", "climbing")
        proj = self.root / "museum"
        m = self.manifest("museum")
        m["clips"].append({"file": "clips/IMG_1.MOV", "about": "Standing at the crater rim", "tags": ["outdoor"],
                           "transcript": "transcripts/IMG_1.json"})
        m["broll"].append({"file": "broll/crater.jpg", "kind": "photo", "about": "Aerial crater photo", "tags": ["crater"]})
        (proj / "project.json").write_text(json.dumps(m))
        (proj / "transcripts" / "IMG_1.json").write_text(json.dumps({
            "source": "/x/IMG_1.MOV", "language": "en",
            "segments": [{"start": 3.2, "end": 5.9, "text": " The Meteor Crater is huge.", "words": []},
                         {"start": 6.0, "end": 7.0, "text": " Anyway.", "words": []}]}))
        (proj / "transcripts" / "cues.json").write_text(json.dumps([{"start": 1, "end": 2, "text": "Crater cue"}]))
        (self.root / "climbing" / "project.json").write_text("{not json")  # broken manifests are skipped

        out = self.run_tool("find", "crater").stdout
        self.assertIn("museum  clips/IMG_1.MOV 3.20-5.90s  [speech]  The Meteor Crater is huge.", out)
        self.assertIn("broll/crater.jpg", out)
        self.assertIn("museum  clips/cues 1.00-2.00s  [speech]  Crater cue", out)  # a cue-list transcript
        self.assertNotIn("Anyway", out)

        hits = json.loads(self.run_tool("find", "METEOR", "huge", "--json").stdout)
        self.assertEqual(len(hits), 1)
        self.assertEqual((hits[0]["kind"], hits[0]["start"]), ("speech", 3.2))
        self.assertTrue(hits[0]["path"].endswith("museum/clips/IMG_1.MOV"))

        self.assertIn("no matches", self.run_tool("find", "zebra").stdout)

    def test_find_skips_the_example(self):
        shutil.copytree(REPO / "projects" / "_example", self.root / "_example")
        self.assertIn("no matches", self.run_tool("find", "climbing").stdout)


if __name__ == "__main__":
    unittest.main()
