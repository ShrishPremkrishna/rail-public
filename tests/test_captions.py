"""tools/captions.py: grouping, frame-exact overlay timing, --hide, cue lists and the --sample still."""
import json
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import unittest

from PIL import Image

TOOL = Path(__file__).resolve().parents[1] / "tools" / "captions.py"
sys.path.insert(0, str(TOOL.parent))
import captions  # noqa: E402


def words(text, start=0.5, step=0.2):
    out = []
    for i, w in enumerate(text.split()):
        out.append({"text": " " + w, "start": round(start + i * step, 3), "end": round(start + i * step + step * 0.9, 3)})
    return out


def run(*args):
    return sp.run([sys.executable, str(TOOL), *map(str, args)], capture_output=True, text=True, check=True).stdout


def lit_frames(video_args, ffconcat, w=360, h=640, fps=30):
    """Frame indexes where the overlay drew anything on a black video."""
    raw = sp.run(["ffmpeg", "-v", "error", *video_args, "-safe", "0", "-f", "concat", "-i", str(ffconcat),
                  "-filter_complex", f"[0:v][1:v]overlay=format=auto,scale={w // 4}:{h // 4},format=gray[v]",
                  "-map", "[v]", "-f", "rawvideo", "-"], capture_output=True, check=True).stdout
    n = (w // 4) * (h // 4)
    return [i for i in range(len(raw) // n) if max(raw[i * n:(i + 1) * n]) > 100]


class Grouping(unittest.TestCase):
    def test_chunks_respect_max_words_and_avoid_weak_endings(self):
        cues = captions.group(words("so I went to the museum today and it was great"), 3)
        for c in cues:
            self.assertLessEqual(len(c["text"].split()), 3)
            self.assertNotIn(c["text"].split()[-1].lower(), {"the", "to", "a"})
        self.assertEqual(" ".join(c["text"] for c in cues), "so I went to the museum today and it was great")

    def test_punctuation_and_pauses_split(self):
        ws = words("Wait. What happened")
        ws[2]["start"] += 1.0  # a long pause before "happened"
        ws[2]["end"] += 1.0
        self.assertEqual([c["text"] for c in captions.group(ws, 3)], ["Wait", "What", "happened"])

    def test_whisper_spacing_kept(self):
        ws = [{"text": " about", "start": 0, "end": .2}, {"text": " 50", "start": .2, "end": .4},
              {"text": ",000", "start": .4, "end": .6}, {"text": " years.", "start": .6, "end": .8}]
        self.assertIn("50,000", [t for c in captions.group(ws, 3) for t in c["text"].split()])


class Overlay(unittest.TestCase):
    def test_manual_caption_breaks_and_automatic_wrapping(self):
        font = captions.load_font(None, 28)

        def height(text):
            _, top, _, bottom = captions.render(text, 360, 640, font).getbbox()
            return bottom - top

        single = height("the rain")
        self.assertGreater(height("the\nrain"), single + 20)
        self.assertGreater(height("the rain from your roof and the garden"), single + 20)

    def test_frame_exact_with_hide(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            data = {"segments": [{"words": words("one two three four five six", start=0.5, step=0.25)}]}
            (d / "w.json").write_text(json.dumps(data))
            out = run(d / "w.json", "-o", d / "caps", "--size", "360x640", "--hide", "1.0:1.2")
            self.assertIn("overlay", out)
            cues = json.loads((d / "caps" / "cues.json").read_text())
            self.assertEqual(cues[0]["frames"][0], 15)  # 0.5 s at 30 fps
            lit = lit_frames(["-f", "lavfi", "-i", "color=black:s=360x640:r=30:d=3"], d / "caps" / "captions.ffconcat")
            expect = [f for c in cues for f in range(*c["frames"])]
            self.assertEqual(lit, expect)
            self.assertEqual(lit[0], 15)
            self.assertFalse(set(range(30, 36)) & set(lit))  # hidden 1.0-1.2 s

    def test_cue_list_at_60fps(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "c.json").write_text(json.dumps([{"start": 0.25, "end": 0.75, "text": "hello there"},
                                                 {"start": 1.0, "end": 1.5, "text": "bye"}]))
            run(d / "c.json", "-o", d / "caps", "--size", "360x640", "--fps", "60")
            lit = lit_frames(["-f", "lavfi", "-i", "color=black:s=360x640:r=60:d=2"], d / "caps" / "captions.ffconcat")
            self.assertEqual(lit, list(range(15, 45)) + list(range(60, 90)))


    def test_video_flag_matches_length_when_captions_run_past_the_end(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            sp.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=black:s=360x640:r=30:d=1",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", str(d / "v.mp4")], check=True)
            (d / "c.json").write_text(json.dumps([{"start": 0.5, "end": 2.0, "text": "too long"}]))
            run(d / "c.json", "--video", d / "v.mp4", "-o", d / "caps")
            lit = lit_frames(["-i", d / "v.mp4"], d / "caps" / "captions.ffconcat")
            self.assertEqual(lit, list(range(15, 30)))  # 30 frames out, not more

    def test_caption_ending_one_frame_before_the_end_does_not_run_long(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            sp.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=black:s=360x640:r=30:d=2",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", str(d / "v.mp4")], check=True)
            (d / "c.json").write_text(json.dumps([{"start": 0.2, "end": 0.8, "text": "first"},
                                                 {"start": 1.0, "end": 59 / 30, "text": "last"}]))
            run(d / "c.json", "--video", d / "v.mp4", "-o", d / "caps")
            out = d / "out.mp4"
            sp.run(["ffmpeg", "-v", "error", "-i", str(d / "v.mp4"), "-safe", "0", "-f", "concat", "-i",
                    str(d / "caps" / "captions.ffconcat"), "-filter_complex", "[0:v][1:v]overlay=format=auto[v]",
                    "-map", "[v]", "-c:v", "libx264", "-pix_fmt", "yuv420p", str(out)], check=True)
            n = sp.run(["ffprobe", "-v", "error", "-count_frames", "-select_streams", "v:0", "-show_entries",
                        "stream=nb_read_frames", "-of", "csv=p=0", str(out)], capture_output=True, text=True).stdout
            self.assertEqual(int(n.strip().strip(",")), 60)


class Cli(unittest.TestCase):
    def test_bad_hide_is_a_clean_error_and_paths_are_quoted(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d) / "my folder"
            d.mkdir()
            (d / "c.json").write_text(json.dumps([{"start": 0.2, "end": 0.6, "text": "hi"}]))
            r = sp.run([sys.executable, str(TOOL), str(d / "c.json"), "-o", str(d / "caps"), "--hide", "3-4"],
                       capture_output=True, text=True)
            self.assertEqual(r.returncode, 2)
            self.assertIn("--hide takes A:B", r.stderr)
            self.assertNotIn("Traceback", r.stderr)
            out = run(d / "c.json", "-o", d / "caps", "--size", "360x640")
            self.assertIn(f"-i '{d / 'caps' / 'captions.ffconcat'}'", out)

    def test_help_without_pillow(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "PIL").mkdir()
            (Path(d) / "PIL" / "__init__.py").write_text("raise ImportError('no Pillow', name='PIL')\n")
            for tool in ("captions.py", "look.py"):
                r = sp.run([sys.executable, str(TOOL.parent / tool), "--help"], capture_output=True, text=True,
                           env={"PYTHONPATH": d, "PATH": "/usr/bin:/bin"})
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn("usage:", r.stdout)


class Sample(unittest.TestCase):
    def test_still_has_caption_on_the_four_sevenths_line(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            sp.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=0x203040:s=640x360:r=30:d=1",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", str(d / "v.mp4")], check=True)
            run("--sample", f"{d / 'v.mp4'}@0.5", d / "s.jpg", "--text", "big words here", "--size", "360x640")
            with Image.open(d / "s.jpg") as f:
                im = f.convert("L")
            self.assertEqual(im.size, (360, 640))
            rows = [y for y in range(640) if max(im.crop((0, y, 360, y + 1)).getdata()) > 200]
            self.assertTrue(rows)
            centre = (rows[0] + rows[-1]) / 2 / 640
            self.assertAlmostEqual(centre, 4 / 7, delta=0.02)


if __name__ == "__main__":
    unittest.main()
