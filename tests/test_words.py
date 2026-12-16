"""words.py: argument errors always; a real transcription when faster-whisper, models/small and `say` exist."""
import importlib.util
import json
import shutil
import subprocess as sp
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools" / "words.py"
HAVE_SPEECH = importlib.util.find_spec("faster_whisper") and (ROOT / "models" / "small" / "model.bin").is_file()


def run(*args):
    return sp.run([sys.executable, str(TOOL), *map(str, args)], capture_output=True, text=True)


class WordsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rail-test-words-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_missing_source(self):
        r = run(self.tmp / "nope.mov", self.tmp / "out.json")
        self.assertEqual(r.returncode, 2)
        self.assertIn("is not a file", r.stderr)

    @unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg missing")
    def test_missing_model_names_setup(self):
        src = self.tmp / "tone.wav"
        sp.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=d=1", str(src)], check=True)
        r = run(src, self.tmp / "out.json", "--model", self.tmp / "no-model")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("tools/setup.py", r.stderr)

    @unittest.skipUnless(HAVE_SPEECH and shutil.which("say") and shutil.which("ffmpeg"),
                         "needs faster-whisper, models/small and macOS say")
    def test_transcribes_with_times(self):
        src = self.tmp / "speech.aiff"
        sp.run(["say", "-o", str(src), "I went to the museum in Arizona last week."], check=True)
        out = self.tmp / "sub" / "words.json"
        r = run(src, out, "--text", "--language", "en")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("museum", r.stdout.lower())
        data = json.loads(out.read_text())
        self.assertEqual(set(data), {"source", "language", "segments"})
        words = [w for s in data["segments"] for w in s["words"]]
        self.assertEqual(set(words[0]), {"text", "start", "end", "probability"})
        self.assertIn("museum", [w["text"].strip(".,").lower() for w in words])
        starts = [w["start"] for w in words]
        self.assertEqual(starts, sorted(starts))
        self.assertTrue(all(w["end"] >= w["start"] for w in words))


if __name__ == "__main__":
    unittest.main()
