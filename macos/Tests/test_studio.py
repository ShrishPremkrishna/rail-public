"""Tests for tools/studio.py, on small synthetic media made with ffmpeg.

Run: python3 -m unittest Tests/test_studio.py  (needs ffmpeg and ffprobe; caption and text tests also need
Pillow, found through RAIL's .venv when RAIL_VENV or the repository .venv exists)."""
import json
import os
import re
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import time
import unittest
from pathlib import Path

try:
    import fcntl
except ImportError:
    fcntl = None

HERE = Path(__file__).resolve().parent
STUDIO = HERE.parent.parent / "tools" / "studio.py"
sys.path.insert(0, str(STUDIO.parent))
import studio


def find_venv():
    for cand in (os.environ.get("RAIL_VENV"), HERE.parent.parent / ".venv"):
        if cand and (Path(cand) / "bin" / "python").is_file():
            r = sp.run([str(Path(cand) / "bin" / "python"), "-c", "import PIL"], capture_output=True)
            if r.returncode == 0:
                return Path(cand)
    return None


VENV = find_venv()
HAVE_FFMPEG = bool(shutil.which("ffmpeg") and shutil.which("ffprobe"))


def ff(*args):
    sp.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True)


def probe(path):
    r = sp.run(["ffprobe", "-v", "error", "-show_entries",
                "stream=codec_type,codec_name,profile,width,height,pix_fmt,r_frame_rate,sample_rate,channels,"
                "color_transfer,color_primaries,color_space:format=duration", "-of", "json", str(path)],
               capture_output=True, text=True, check=True)
    d = json.loads(r.stdout)
    return {s["codec_type"]: s for s in d["streams"]}, float(d["format"].get("duration", 0))


def pixel(path, t, x, y):
    """RGB of the frame at t, at (x, y) as fractions of the frame."""
    r = sp.run(["ffmpeg", "-v", "error", "-ss", str(t), "-i", str(path), "-frames:v", "1", "-vf",
                f"crop=8:8:(iw-8)*{x}:(ih-8)*{y},scale=1:1", "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
               capture_output=True, check=True)
    return tuple(r.stdout[:3])


def loudness(path, start=None, dur=None):
    cut = ["-ss", str(start), "-t", str(dur)] if start is not None else []
    r = sp.run(["ffmpeg", "-nostats", *cut, "-i", str(path), "-af", "ebur128", "-f", "null", "-"],
               capture_output=True, text=True)
    return float(re.findall(r"I:\s+(-?[\d.]+) LUFS", r.stderr)[-1])


def red(c):
    return c[0] > 180 and c[1] < 80 and c[2] < 80


def blue(c):
    return c[2] > 180 and c[0] < 80 and c[1] < 80


@unittest.skipUnless(HAVE_FFMPEG, "needs ffmpeg")
class StudioTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="studio-test-"))
        cls.media = cls.tmp / "media"
        cls.media.mkdir()
        m = cls.media
        # A: portrait red, 440 Hz tone, 3 s. B: landscape with a red left and blue right half, rotated 90 like a
        # phone, no sound, 60 fps, 2 s. A photo, and a 2 s song to loop.
        ff("-f", "lavfi", "-i", "color=c=red:s=180x320:r=30:d=3", "-f", "lavfi", "-i", "sine=f=440:d=3:r=48000",
           "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", m / "A.mov")
        ff("-f", "lavfi", "-i", "color=c=red:s=160x180:r=60:d=2", "-f", "lavfi", "-i", "color=c=blue:s=160x180:r=60:d=2",
           "-filter_complex", "[0][1]hstack", "-c:v", "libx264", "-pix_fmt", "yuv420p", m / "b-flat.mp4")
        ff("-display_rotation", "90", "-i", m / "b-flat.mp4", "-c", "copy", m / "B.mp4")
        ff("-f", "lavfi", "-i", "color=c=green:s=200x150", "-frames:v", "1", m / "photo.jpg")
        ff("-f", "lavfi", "-i", "sine=f=220:d=2:r=44100", m / "song.mp3")

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="root-", dir=self.tmp))
        if VENV:
            (self.root / ".venv").symlink_to(VENV)
        self.proj = self.root / "projects" / "demo"
        for d in ("clips", "broll", "transcripts", "work"):
            (self.proj / d).mkdir(parents=True)
        (self.root / "music").mkdir()
        shutil.copy(self.media / "A.mov", self.proj / "clips" / "A.mov")
        shutil.copy(self.media / "B.mp4", self.proj / "clips" / "B.mp4")
        shutil.copy(self.media / "photo.jpg", self.proj / "broll" / "photo.jpg")
        shutil.copy(self.media / "song.mp3", self.root / "music" / "song.mp3")

    def studio(self, *args, ok=True):
        r = sp.run([sys.executable, str(STUDIO), *map(str, args)], capture_output=True, text=True, cwd=self.root)
        if ok and r.returncode:
            self.fail(f"studio {' '.join(map(str, args))} failed:\n{r.stderr}")
        return r

    def recipe(self, version, layers, **top):
        path = self.proj / "versions" / f"{version}.json"
        path.parent.mkdir(exist_ok=True)
        path.write_text(json.dumps({"schema": 1, **top, "layers": layers}))
        return path

    def v(self, id, src, start, end, **kw):
        return {"id": id, "type": "video", "src": src, "start": start, "end": end, "x": 0.5, "y": 0.5, **kw}

    # ---------------------------------------------------------------- init and edit

    def test_init_respects_manifest_order_without_inferred_voice_or_captions(self):
        (self.proj / "project.json").write_text(json.dumps({"clips": [{"file": "clips/B.mp4"}, {"file": "clips/A.mov"}]}))
        (self.proj / "work" / "A-voice.wav").write_bytes(b"")
        (self.proj / "transcripts" / "A.json").write_text('{"segments": []}')
        r = self.studio("init", self.proj, "v1")
        path = Path(r.stdout.strip().splitlines()[-1])
        self.assertEqual(path, (self.proj / "versions" / "v1.json").resolve())
        layers = json.loads(path.read_text())["layers"]
        self.assertEqual([l["src"] for l in layers[:2]], ["clips/B.mp4", "clips/A.mov"])
        self.assertAlmostEqual(layers[0]["end"], 2.0, places=2)
        self.assertAlmostEqual(layers[1]["start"], layers[0]["end"])
        self.assertEqual(len(layers), 2)
        self.assertFalse(any("voice" in layer for layer in layers))
        self.assertEqual(json.loads(path.read_text())["canvas"], "source")
        for l in layers:  # what the app's RailLayer decodes
            self.assertTrue({"id", "type", "start", "end", "x", "y"} <= set(l))
        again = self.studio("init", self.proj, "v1", ok=False)
        self.assertEqual(again.returncode, 2)
        self.assertIn("already has a recipe", again.stderr)

    def test_init_uses_latest_render_or_sample_for_a_project_without_recipes(self):
        (self.proj / "clips").rename(self.proj / "disconnected")
        (self.proj / "samples").mkdir()
        shutil.copy(self.media / "A.mov", self.proj / "samples" / "sample.mp4")
        layers = json.loads(Path(self.studio("init", self.proj, "s1").stdout.split()[-1]).read_text())["layers"]
        self.assertEqual([(l["src"], l.get("captions")) for l in layers], [("samples/sample.mp4", False)])
        (self.proj / "versions" / "s1.json").unlink()
        (self.proj / "renders").mkdir()
        shutil.copy(self.media / "B.mp4", self.proj / "renders" / "demo-v2.mp4")
        layers = json.loads(Path(self.studio("init", self.proj, "v1").stdout.split()[-1]).read_text())["layers"]
        self.assertEqual([l["src"] for l in layers], ["renders/demo-v2.mp4"])
        (self.proj / "disconnected").rename(self.proj / "clips")
        # once the project has recipes, new ones start from its clips
        layers = json.loads(Path(self.studio("init", self.proj, "v2").stdout.split()[-1]).read_text())["layers"]
        self.assertEqual([l["src"] for l in layers], ["clips/A.mov", "clips/B.mp4"])
        copy = json.loads(Path(self.studio("init", self.proj, "v3", "--from", "v1").stdout.split()[-1]).read_text())
        self.assertEqual(copy["layers"][0]["src"], "renders/demo-v2.mp4")

    def test_imports_then_folder_additions_and_explicit_order(self):
        (self.proj / "project.json").write_text(json.dumps({"clips": [{"file": "clips/B.mp4"}]}))
        (self.proj / "inputs").mkdir()
        shutil.copy(self.media / "A.mov", self.proj / "inputs" / "A.mov")
        (self.proj / "versions").mkdir()
        shutil.copy(self.media / "B.mp4", self.proj / "versions" / "flat.mp4")
        path = self.studio("init", self.proj, "v1").stdout.strip()
        self.assertEqual([l["src"] for l in json.loads(Path(path).read_bytes())["layers"]],
                         ["clips/B.mp4", "clips/A.mov", "inputs/A.mov"])
        path = self.studio("init", self.proj, "v2", "--clip", "inputs/A.mov", "--clip", "clips/B.mp4",
                           "--canvas", "portrait", "--fit", "cover").stdout.strip()
        recipe = json.loads(Path(path).read_bytes())
        self.assertEqual(recipe["canvas"], "portrait")
        self.assertEqual([l["src"] for l in recipe["layers"]], ["inputs/A.mov", "clips/B.mp4"])
        self.assertTrue(all(l["fit"] == "cover" for l in recipe["layers"]))
        _, out = self.compose({"segments": [{"clip": "versions/flat.mp4"}, {"clip": "inputs/A.mov"}]})
        self.assertFalse(json.loads(out.read_bytes())["layers"][0]["captions"])

    def test_text_correction_keeps_timing_and_checks_revision(self):
        cue = {"start": 0, "end": 1, "text": "Same"}
        path = self.recipe("v1", [
            self.v("shot", "clips/A.mov", 0, 3),
            dict(type="text", id="intro", x=0.5, y=0.1, start=0, end=1, text="Title"),
            dict(type="captions", id="sub", x=0.5, y=0.6, start=0, end=3,
                 cues=[cue, dict(cue, start=1, end=3)])], trim=[0.5, 2.5])
        wanted = json.loads(path.read_text())
        self.studio("edit", self.proj, "v1", "--layer", "sub", "--cue", "2", "--text=Corrected")
        wanted["layers"][2]["cues"][1]["text"] = "Corrected"
        self.assertEqual(json.loads(path.read_text()), wanted)
        self.studio("edit", self.proj, "v1", "--layer", "intro", "--text=- New")
        wanted["layers"][1]["text"] = "- New"
        self.assertEqual(json.loads(path.read_text()), wanted)
        for extra in [[], ["--cue", "0"], ["--cue", "3"], ["--cue", "2", "--expect-revision", "old"]]:
            self.studio("edit", self.proj, "v1", "--layer", "sub", "--text=Bad", *extra, ok=False)
            self.assertEqual(json.loads(path.read_text()), wanted)

    def test_edit_makes_a_missing_recipe_then_trims_and_moves(self):
        path = Path(self.studio("edit", self.proj, "v1", "--trim", "0.5", "4").stdout.split()[-1])
        recipe = json.loads(path.read_text())
        self.assertEqual(recipe["trim"], [0.5, 4.0])
        self.studio("edit", self.proj, "v1", "--move", "v2", "1.4", "0.25")
        v2 = next(l for l in json.loads(path.read_text())["layers"] if l["id"] == "v2")
        self.assertEqual((v2["x"], v2["y"]), (1.0, 0.25))
        self.studio("edit", self.proj, "v1", "--trim", "1", "99")
        self.assertEqual(json.loads(path.read_text())["trim"], [1.0, 5.0])  # clamped to the timeline
        self.studio("edit", self.proj, "v1", "--untrim")
        self.assertNotIn("trim", json.loads(path.read_text()))
        bad = self.studio("edit", self.proj, "v1", "--move", "nope", "0.5", "0.5", ok=False)
        self.assertEqual(bad.returncode, 2)
        self.assertIn("no layer 'nope'", bad.stderr)
        bad = self.studio("edit", self.proj, "v1", "--trim", "6", "7", ok=False)
        self.assertEqual(bad.returncode, 2)

    def test_check_rejects_unsafe_or_wrong_recipes(self):
        cases = [
            ([self.v("a", "../outside.mov", 0, 1)], "without '..'"),
            ([self.v("a", "/etc/passwd", 0, 1)], "without '..'"),
            ([self.v("a", "clips/A.mov", 0, 1, colour=1)], "unknown key"),
            ([{"id": "a", "type": "video", "src": "clips/A.mov", "start": 0, "end": 1, "y": 0.5}], "missing x"),
            ([self.v("a", "clips/A.mov", 0, 1), self.v("a", "clips/A.mov", 1, 2)], "used twice"),
            ([self.v("a", "clips/A.mov", 0, 2, **{"in": 2})], "it is 3.0"),
            ([self.v("a", "clips/A.mov", 1, 1)], "must be after start"),
            ([self.v("a", "clips/nope.mov", 0, 1)], "no file"),
            ([{**self.v("a", "clips/A.mov", 0, 1), "type": "sticker"}], "type must be"),
            ([self.v("a", "clips/A.mov", 0, 1, speed=9)], "between 0.5 and 4"),
            ([{"id": "m", "type": "music", "src": "music/song.mp3", "start": 0, "end": 1, "x": 0.5, "y": 0.5,
               "in": 5}], "past the end"),
        ]
        for layers, msg in cases:
            with self.subTest(msg=msg):
                self.recipe("bad", layers)
                r = self.studio("check", self.proj, "bad", ok=False)
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn(msg, r.stderr)
        self.recipe("bad", [self.v("a", "clips/A.mov", 0, 1)], trim=[2, 3])
        self.assertIn("trim", self.studio("check", self.proj, "bad", ok=False).stderr)
        self.assertIn("VERSION", self.studio("check", self.proj, "../x", ok=False).stderr)
        outside = self.tmp / "secret.mov"
        shutil.copy(self.media / "A.mov", outside)
        (self.proj / "clips" / "link.mov").symlink_to(outside)
        self.recipe("bad", [self.v("a", "clips/link.mov", 0, 1)])
        self.assertIn("links outside", self.studio("check", self.proj, "bad", ok=False).stderr)

    # ---------------------------------------------------------------- render

    def test_preview_reorders_trims_rotates_and_handles_a_clip_without_sound(self):
        # B (rotated, silent) plays first, then the end of A, then A's start again; trimmed to 0.5-4.5.
        self.recipe("v1", [self.v("b", "clips/B.mp4", 0, 2),
                           self.v("a", "clips/A.mov", 2, 4, **{"in": 1}),
                           self.v("a2", "clips/A.mov", 4, 5)], trim=[0.5, 4.5])
        out = Path(self.studio("render", self.proj, "v1", "--preview").stdout.strip().splitlines()[-1])
        self.assertEqual(out, (self.proj / "versions" / "v1.mp4").resolve())
        streams, dur = probe(out)
        self.assertAlmostEqual(dur, 4.0, delta=0.05)
        self.assertEqual((streams["video"]["width"], streams["video"]["height"]), (720, 1280))
        self.assertEqual(streams["video"]["r_frame_rate"], "30/1")  # previews cap at 30
        self.assertEqual((streams["audio"]["sample_rate"], streams["audio"]["channels"]), ("48000", 2))
        # Check rotation across both halves, away from the compressed red/blue seam.
        top = [pixel(out, 0.5, x, 0.1) for x in (0.1, 0.5, 0.9)]
        bottom = [pixel(out, 0.5, x, 0.9) for x in (0.1, 0.5, 0.9)]
        self.assertTrue((all(map(red, top)) and all(map(blue, bottom)))
                        or (all(map(blue, top)) and all(map(red, bottom))), (top, bottom))
        self.assertTrue(red(pixel(out, 2.0, 0.5, 0.5)))
        self.assertLess(loudness(out, 0.1, 1.2), -60)        # B has no sound
        self.assertGreater(loudness(out, 1.7, 2.0), -30)     # A's tone
        # a second render reuses every prepared piece
        again = self.studio("render", self.proj, "v1", "--preview")
        self.assertNotIn("preparing", again.stderr)

    def test_final_meets_export_spec_with_layers_music_and_stems(self):
        self.recipe("v1", [
            self.v("a", "clips/A.mov", 0, 3),
            self.v("pip", "clips/B.mp4", 0.5, 2, w=0.3, h=0.3, fit="contain", mute=True, x=0.8, y=0.2),
            {"id": "photo", "type": "image", "src": "broll/photo.jpg", "start": 1, "end": 2, "x": 0.5, "y": 0.5},
            {"id": "m", "type": "music", "src": "music/song.mp3", "start": 0, "end": 3, "x": 0.5, "y": 0.5,
             "loop": True, "fade_out": 0.5},
            {"id": "s", "type": "sfx", "src": "music/song.mp3", "start": 2, "end": 2.4, "x": 0.5, "y": 0.5},
        ])
        out = Path(self.studio("render", self.proj, "v1", "--preset", "tiktok", "--format", "mov").stdout.split()[-1])
        self.assertEqual(out, (self.proj / "renders" / "v1.mov").resolve())
        streams, dur = probe(out)
        v, a = streams["video"], streams["audio"]
        self.assertAlmostEqual(dur, 3.0, delta=0.05)
        self.assertEqual((v["codec_name"], v["profile"], v["pix_fmt"]), ("h264", "High", "yuv420p"))
        self.assertEqual((v["width"], v["height"]), (1080, 1920))
        self.assertEqual((v["color_primaries"], v["color_transfer"], v["color_space"]), ("bt709",) * 3)
        self.assertEqual(v["r_frame_rate"], "30/1")  # A, the main footage, is 30 fps
        self.assertEqual((a["codec_name"], a["sample_rate"], a["channels"]), ("aac", "48000", 2))
        self.assertAlmostEqual(loudness(out), -14, delta=0.7)
        g = pixel(out, 1.5, 0.5, 0.5)
        self.assertTrue(g[1] > 100 and g[0] < 60, g)               # the photo, centred
        self.assertTrue(red(pixel(out, 1.5, 0.5, 0.95)))           # A around it
        pip = [pixel(out, 1.0, 0.8, y) for y in (0.17, 0.23)]
        self.assertTrue(any(blue(c) for c in pip), pip)            # B picture-in-picture, upper right
        stems = self.proj / "work" / "studio" / "v1"
        for stem in ("voice-stem.wav", "bed-stem.wav"):
            self.assertAlmostEqual(probe(stems / stem)[1], 3.0, delta=0.05)
        self.assertEqual([p.name for p in (self.proj / "work" / "studio").iterdir() if p.name.startswith("tmp")], [])

    def test_project_exports_preserve_each_mix_and_link_to_the_preview(self):
        manifest = self.proj / "project.json"
        manifest.write_text(json.dumps({"displayName": "Café", "renders": []}))
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        preview = Path(self.studio("render", self.proj, "v1", "--preview").stdout.strip())
        receipt = json.loads((self.proj / "work/previews" / (preview.name + ".json")).read_bytes())["receipt"]
        first = self.proj / "renders" / "first cut.mp4"
        args = ["render", self.proj, "v1", "--preset", "youtube", "--expect-revision", receipt["revision"]]
        self.assertNotIn("Instagram", self.studio(*args, "--output", first).stderr)
        before = manifest.read_bytes()
        self.assertNotEqual(self.studio(*args, "--output", first, "--no-clobber", ok=False).returncode, 0)
        self.assertEqual(manifest.read_bytes(), before)
        self.studio("edit", self.proj, "v1", "--trim", 0, 0.5)
        self.assertIn("changed", self.studio(*args, ok=False).stderr)
        self.studio("render", self.proj, "v1", "--preset", "tiktok", "--format", "mov")
        data = json.loads(manifest.read_bytes())
        self.assertEqual(data["displayName"], "Café")
        one, two = data["renders"]
        self.assertEqual(one["receipt"]["revision"], receipt["revision"])
        self.assertNotEqual(one["receipt"]["revision"], two["receipt"]["revision"])
        for row, duration in [(one, 1), (two, .5)]:
            self.assertEqual(row["audio_intent"], "voice")
            self.assertEqual(row["version"], "v1")
            for track in ["voice-stem.wav", "bed-stem.wav"]:
                self.assertAlmostEqual(probe(self.proj / row["stems"] / track)[1], duration, delta=.05)

    def test_named_exports_do_not_replace_an_earlier_file(self):
        (self.proj / "project.json").write_text("{}")
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        folder = self.proj / "renders"
        folder.mkdir(exist_ok=True)
        old = folder / f"{self.proj.name}-v1-youtube.mov"
        old.write_bytes(b"previous")
        path = Path(self.studio("render", self.proj, "v1", "--export", "--format", "mov",
                                "--preset", "youtube").stdout.strip())
        self.assertEqual(path.name, old.stem + "-2.mov")
        self.assertTrue(path.is_file())
        self.assertEqual(old.read_bytes(), b"previous")

    def test_cli_export_movie_preserves_source_and_records_each_delivery(self):
        source = self.proj / "versions" / "A.mp4"
        source.parent.mkdir()
        # An untagged SDR input must be converted to the output matrix, not just relabeled.
        ff("-f", "lavfi", "-i", "color=c=0x2c8956:s=320x180:r=30:d=1", "-c:v", "libx264", source)
        original = pixel(source, 0.25, 0.5, 0.5)
        before = source.stat()
        stamp = f"file-{before.st_size}-{before.st_mtime_ns}"
        missing = self.studio("render", self.proj, "A", "--export", ok=False)
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("versions/A.mp4", missing.stderr)
        command = [sys.executable, str(STUDIO.with_name("rail.py")), "export", "demo", "versions/A.mp4"]
        for preset, fmt, size in [("tiktok", "mp4", (1080, 1920)), ("shorts", "mov", (1080, 1920))]:
            process = sp.run([*command, "--preset", preset, "--format", fmt, "--expect-revision", stamp],
                             capture_output=True, text=True, cwd=self.root,
                             env={**os.environ, "RAIL_PROJECTS": str(self.proj.parent)})
            self.assertEqual(process.returncode, 0, process.stderr)
            output = Path(process.stdout.strip())
            self.assertEqual(output.suffix, "." + fmt)
            video = probe(output)[0]["video"]
            self.assertEqual((video["width"], video["height"]), size)
            result = pixel(output, 0.25, 0.5, 0.5)
            for actual, expected in zip(result, original):
                self.assertAlmostEqual(actual, expected, delta=5)
        self.assertEqual(list(source.parent.iterdir()), [source])
        rows = json.loads((self.proj / "project.json").read_text())["renders"]
        self.assertEqual([row["version"] for row in rows], ["versions/A.mp4"] * 2)
        self.assertEqual(len({row["stems"] for row in rows}), 2)
        os.utime(source, ns=(before.st_atime_ns, before.st_mtime_ns + 1000000000))
        stale = self.studio("render", self.proj, "versions/A.mp4", "--export", "--expect-revision", stamp, ok=False)
        self.assertNotEqual(stale.returncode, 0)
        self.assertIn("changed", stale.stderr)

    def test_original_export_of_a_finished_movie_is_an_exact_copy(self):
        source = self.proj / "versions" / "My cut.mp4"
        source.parent.mkdir()
        ff("-f", "lavfi", "-i", "color=blue:s=320x180:r=30:d=1", "-c:v", "libx264", source)
        run = lambda: Path(self.studio("render", self.proj, "versions/My cut.mp4", "--export", "--preset",
                                       "source").stdout.strip())
        first, second = run(), run()
        self.assertEqual(first.read_bytes(), source.read_bytes())
        self.assertEqual([first.name, second.name], [f"{self.proj.name}-My-cut-source{n}.mp4" for n in ("", "-2")])
        film = source.with_name("Film.mov")
        film.write_bytes(source.read_bytes())
        copy = self.studio("render", self.proj, "versions/Film.mov", "--export", "--preset", "source")
        self.assertEqual(Path(copy.stdout.strip()).read_bytes(), film.read_bytes())
        self.assertEqual(Path(copy.stdout.strip()).suffix, ".mov")
        named = source.rename(source.with_name(f"{self.proj.name}-reel.mp4"))
        third = self.studio("render", self.proj, f"versions/{named.name}", "--export", "--preset", "source")
        self.assertEqual(Path(third.stdout.strip()).name, f"{self.proj.name}-reel-source.mp4")
        (self.proj / "project.json").write_text('{"displayName": "Hike reel"}')
        names = []
        for name in ("hike-reel-v2.mp4", "opening.mp4"):
            named = named.rename(named.with_name(name))
            names.append(Path(self.studio("render", self.proj, f"versions/{name}", "--export", "--preset",
                                          "source").stdout.strip()).name)
        self.assertEqual(names, ["hike-reel-v2-source.mp4", "Hike-reel-opening-source.mp4"])

    def test_exporting_a_watched_preview_renders_its_recipe_at_full_quality(self):
        (self.proj / "project.json").write_text("{}")
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        preview = Path(self.studio("render", self.proj, "v1", "--preview").stdout.strip())
        self.assertEqual(probe(preview)[0]["video"]["width"], 720)
        out = Path(self.studio("render", self.proj, "versions/v1.mp4", "--export", "--preset", "tiktok").stdout.strip())
        self.assertEqual(probe(out)[0]["video"]["width"], 1080)
        self.assertEqual(json.loads((self.proj / "project.json").read_text())["renders"][0]["version"], "v1")
        # After the recipe moves on, the export is still the cut that was watched.
        self.studio("edit", self.proj, "v1", "--trim", 0, .5)
        result = self.studio("render", self.proj, "versions/v1.mp4", "--export", "--preset", "tiktok")
        self.assertIn("as it is", result.stderr)
        self.assertAlmostEqual(probe(Path(result.stdout.strip()))[1], 1, delta=.05)

    def test_a_finished_cut_replaces_its_preview_and_exports_as_it_is(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        preview = Path(self.studio("render", self.proj, "v1", "--preview").stdout.strip())
        cut = Path(self.studio("render", self.proj, "v1", "--finish", "--preset", "tiktok").stdout.strip())
        self.assertEqual(cut, preview)
        self.assertEqual(probe(cut)[0]["video"]["width"], 1080)
        export = lambda preset: Path(self.studio("render", self.proj, "versions/v1.mp4", "--export",
                                                 "--preset", preset).stdout.strip())
        self.assertEqual(export("tiktok").read_bytes(), cut.read_bytes())
        self.assertEqual(export("source").read_bytes(), cut.read_bytes())
        self.assertEqual(probe(export("instagram"))[0]["video"]["width"], 1440)
        # Its sound stems are on record for checking, and a later preview may replace it.
        record = json.loads((self.proj / "work/previews/v1.mp4.json").read_text())
        self.assertTrue((self.proj / record["stems"] / "voice-stem.wav").is_file())
        self.studio("render", self.proj, "v1", "--preview")
        self.assertEqual(probe(cut)[0]["video"]["width"], 720)
        cut.write_bytes(b"made by hand")
        self.assertIn("different cut", self.studio("render", self.proj, "v1", "--finish", ok=False).stderr)

    def test_preview_never_replaces_a_cut_made_another_way(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        cut = self.proj / "versions" / "v1.mp4"
        cut.write_bytes(b"made by hand")
        self.assertIn("different cut", self.studio("render", self.proj, "v1", "--preview", ok=False).stderr)
        self.assertEqual(cut.read_bytes(), b"made by hand")
        # The same holds when the other cut arrives while the preview is rendering.
        cut.unlink()
        render = studio.Render(studio.Project(str(self.proj)), "v1", True, "instagram", None, None)
        cut.write_bytes(b"made by hand")
        with self.assertRaisesRegex(Exception, "different cut"):
            render.execute()
        self.assertEqual(cut.read_bytes(), b"made by hand")

    def test_late_preview_does_not_overwrite_a_newer_cut(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        delayed = studio.Render(studio.Project(str(self.proj)), "v1", True, "instagram", None, None)
        self.studio("edit", self.proj, "v1", "--trim", 0, .5)
        preview = Path(self.studio("render", self.proj, "v1", "--preview").stdout.strip())
        sidecar = self.proj / "work/previews/v1.mp4.json"
        published = preview.read_bytes(), sidecar.read_bytes()
        with self.assertRaisesRegex(studio.RecipeError, "changed during rendering"):
            delayed.execute()
        self.assertEqual((preview.read_bytes(), sidecar.read_bytes()), published)
        self.assertEqual(self.leftovers(), [])

    def test_silent_project_still_gets_a_sound_track(self):
        self.recipe("v1", [self.v("b", "clips/B.mp4", 0, 2)])
        out = Path(self.studio("render", self.proj, "v1", "--preset", "youtube").stdout.split()[-1])
        streams, _ = probe(out)
        self.assertIn("audio", streams)
        self.assertEqual(streams["video"]["r_frame_rate"], "60/1")  # B's real rate

    def test_silent_source_canvas_and_contained_social_export(self):
        # Narrow edge stripes vanish if the landscape is cropped into a portrait frame.
        source = self.proj / "clips" / "wide.mp4"
        ff("-f", "lavfi", "-i", "color=white:s=320x180:r=30:d=1,drawbox=0:0:32:180:red:t=fill,"
           "drawbox=288:0:32:180:blue:t=fill", "-c:v", "libx264", source)
        (self.proj / "project.json").write_text("{}")
        recipe = Path(self.studio("init", self.proj, "wide", "--clip", "clips/wide.mp4",
                                  "--canvas", "source").stdout.strip())
        self.assertEqual(json.loads(recipe.read_bytes())["canvas"], "source")
        self.assertIn("1920x1080", self.studio("check", self.proj, "wide").stdout)
        for args, size in [(["--preview"], (1280, 720)), (["--export"], (1920, 1080)),
                           (["--export", "--preset", "tiktok", "--format", "mov"], (1080, 1920))]:
            with self.subTest(args=args):
                out = Path(self.studio("render", self.proj, "wide", *args).stdout.strip())
                streams, dur = probe(out)
                self.assertAlmostEqual(dur, 1, delta=.04)
                self.assertEqual((streams["video"]["width"], streams["video"]["height"]), size)
                self.assertTrue(red(pixel(out, .4, .04, .5)))
                self.assertTrue(blue(pixel(out, .4, .96, .5)))
                self.assertLess(loudness(out), -60)
                top = pixel(out, .4, .5, .1)
                if size == (1080, 1920):
                    self.assertLess(max(top), 10)
                else:
                    self.assertGreater(min(top), 230)
        records = json.loads((self.proj / "project.json").read_bytes())["renders"]
        self.assertEqual([r["preset"] for r in records], ["source", "tiktok"])
        self.assertEqual([r["audio_intent"] for r in records], ["silent", "silent"])
        self.assertEqual(records[0]["receipt"]["revision"], records[1]["receipt"]["revision"])

    def test_music_only_intent_tracks_trim_and_mute(self):
        (self.proj / "project.json").write_text("{}")
        self.recipe("music", [self.v("intro", "clips/A.mov", 0, .5),
                              self.v("quiet", "clips/A.mov", .5, 1.5, mute=True),
                              {"type": "music", "id": "bed", "src": "music/song.mp3", "start": .5,
                               "end": 1.5, "x": .5, "y": .5}], canvas="landscape", trim=[.5, 1.5])
        path = Path(self.studio("render", self.proj, "music", "--export").stdout.strip())
        self.assertGreater(loudness(path), -30)
        record = json.loads((self.proj / "project.json").read_bytes())["renders"][0]
        self.assertEqual(record["audio_intent"], "music")

    def test_corrupt_clip_names_input_and_preserves_prior_preview(self):
        self.recipe("cut", [self.v("take", "clips/A.mov", 0, .3)], canvas="source")
        preview = Path(self.studio("render", self.proj, "cut", "--preview").stdout.strip())
        original = preview.read_bytes()
        (self.proj / "clips" / "A.mov").write_bytes(b"damaged")
        r = self.studio("render", self.proj, "cut", "--preview", ok=False)
        self.assertEqual(r.returncode, 2)
        self.assertIn("A.mov", r.stderr)
        self.assertEqual(preview.read_bytes(), original)

    def test_square_mixed_rotation_and_composition(self):
        shutil.copy(self.media / "b-flat.mp4", self.proj / "clips" / "flat.mp4")
        self.recipe("sq", [self.v("flat", "clips/flat.mp4", 0, .5),
                           self.v("upright", "clips/B.mp4", .5, 1)], canvas="square", fps=30)
        _, new = self.compose({"segments": [{"version": "sq"}]})
        self.assertEqual(json.loads(new.read_bytes())["canvas"], "square")
        for args, side in [(["--preview"], 720), (["--preset", "source"], 1080)]:
            out = Path(self.studio("render", self.proj, "new", *args).stdout.strip())
            v = probe(out)[0]["video"]
            self.assertEqual((v["width"], v["height"]), (side, side))
            self.assertTrue(red(pixel(out, .25, .1, .5)))
            self.assertTrue(blue(pixel(out, .25, .9, .5)))
            self.assertLess(max(pixel(out, .25, .5, .05)), 10)
            self.assertLess(max(pixel(out, .75, .05, .5)), 10)
            top, bottom = [pixel(out, .75, .5, y) for y in (.1, .9)]
            self.assertTrue((red(top) and blue(bottom)) or (blue(top) and red(bottom)))
        sample = self.proj / "work" / "portrait.png"
        self.sample("--clip", "clips/B.mp4", "--output", sample, "--canvas", "source")
        v = probe(sample)[0]["video"]
        self.assertEqual((v["width"], v["height"]), (1080, 1920))

    def test_variable_rate_display_aspect_and_sync(self):
        # A 4:3 display stored in 16:9 pixels. Keep timestamps while dropping every other
        # frame before the simultaneous blue flash and tone at 0.5s.
        path = self.proj / "clips" / "vfr.mp4"
        ff("-f", "lavfi", "-i", "color=red:s=320x180:r=60:d=1",
           "-f", "lavfi", "-i", "sine=f=440:d=0.5:r=48000",
           "-vf", "drawbox=0:0:320:180:blue:t=fill:enable='gte(t,0.5)',setsar=3/4,"
           "select='gte(t,0.5)+not(mod(n,2))'", "-af", "adelay=500:all=1",
           "-fps_mode", "vfr", "-c:v", "libx264", "-c:a", "aac", path)
        self.recipe("vfr", [self.v("vfr", "clips/vfr.mp4", 0, 1)], canvas="source")
        out = Path(self.studio("render", self.proj, "vfr", "--preview").stdout.strip())
        v = probe(out)[0]["video"]
        self.assertEqual((v["width"], v["height"]), (960, 720))
        self.assertTrue(red(pixel(out, .42, .5, .5)))
        self.assertTrue(blue(pixel(out, .55, .5, .5)))
        self.assertLess(loudness(out, 0, .45), -60)
        self.assertGreater(loudness(out, .55, .45), -40)

    def test_unsupported_pq_fails_before_render_sample_or_replace(self):
        path = self.proj / "clips" / "pq.mkv"
        ff("-f", "lavfi", "-i", "color=gray:s=320x180:d=1,format=yuv420p10le,"
           "setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc",
           "-c:v", "ffv1", path)
        self.recipe("pq", [self.v("pq", "clips/pq.mkv", 0, 1)], canvas="landscape")
        old = self.proj / "work" / "old.mp4"
        old.write_bytes(b"old")
        for args in [("check", self.proj, "pq"), ("render", self.proj, "pq", "--output", old),
                     ("sample", self.proj, "--clip", "clips/pq.mkv", "--output", old.with_suffix(".png"))]:
            r = self.studio(*args, ok=False)
            self.assertEqual(r.returncode, 2, r.stderr)
            self.assertIn("PQ HDR", r.stderr)
            self.assertIn("SDR BT.709 copy", r.stderr)
        self.assertEqual(old.read_bytes(), b"old")
        self.assertFalse(old.with_suffix(".png").exists())
        with self.assertRaisesRegex(studio.RecipeError, "canvas"):
            studio.normalize({"canvas": "typo", "layers": []})

    def test_hlg_phone_footage_is_tone_mapped_to_bt709(self):
        ff("-f", "lavfi", "-i", "color=c=gray:s=180x320:r=30:d=1", "-vf",
           "format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc",
           "-c:v", "libx265", "-x265-params", "log-level=none", "-tag:v", "hvc1", self.proj / "clips" / "hdr.mov")
        self.assertEqual(sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                 "stream=color_transfer", "-of", "csv=p=0", self.proj / "clips" / "hdr.mov"],
                                capture_output=True, text=True).stdout.strip(), "arib-std-b67")
        self.recipe("v1", [self.v("h", "clips/hdr.mov", 0, 1)])
        out = Path(self.studio("render", self.proj, "v1", "--preview").stdout.split()[-1])
        v = probe(out)[0]["video"]
        self.assertEqual((v["color_transfer"], v["color_primaries"], v["pix_fmt"]), ("bt709", "bt709", "yuv420p"))
        c = pixel(out, 0.5, 0.5, 0.5)
        self.assertTrue(max(c) - min(c) < 12 and 40 < c[0] < 230, c)  # still neutral grey, not blown out

    def test_render_never_writes_over_its_inputs(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        before = (self.proj / "clips" / "A.mov").read_bytes()
        for target in (self.proj / "clips" / "A.mov", self.proj / "clips" / "new.mp4", self.proj / "versions" / "x.mp4"):
            r = self.studio("render", self.proj, "v1", "--preview", "--output", target, ok=False)
            self.assertEqual(r.returncode, 2, r.stderr)
            self.assertIn("won't write", r.stderr)
        self.assertIn("absolute", self.studio("render", self.proj, "v1", "--output", "out.mp4", ok=False).stderr)
        self.assertEqual((self.proj / "clips" / "A.mov").read_bytes(), before)
        self.assertFalse((self.proj / "clips" / "new.mp4").exists())
        out = self.tmp / "exports" / "mine.mp4"
        self.assertEqual(Path(self.studio("render", self.proj, "v1", "--preview", "--output", out).stdout.split()[-1]),
                         out.resolve())

    # ---------------------------------------------------------------- stopping, leftovers, links, formats

    def leftovers(self):
        """Temporary files a render could leave: work folders, half-written pieces and outputs."""
        found = [p for p in self.proj.rglob("*") if p.name.startswith(("tmp-", "part-")) or ".part" in p.name]
        found += [p for p in (self.proj / "work" / "studio" / "cache").glob(".*")] if (
            self.proj / "work" / "studio" / "cache").is_dir() else []
        return found

    def our_ffmpegs(self):
        ps = sp.run(["ps", "-axo", "command"], capture_output=True, text=True).stdout
        return [line for line in ps.splitlines() if line.startswith("ffmpeg") and str(self.root.resolve()) in line]

    def long_recipe(self):
        ff("-f", "lavfi", "-i", "testsrc2=s=360x640:r=30:d=30", "-f", "lavfi", "-i", "sine=f=330:d=30:r=48000",
           "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", self.proj / "clips" / "long.mov")
        self.recipe("v1", [self.v(f"p{i}", "clips/long.mov", i * 5, i * 5 + 5, **{"in": 25 - i * 5})
                           for i in range(6)])

    def stop_render_when(self, marker, *args):
        proc = sp.Popen([sys.executable, str(STUDIO), "render", str(self.proj), "v1", *args], cwd=self.root,
                        stdout=sp.PIPE, stderr=sp.PIPE, text=True)
        seen = []
        for line in proc.stderr:
            seen.append(line)
            if marker in line:
                time.sleep(0.4)  # let ffmpeg get going and write part files
                proc.send_signal(signal.SIGTERM)
                break
        out, err = proc.communicate(timeout=60)
        return proc.returncode, "".join(seen) + err, out

    def test_sigterm_mid_render_kills_ffmpeg_and_leaves_no_temporary_files(self):
        self.long_recipe()
        for marker, args in (("preparing", ()), ("rendering final", ()), ("rendering preview", ("--preview",))):
            with self.subTest(stage=marker):
                code, err, out = self.stop_render_when(marker, *args)
                self.assertEqual(code, 128 + signal.SIGTERM, err)
                self.assertIn("stopped", err)
                self.assertEqual(out.strip(), "")                       # no path: nothing was delivered
                self.assertEqual(self.leftovers(), [])
                self.assertEqual(self.our_ffmpegs(), [])
                self.assertFalse((self.proj / "renders" / "v1.mp4").exists())
        # after a stop, the next render still works
        self.studio("render", self.proj, "v1", "--preview")
        self.assertEqual(self.leftovers(), [])

    @unittest.skipUnless(fcntl, "needs fcntl")
    def test_a_render_sweeps_what_killed_renders_left_but_not_live_ones(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        work, renders = self.proj / "work" / "studio", self.proj / "renders"
        (work / "cache").mkdir(parents=True)
        renders.mkdir()

        def folder(name, lock=True, part=None, age=0):
            d = work / name
            d.mkdir()
            (d / "big.mp4").write_bytes(b"x" * 1000)
            if lock:
                (d / "lock").write_bytes(b"")
            if part:
                (d / "parts").write_text(f"{part}\n")
            if age:
                os.utime(d, (time.time() - age, time.time() - age))
            return d

        dead_part = renders / ".v1.99999.part.mp4"
        dead_part.write_bytes(b"x" * 1000)
        dead = folder("tmp-v1-dead", part=dead_part)
        unrelated = self.tmp / ".outside.123.part.mp4"
        unrelated.write_bytes(b"preserve")
        folder("tmp-v1-outside", part=unrelated)
        clip = self.proj / "clips" / "A.mov"
        greedy = folder("tmp-v1-greedy", part=clip)                    # a listed path that isn't a part file
        live = folder("tmp-v1-live", part=renders / ".v1.1.part.mp4")
        held = os.open(live / "lock", os.O_RDWR)
        fcntl.flock(held, fcntl.LOCK_EX)
        self.addCleanup(os.close, held)
        old = folder("tmp-v1-old", lock=False, age=7 * 3600)
        fresh = folder("tmp-v1-fresh", lock=False)
        stale_cache = work / "cache" / ".seg-x.123.part.mp4"
        stale_cache.write_bytes(b"x")
        os.utime(stale_cache, (time.time() - 7 * 3600,) * 2)
        self.studio("render", self.proj, "v1", "--preview")
        self.assertFalse(dead.exists() or dead_part.exists() or greedy.exists() or old.exists() or stale_cache.exists())
        self.assertTrue(clip.exists())
        self.assertTrue(unrelated.exists())
        self.assertTrue((live / "big.mp4").exists() and fresh.exists())

    def test_refuses_links_that_lead_out_of_the_project(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 1)])
        outside = self.tmp / f"outside-{self._testMethodName}"
        outside.mkdir()
        for name, cmd in (("renders", ["render", self.proj, "v1"]),
                          ("work", ["render", self.proj, "v1", "--preview"]),
                          ("versions", ["edit", self.proj, "v1", "--trim", "0", "0.5"])):
            with self.subTest(link=name):
                real = self.proj / name
                kept = None
                if real.exists():
                    kept = real.rename(self.proj / f"{name}.real")
                real.symlink_to(outside, target_is_directory=True)
                try:
                    r = self.studio(*cmd, ok=False)
                    self.assertEqual(r.returncode, 2, r.stderr)
                    self.assertIn("leads outside the project", r.stderr)
                    self.assertEqual(list(outside.iterdir()), [])
                finally:
                    real.unlink()
                    if kept:
                        kept.rename(real)
        (self.proj / "renders").mkdir(exist_ok=True)
        (self.proj / "renders" / "v1.mp4").symlink_to(outside / "x.mp4")
        r = self.studio("render", self.proj, "v1", ok=False)
        self.assertIn("leads outside the project", r.stderr)

    def test_supported_file_types(self):
        shutil.copy(self.media / "A.mov", self.proj / "clips" / "A.m4v")
        ff("-f", "lavfi", "-i", "color=c=red:s=180x320:r=30:d=1", "-c:v", "libvpx-vp9", "-deadline", "realtime",
           self.proj / "clips" / "W.webm")
        ff("-f", "lavfi", "-i", "sine=f=500:d=1", self.proj / "clips" / "fx.wav")
        ff("-f", "lavfi", "-i", "sine=f=500:d=1", "-c:a", "aac", self.proj / "clips" / "fx.m4a")
        self.recipe("v1", [self.v("m", "clips/A.m4v", 0, 1), self.v("w", "clips/W.webm", 1, 2),
                           {"id": "s1", "type": "sfx", "src": "clips/fx.wav", "start": 0, "end": 1, "x": .5, "y": .5},
                           {"id": "s2", "type": "sfx", "src": "clips/fx.m4a", "start": 1, "end": 2, "x": .5, "y": .5}])
        for ext, container in ((".mp4", "mp4"), (".m4v", "mp4"), (".mov", "mov")):
            for preview in (["--preview"], []):
                with self.subTest(ext=ext, preview=bool(preview)):
                    target = self.tmp / f"types-{self._testMethodName}" / f"out{ext}"
                    out = Path(self.studio("render", self.proj, "v1", *preview, "--output", target).stdout.split()[-1])
                    self.assertEqual(out, target.resolve())
                    fmt = sp.run(["ffprobe", "-v", "error", "-show_entries", "format=format_name", "-of", "csv=p=0",
                                  out], capture_output=True, text=True).stdout
                    self.assertIn(container, fmt)
                    self.assertAlmostEqual(probe(out)[1], 2.0, delta=0.05)
        out = Path(self.studio("render", self.proj, "v1", "--format", "mov").stdout.split()[-1])
        self.assertEqual(out.name, "v1.mov")
        if shutil.which("sips"):  # macOS: an iPhone-style tiled HEIC must come out whole, not as one 512 px tile
            ff("-f", "lavfi", "-i", "testsrc2=s=2000x1500", "-frames:v", "1", self.tmp / "big.jpg")
            sp.run(["sips", "-s", "format", "heic", self.tmp / "big.jpg", "--out", self.proj / "broll" / "big.heic"],
                   capture_output=True, check=True)
            self.recipe("h", [self.v("m", "clips/A.m4v", 0, 1),
                              {"id": "p", "type": "image", "src": "broll/big.heic", "start": 0, "end": 1, "x": .5,
                               "y": .5, "w": 1, "h": 1}])
            self.studio("render", self.proj, "h", "--preview")
            sizes = {sp.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", f],
                            capture_output=True, text=True).stdout.strip()
                     for f in (self.proj / "work" / "studio" / "cache").glob("img-*.png")}
            self.assertEqual(sizes, {"720,540"})
        for bad in (["--output", self.tmp / "x.mkv"], ["--format", "mov", "--output", self.tmp / "x.mp4"]):
            self.assertEqual(self.studio("render", self.proj, "v1", *bad, ok=False).returncode, 2)

    def test_a_layer_from_another_project_and_the_root_media(self):
        other = self.root / "projects" / "older" / "renders"
        other.mkdir(parents=True)
        shutil.copy(self.media / "B.mp4", other / "final.mp4")
        self.recipe("v1", [self.v("o", "projects/older/renders/final.mp4", 0, 1)])
        self.assertIn("1 layers", self.studio("check", self.proj, "v1").stdout)

    @unittest.skipUnless(VENV, "needs Pillow in RAIL's .venv")
    def test_captions_and_text_render(self):
        (self.proj / "transcripts" / "A.json").write_text(json.dumps({"segments": [{"words": [
            {"text": "hello", "start": 0.1, "end": 0.5}, {"text": "there", "start": 0.6, "end": 1.0}]}]}))
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 2),
                           {"id": "t", "type": "text", "text": "Day one", "start": 0, "end": 2, "x": 0.5, "y": 0.2,
                            "color": "#00FF00"},
                           {"id": "c", "type": "captions", "start": 0, "end": 2, "x": 0.5, "y": 0.5714}])
        r = self.studio("check", self.proj, "v1")
        self.assertIn("1 cues", r.stdout)
        out = Path(self.studio("render", self.proj, "v1", "--preview").stdout.split()[-1])
        frame = self.tmp / "frame.png"
        ff("-ss", "0.7", "-i", out, "-frames:v", "1", frame)
        rows = sp.run(["ffmpeg", "-v", "error", "-i", frame, "-vf", "format=rgb24", "-f", "rawvideo", "-"],
                      capture_output=True, check=True).stdout
        w = 720

        def band_has(y0, y1, test):
            return any(test(rows[(y * w + x) * 3:(y * w + x) * 3 + 3]) for y in range(y0, y1, 2) for x in range(0, w, 2))

        self.assertTrue(band_has(700, 760, lambda c: min(c) > 230))                       # white caption
        self.assertTrue(band_has(230, 290, lambda c: c[1] > 200 and c[0] < 80))          # green title
        self.assertFalse(band_has(1000, 1100, lambda c: min(c) > 230))                   # nothing elsewhere

    # ---------------------------------------------------------------- RAIL captions and sample

    def test_captions_and_text_come_from_rails_own_captions_py(self):
        rail = studio.rail()
        self.assertEqual(Path(rail.__file__).name, "captions.py")
        self.assertEqual(Path(rail.__file__).parent.name, "tools")
        for forked in ("group", "WEAK", "HLG_TO_SDR", "FONTS"):   # nothing of RAIL's is copied into studio
            self.assertFalse(hasattr(studio, forked), forked)
        self.assertTrue(studio.hlg_chain().startswith(rail.HLG_TO_SDR))
        words = [{"text": t, "start": i * 0.3, "end": i * 0.3 + 0.25} for i, t in enumerate("so this is the one".split())]
        tr = self.proj / "transcripts" / "A.json"
        tr.write_text(json.dumps({"segments": [{"words": words}]}))
        layers = [{"id": "a", "type": "video", "in": 0.0, "speed": 1.0, "start": 0.0, "end": 3.0, "captions": True,
                   "_transcript": tr},
                  {"id": "c", "type": "captions", "start": 0, "end": 3, "cues": None, "max_words": 3,
                   "hide_under_images": True}]
        self.assertEqual(studio.caption_cues(layers[1], layers), rail.group(words, 3))
        if VENV:
            self.recipe("v1", [self.v("a", "clips/A.mov", 0, 2),
                               {"id": "c", "type": "captions", "start": 0, "end": 2, "x": .5, "y": .57}])
            out = self.studio("check", self.proj, "v1").stdout
            self.assertIn(f"captions and text: RAIL {Path(rail.__file__).resolve()}", out)

    @unittest.skipUnless(VENV, "needs Pillow in RAIL's .venv")
    def test_captions_without_rail_say_where_it_must_be(self):
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 2),
                           {"id": "c", "type": "captions", "start": 0, "end": 2, "x": .5, "y": .57,
                            "cues": [{"start": 0, "end": 1, "text": "hi"}]}])
        env = {k: v for k, v in os.environ.items() if k != "RAIL_SOURCE"}
        isolated = self.tmp / "studio.py"
        shutil.copyfile(STUDIO, isolated)
        for name in ("history.py", "render_store.py", "layout.py", "provenance.py"):
            shutil.copyfile(STUDIO.with_name(name), isolated.with_name(name))
        env["HOME"] = str(self.tmp)
        r = sp.run([sys.executable, str(isolated), "render", self.proj, "v1", "--preview"], capture_output=True,
                   text=True, cwd=self.root, env=env)
        self.assertEqual(r.returncode, 2, r.stderr)
        self.assertIn("RAIL's tools/captions.py", r.stderr)
        rail_root = Path(studio.rail().__file__).resolve().parent.parent
        env["RAIL_SOURCE"] = str(rail_root)
        r = sp.run([sys.executable, str(isolated), "render", self.proj, "v1", "--preview"], capture_output=True,
                   text=True, cwd=self.root, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)

    def sample(self, *args, ok=True):
        return self.studio("sample", self.proj, *args, ok=ok)

    def test_sample_renders_one_framed_frame_without_touching_versions(self):
        shutil.copy(self.media / "b-flat.mp4", self.proj / "clips" / "halves.mp4")   # red left, blue right
        out = self.tmp / f"sample-{self._testMethodName}.png"
        r = self.sample("--clip", "clips/halves.mp4", "--output", out)
        self.assertEqual(Path(r.stdout.split()[-1]), out.resolve())
        v = probe(out)[0]["video"]
        self.assertEqual((v["width"], v["height"]), (1440, 2560))
        self.assertTrue(red(pixel(out, 0, 0.1, 0.5)) and blue(pixel(out, 0, 0.9, 0.5)))  # cover crop, centred
        self.sample("--clip", "clips/halves.mp4", "--at", "1.2", "--zoom", "2", "--fx", "0", "--output", out,
                    "--preset", "tiktok")
        v = probe(out)[0]["video"]
        self.assertEqual((v["width"], v["height"]), (1080, 1920))
        self.assertTrue(red(pixel(out, 0, 0.9, 0.5)))                                   # zoomed into the left
        self.assertFalse((self.proj / "versions").exists())
        self.assertEqual([p for p in (self.proj / "work" / "studio").iterdir() if p.name.startswith("tmp")], [])
        self.assertEqual(list(out.parent.glob(f".{out.stem}.*part*")), [])

    @unittest.skipUnless(VENV, "needs Pillow in RAIL's .venv")
    def test_sample_draws_rails_caption_line_with_its_options(self):
        out = self.tmp / f"sample-{self._testMethodName}.jpg"
        self.sample("--clip", "clips/A.mov", "--text", "title here", "--y", "0.3", "--color", "#00FF00",
                    "--size", "0.08", "--output", out)
        frame = self.tmp / "sample-frame.rgb"
        ff("-i", out, "-vf", "scale=144:256", "-f", "rawvideo", "-pix_fmt", "rgb24", frame)
        rgb = frame.read_bytes()
        green = [y for y in range(256) for x in range(144)
                 if rgb[(y * 144 + x) * 3 + 1] > 180 and rgb[(y * 144 + x) * 3] < 120]
        self.assertTrue(green, "no green text")
        self.assertTrue(all(abs(y / 256 - 0.3) < 0.05 for y in green), (min(green), max(green)))

    def test_sample_rejects_bad_arguments(self):
        out = self.tmp / "s.png"
        cases = [(["--clip", "clips/A.mov", "--output", "s.png"], "absolute"),
                 (["--clip", "clips/A.mov", "--output", self.tmp / "s.gif"], ".png or .jpg"),
                 (["--clip", "clips/A.mov", "--output", self.proj / "clips" / "s.png"], "clips/"),
                 (["--clip", "clips/A.mov", "--at", "9", "--output", out], "past the end"),
                 (["--clip", "clips/A.mov", "--zoom", "5", "--output", out], "between 1 and 3"),
                 (["--clip", "clips/A.mov", "--color", "red", "--output", out], "#RRGGBB"),
                 (["--clip", "clips/A.mov", "--y", "2", "--output", out], "between 0 and 1"),
                 (["--clip", "../A.mov", "--output", out], "without '..'"),
                 (["--clip", "music/song.mp3", "--output", out], "no picture"),
                 (["--output", out], "--clip")]
        for args, msg in cases:
            with self.subTest(msg=msg):
                r = self.sample(*args, ok=False)
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn(msg, r.stderr)
                self.assertFalse(out.exists())

    # ---------------------------------------------------------------- compose

    def compose(self, request, name="new.json", ok=True):
        req = self.tmp / f"req-{self._testMethodName}-{name}"
        req.write_text(json.dumps(request) if not isinstance(request, str) else request)
        out = self.proj / "versions" / name
        return self.studio("compose", self.proj, req, out, ok=ok), out

    def two_versions(self):
        self.recipe("v1", [
            self.v("a", "clips/A.mov", 0, 3),
            {"id": "title", "type": "text", "text": "Day one", "start": 0, "end": 1, "x": .5, "y": .2},
            {"id": "c", "type": "captions", "start": 0, "end": 3, "x": .5, "y": .57,
             "cues": [{"start": 0.5, "end": 1.5, "text": "hi"}, {"start": 1.6, "end": 2.5, "text": "yo"}]},
            {"id": "m", "type": "music", "src": "music/song.mp3", "start": 0, "end": 3, "x": .5, "y": .5,
             "fade_in": 0.5}])
        self.recipe("v2", [
            self.v("a", "clips/A.mov", 0, 2),
            self.v("b", "clips/B.mp4", 2, 4, speed=0.5),
            {"id": "m", "type": "music", "src": "music/song.mp3", "start": 0, "end": 5, "x": .5, "y": .5,
             "in": 0.25, "fade_in": 1, "loop": True},
            {"id": "boom", "type": "sfx", "src": "music/song.mp3", "start": 3.2, "end": 3.6, "x": .5, "y": .5}],
            trim=[1, 4.5])

    def test_compose_raw_takes_and_titles(self):
        _, out = self.compose({"segments": [
            {"clip": "clips/B.mp4", "title": "First"}, {"clip": "clips/A.mov", "start": 1, "title": "Second"}]})
        recipe = json.loads(out.read_text())
        self.assertEqual(recipe["canvas"], "source")
        layers = recipe["layers"]
        self.assertEqual([(l["start"], l["end"]) for l in layers], [(0, 2), (0, 2), (2, 4), (2, 4)])
        self.assertEqual(layers[2]["in"], 1)
        self.assertEqual(layers[3]["text"], "Second")
        self.assertEqual(len(set(l["id"] for l in layers)), 4)
        self.compose({"segments": [{"clip": "../bad.mov"}]}, name="invalid.json", ok=False)

    def test_compose_plays_v1_opening_then_v2_ending(self):
        self.two_versions()
        # v1's first 2 s, then v2 from 2 s on its displayed (trimmed, 1-4.5) clock: untrimmed 3-4.5
        r, out = self.compose({"segments": [{"version": "v1", "start": 0, "end": 2}, {"version": "v2", "start": 2}]})
        self.assertEqual(Path(r.stdout.split()[-1]), out.resolve())
        recipe = json.loads(out.read_text())
        self.assertNotIn("trim", recipe)
        self.assertIn("v1 0-2 s", recipe["note"])
        got = {l["id"]: l for l in recipe["layers"]}
        self.assertEqual(list(got), ["a", "title", "c", "m", "b", "m-2", "boom"])  # v2's "a" isn't on screen
        self.assertEqual((got["a"]["start"], got["a"]["end"], got["a"].get("in", 0)), (0, 2, 0))
        self.assertEqual([(c["start"], c["end"], c["text"]) for c in got["c"]["cues"]],
                         [(0.5, 1.5, "hi"), (1.6, 2.0, "yo")])                     # cut at the join
        self.assertEqual(got["m"]["fade_in"], 0.5)                                    # starts where it did
        b = got["b"]                                     # v2 2-4 at half speed, shown 3-4: 1 s in = 0.5 s of source
        self.assertEqual((b["start"], b["end"], b["in"], b["speed"]), (2, 3, 0.5, 0.5))
        m2 = got["m-2"]
        self.assertEqual((m2["start"], m2["end"], m2["in"], m2["loop"]), (2, 3.5, 3.25, True))
        self.assertNotIn("fade_in", m2)                                               # it now starts mid-track
        self.assertEqual((got["boom"]["start"], got["boom"]["end"]), (2.2, 2.6))
        for l in recipe["layers"]:
            self.assertTrue({"id", "type", "start", "end", "x", "y"} <= set(l))
        # the new version renders on its own, from the original sources
        self.assertIn("7 layers, 3.500 s", self.studio("check", self.proj, "new").stdout)
        video = Path(self.studio("render", self.proj, "new", "--preview").stdout.split()[-1])
        self.assertAlmostEqual(probe(video)[1], 3.5, delta=0.05)
        self.assertTrue(red(pixel(video, 1.0, 0.5, 0.5)))
        top, bottom = pixel(video, 2.8, 0.5, 0.1), pixel(video, 2.8, 0.5, 0.9)
        self.assertTrue(blue(top) or blue(bottom), (top, bottom))
        # deterministic, and it never touched the versions it read
        before = {v: (self.proj / "versions" / f"{v}.json").read_bytes() for v in ("v1", "v2")}
        _, again = self.compose({"segments": [{"version": "v1", "start": 0, "end": 2}, {"version": "v2", "start": 2}]},
                                name="again.json")
        self.assertEqual(json.loads(again.read_text()), recipe)
        self.assertEqual(before, {v: (self.proj / "versions" / f"{v}.json").read_bytes() for v in ("v1", "v2")})

    def test_compose_reorders_one_version_and_carries_transcript_captions(self):
        (self.proj / "transcripts" / "A.json").write_text(json.dumps({"segments": [{"words": [
            {"text": "one", "start": 0.2, "end": 0.5}, {"text": "two.", "start": 2.2, "end": 2.5}]}]}))
        self.recipe("v1", [self.v("a", "clips/A.mov", 0, 3),
                           {"id": "c", "type": "captions", "start": 0, "end": 3, "x": .5, "y": .57}])
        _, out = self.compose({"segments": [{"version": "v1", "start": 2}, {"version": "v1", "end": 1}]})
        recipe = json.loads(out.read_text())
        layers = [(l["id"], l["start"], l["end"], l.get("in")) for l in recipe["layers"]]
        self.assertEqual(layers, [("a", 0, 1, 2), ("c", 0, 1, None), ("a-2", 1, 2, None), ("c-2", 1, 2, None)])
        norm = studio.normalize(recipe)[0]
        studio.sources(studio.Project(str(self.proj)), norm)
        cues = [(c["text"], round(c["start"], 2)) for l in norm if l["type"] == "captions"
                for c in studio.caption_cues(l, norm)]
        self.assertEqual(cues, [("two", 0.2), ("one", 1.2)])                    # each word moved with its clip

    def test_compose_rejects_bad_requests_and_never_overwrites(self):
        self.two_versions()
        cases = [
            ({"segments": []}, "1 to"),
            ({"segments": [{"version": "v1"}], "extra": 1}, "nothing else"),
            ({"segments": [{"version": "v9"}]}, "no recipe"),
            ({"segments": [{"version": "../v1"}]}, "version name"),
            ({"segments": [{"version": "v1", "clip": "x"}]}, "nothing else"),
            ({"segments": [{"version": "v1", "end": 9}]}, "is 3.000 s long"),
            ({"segments": [{"version": "v2", "start": 3.5}]}, "at or past the end"),
            ({"segments": [{"version": "v1", "start": 2, "end": 1}]}, "must be after start"),
            ({"segments": [{"version": "v1", "start": -1}]}, "between 0"),
            ({"segments": [{"version": "v1", "start": "0"}]}, "must be a number"),
            ("not json", "readable JSON"),
            ([{"version": "v1"}], "nothing else"),
        ]
        for request, msg in cases:
            with self.subTest(msg=msg, request=request):
                r, out = self.compose(request, ok=False)
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn(msg, r.stderr)
                self.assertFalse(out.exists())
        good = {"segments": [{"version": "v1"}]}
        req = self.tmp / "good.json"
        req.write_text(json.dumps(good))
        existing = self.proj / "versions" / "v2.json"
        before = existing.read_bytes()
        for args, msg in (([req, existing], "already exists"), ([req, "versions/rel.json"], "absolute"),
                          ([req, self.proj / "versions" / "x.txt"], ".json"),
                          (["req.json", self.proj / "versions" / "x.json"], "absolute"),
                          ([req, self.proj / "clips" / "x.json"], "clips/"),
                          ([req, self.proj / "nope" / "x.json"], "no folder")):
            with self.subTest(msg=msg):
                r = self.studio("compose", self.proj, *args, ok=False)
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn(msg, r.stderr)
        self.assertEqual(existing.read_bytes(), before)
        self.assertFalse((self.proj / "clips" / "x.json").exists())


class CaptionMappingTest(unittest.TestCase):
    """Captions follow the cut: words map through in-points and speed, and hide under photos."""

    def test_words_map_through_reordered_layers(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp)
        tr = tmp / "A.json"
        tr.write_text(json.dumps({"segments": [{"words": [
            {"text": "one", "start": 0.0, "end": 0.4}, {"text": "two", "start": 2.0, "end": 2.4},
            {"text": "three.", "start": 4.0, "end": 4.4}]}]}))
        base = {"type": "video", "x": .5, "y": .5, "captions": True, "_transcript": tr}
        layers = [{**base, "id": "late", "in": 4.0, "speed": 2.0, "start": 0.0, "end": 1.0},
                  {**base, "id": "early", "in": 0.0, "speed": 1.0, "start": 1.0, "end": 3.0},
                  {"id": "p", "type": "image", "start": 3.0, "end": 3.5},
                  {"id": "c", "type": "captions", "start": 0, "end": 10, "cues": None, "max_words": 3,
                   "hide_under_images": True}]
        cues = studio.caption_cues(layers[3], layers)
        texts = [(c["text"], round(c["start"], 2)) for c in cues]
        self.assertIn(("three", 0.0), texts)        # source 4.0 at the start, punctuation trimmed
        starts = {c["text"]: c["start"] for c in cues}
        self.assertTrue(any(t.startswith("one") for t in starts))
        self.assertAlmostEqual(min(c["start"] for c in cues if "one" in c["text"]), 1.0, places=2)
        self.assertTrue(all(not (3.0 <= c["start"] < 3.5) for c in cues))

    def test_explicit_cues_are_clipped_to_the_layer_and_photos(self):
        layer = studio.normalize({"layers": [
            {"id": "c", "type": "captions", "start": 1, "end": 4, "x": .5, "y": .5,
             "cues": [{"start": 0, "end": 2, "text": "a"}, {"start": 2, "end": 5, "text": "b"}]},
            {"id": "p", "type": "image", "src": "x.jpg", "start": 2.5, "end": 3, "x": .5, "y": .5}]})[0]
        cues = studio.caption_cues(layer[0], layer)
        self.assertEqual([(c["text"], c["start"], c["end"]) for c in cues],
                         [("a", 1, 2), ("b", 2, 2.5), ("b", 3, 4)])


if __name__ == "__main__":
    unittest.main()
