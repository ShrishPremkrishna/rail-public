"""Synthetic inspection fixtures, with a stub recognizer for deterministic cache checks."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import words  # noqa: E402


class InspectionTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = Path(folder.name)

    def job(self, name):
        src = self.dir / (name + ".wav")
        src.write_bytes(name.encode())
        return {"source": src, "output": self.dir / (name + ".json")}

    def test_cold_warm_corrected_and_stale(self):
        jobs = [self.job(str(i)) for i in range(1, 76)]
        jobs.insert(0, jobs.pop())  # put the explicitly mentioned clip first
        seen = []

        def transcribe(src, *_):
            seen.append(src.stem)
            return {"source": src.name, "language": "en", "segments": [
                {"start": 1, "end": 2, "text": src.read_text(), "words": []}]}

        with patch.object(words, "load_model") as load, patch.object(words, "transcribe", transcribe):
            cold = words.batch(jobs, model="small")
            self.assertEqual(seen[0], "75")
            self.assertEqual((cold["model_loads"], cold["transcriptions"]), (1, 75))
            load.assert_called_once()
            warm = words.batch(jobs, model="small")
            self.assertEqual((warm["model_loads"], warm["transcriptions"], warm["cache_hits"]), (0, 0, 75))
            src, out = jobs[0]["source"], jobs[0]["output"]
            metadata = src.stat()
            src.write_bytes(b"76")
            os.utime(src, ns=(metadata.st_atime_ns, metadata.st_mtime_ns))
            self.assertTrue(words.stale_timing(src, out))
            changed = words.batch(jobs, model="small")
            self.assertEqual((changed["model_loads"], changed["transcriptions"]), (1, 1))
            self.assertIn("stale", changed["results"][0]["message"])
            self.assertFalse(words.stale_timing(src, out))
            data = json.loads(out.read_bytes())
            self.assertEqual(data["segments"][0]["text"], "76")
            data["segments"][0]["text"] = "Seventy-six"
            corrected = json.dumps(data)
            out.write_text(corrected)
            edited = words.batch(jobs, model="small")
            self.assertEqual((edited["model_loads"], edited["transcriptions"]), (0, 0))
            self.assertEqual(edited["results"][0]["status"], "corrected")
            src.write_bytes(b"replacement")
            stale = words.batch(jobs, model="small")
            self.assertEqual(stale["results"][0]["status"], "stale")
            self.assertEqual(stale["model_loads"], 0)
            self.assertEqual(out.read_text(), corrected)
            self.assertEqual(load.call_count, 2)

    def test_untracked_missing_model_and_racing_edit(self):
        jobs = [self.job(name) for name in ("first", "user", "last")]
        jobs[1]["output"].write_text('{"segments":[]}')
        with patch.object(words, "load_model", side_effect=SystemExit("missing weights")) as load:
            report = words.batch(jobs, model="absent")
            self.assertEqual([r["status"] for r in report["results"]], ["error", "untracked", "error"])
            load.assert_called_once()

        def correct(*_):
            jobs[0]["output"].write_text('{"segments":[]}')
            return {"segments": []}

        with patch.object(words, "load_model"), patch.object(words, "transcribe", correct):
            report = words.batch(jobs[:1], model="demo")
            self.assertEqual(report["results"][0]["status"], "error")
            self.assertEqual(jobs[0]["output"].read_text(), '{"segments":[]}')

    def test_range_identity_settings_and_offset(self):
        job = self.job("take")
        token = SimpleNamespace(start=0.25, end=0.6, probability=1, word="Hello")
        line = SimpleNamespace(start=0.2, end=0.7, text="Hello", words=[token])
        recognizer = SimpleNamespace(transcribe=lambda *a, **kw: ([line], SimpleNamespace(language="en")))
        with patch.object(words, "load_model", return_value=recognizer), patch.object(words, "load_audio") as pcm:
            def run(**kw):
                return words.batch([job], model="test", at=15, **kw)
            self.assertEqual(run(duration=3)["transcriptions"], 1)
            pcm.assert_called_once_with(job["source"], at=15, duration=3)
            segment = json.loads(job["output"].read_bytes())["segments"][0]
            self.assertEqual((segment["start"], segment["words"][0]["end"]), (15.2, 15.6))
            self.assertEqual(run(duration=3)["cache_hits"], 1)
            self.assertEqual(run(duration=3, language="en")["transcriptions"], 1)
            self.assertEqual(run(duration=4)["results"][0]["status"], "error")

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "ffmpeg missing")
    def test_audio_and_frames_seek_to_same_cue(self):
        from PIL import Image
        src = self.dir / "cue.mkv"
        wav, sheet = self.dir / "excerpt.wav", self.dir / "frame.jpg"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                        "color=red:s=320x180:d=1[r];color=blue:s=320x180:d=2[b];[r][b]concat=n=2",
                        "-f", "lavfi", "-i", r"aevalsrc=if(lt(t\,2)\,0\,0.1*sin(440*2*PI*t)):s=16000:d=3",
                        "-c:a", "pcm_s16le", "-c:v", "ffv1", src], check=True)

        def run(tool, path, *flags):
            return subprocess.run([sys.executable, ROOT / "tools" / (tool + ".py"), src, path, *flags],
                                  text=True, capture_output=True, check=True).stdout
        levels = run("listen", wav, "--at", "1", "--duration", "1.5")
        self.assertIn("1.000s–2.500s", levels)
        self.assertIn("1.000s–2.000s", levels)
        self.assertIn("2.000s -23.0", levels)
        with wave.open(str(wav), "rb") as clip:
            self.assertEqual(clip.getnframes(), 24000)
        info = run("look", sheet, "--start", "1", "--duration", "1.5", "--count", "1")
        self.assertIn("1.000s–2.500s", info)
        with Image.open(sheet) as picture:
            self.assertGreater(picture.getpixel((500, 500))[2], 240)


if __name__ == "__main__":
    unittest.main()
