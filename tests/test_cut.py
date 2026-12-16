"""cut.py on synthesized audio: tones as speech over low noise, with short blips in the pauses."""
import json
import shutil
import subprocess as sp
import sys
import tempfile
import unittest
import wave
from pathlib import Path

try:
    import numpy as np
except ImportError:
    np = None

TOOL = Path(__file__).resolve().parents[1] / "tools" / "cut.py"
RATE = 48000
SPEECH = [(0.5, 1.5), (2.0, 2.8), (2.95, 3.6), (4.5, 5.0), (6.0, 6.4), (6.8, 7.1), (7.5, 8.0)]
BLIPS = [3.9, 4.2]  # 30 ms each, inside the 3.6-4.5 pause
WORDS = [("one", 0.5, 1.4), ("two", 2.0, 2.7), ("three", 2.95, 3.5), ("four", 4.5, 4.9),
         ("go", 6.0, 6.3), ("uh,", 6.8, 7.0), ("now.", 7.5, 7.9)]  # ends early, as the recognizer's are


@unittest.skipUnless(shutil.which("ffmpeg") and np is not None, "ffmpeg or numpy missing")
class CutTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="rail-test-cut-"))
        t = np.arange(int(8.6 * RATE)) / RATE
        x = np.random.default_rng(1).normal(0, 0.001, len(t))  # noise floor about -60 dB
        for a, b in SPEECH:
            x += np.where((t >= a) & (t < b), 0.3 * np.sin(2 * np.pi * 220 * t), 0)
        for a in BLIPS:
            x += np.where((t >= a) & (t < a + 0.03), 0.05 * np.sin(2 * np.pi * 900 * t), 0)
        cls.take = cls.tmp / "my take.wav"
        with wave.open(str(cls.take), "wb") as w:
            w.setnchannels(1), w.setsampwidth(2), w.setframerate(RATE)
            w.writeframes((x * 32767).astype("<i2").tobytes())
        cls.words = cls.tmp / "words.json"
        cls.words.write_text(json.dumps({"segments": [{"words": [
            {"text": s, "start": a, "end": b} for s, a, b in WORDS]}]}))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def run_tool(self, *args):
        r = sp.run([sys.executable, str(TOOL), *map(str, args)], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def plan(self, *args):
        out = self.tmp / "keep.json"
        self.run_tool("plan", self.take, "-o", out, "--fps", 30, *args)
        return [(r["in"], r["out"]) for r in json.loads(out.read_text())], json.loads(out.read_text())

    def test_pauses_blips_pads_and_frames(self):
        ranges, _ = self.plan()
        # 100 ms before each sound and 150 ms after, outward to whole frames; the 0.15 s pause stays;
        # the blips don't split the 3.6-4.5 pause
        self.assertEqual(ranges, [(0.4, 1.6667), (1.9, 3.7667), (4.4, 5.1667), (5.9, 6.5667),
                                  (6.7, 7.2667), (7.4, 8.1667)])

    def test_other_frame_rate(self):
        out = self.tmp / "keep25.json"
        self.run_tool("plan", self.take, "-o", out, "--fps", 25)
        for r in json.loads(out.read_text()):
            for t in (r["in"], r["out"]):
                self.assertAlmostEqual(t * 25, round(t * 25), places=2)

    def test_fillers_removed_and_labelled(self):
        ranges, data = self.plan("--words", self.words)
        self.assertEqual(ranges[-2:], [(5.9, 6.5667), (7.4, 8.1667)])  # "uh" and its pauses gone
        self.assertEqual([r["text"] for r in data], ["one", "two three", "four", "go", "now."])

    def test_beat(self):
        ranges, _ = self.plan("--beat", "1.55:0.6", "--beat", "3.65:0.5")
        self.assertEqual(ranges[0], (0.4, 4.0))  # 0.5 s pause kept whole; 0.5 s kept after 3.6
        self.assertEqual(ranges[1][0], 4.4)

    def test_map_both_ways_with_speed(self):
        a, b = self.tmp / "a.json", self.tmp / "b.json"
        a.write_text(json.dumps([{"clip": "clips/x take.MOV", "in": 1, "out": 3},
                                 {"clip": "clips/x take.MOV", "in": 5, "out": 7, "speed": 2}]))
        b.write_text(json.dumps([{"clip": "clips/y.MOV", "in": 0, "out": 1}]))
        out = self.run_tool("map", a, b, "--at", "x take.MOV@2", "--at", "clips/x take.MOV@6",
                            "--at", "x take@4", "--at", "y@0.5", "--cut", "2.5", "--cut", "3.5")
        self.assertIn("cut length 4.000", out)
        self.assertIn("x take.MOV@2 -> 1.000", out)
        self.assertIn("clips/x take.MOV@6 -> 2.500", out)
        self.assertIn("x take@4 -> cut out; next kept frame at 2.000", out)
        self.assertIn("y@0.5 -> 3.500", out)
        self.assertIn("2.500 -> clips/x take.MOV@6.000", out)
        self.assertIn("3.500 -> clips/y.MOV@0.500", out)


if __name__ == "__main__":
    unittest.main()
