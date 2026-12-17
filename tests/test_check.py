"""check.py on synthetic exports: file numbers, levels, masking with stems, the word diff, the sheet."""
import argparse
import contextlib
import importlib.util
import io
import json
import shutil
import subprocess as sp
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools" / "check.py"
HAVE_SPEECH = importlib.util.find_spec("faster_whisper") and (ROOT / "models" / "small" / "model.bin").is_file()
BT709 = ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]
spec = importlib.util.spec_from_file_location("check", TOOL)
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


def ff(*args):
    sp.run(["ffmpeg", "-nostdin", "-v", "error", "-y", *map(str, args)], check=True)


def export(path, audio, size="1440x2560", tags=True, faststart=True, rate=48000, extra=()):
    """A 2 s export: test picture plus the given lavfi audio (or an audio file)."""
    src = ["-i", audio] if Path(str(audio)).is_file() else ["-f", "lavfi", "-i", audio]
    vf = ["-vf", "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv"] if tags else []
    ff("-f", "lavfi", "-i", f"testsrc2=s={size}:r=30:d=2", *src, *vf, "-c:v", "libx264", "-preset", "veryfast",
       "-profile:v", "high", "-crf", "18", "-pix_fmt", "yuv420p", *(BT709 if tags else []), "-c:a", "aac",
       "-ar", rate, "-ac", "2", *(["-movflags", "+faststart"] if faststart else []), *extra, "-shortest", path)


def run(final, out, *args):
    r = sp.run([sys.executable, str(TOOL), str(final), "-o", str(out), *map(str, args)], capture_output=True, text=True)
    report = json.loads((out / "report.json").read_text()) if (out / "report.json").is_file() else None
    return r, report


def lines(report, group, level=None):
    return [x["message"] for x in report["lines"] if x["group"] == group and (level is None or x["level"] == level)]


TONE = "aevalsrc=0.18*sin(2*PI*1000*t)|0.18*sin(2*PI*1000*t):s=48000:d=2"  # about -14 LUFS


@unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg missing")
class CheckTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="rail-test-check-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_intentional_silence_still_checks_the_actual_audio(self):
        final = self.tmp / "wide.mp4"
        for audio, expected in [("anullsrc=r=48000:cl=stereo", 0), (TONE, 1)]:
            export(final, audio, size="1920x1080")
            r, rep = run(final, self.tmp / str(expected), "--platform", "source", "--audio-intent", "silent")
            self.assertEqual(r.returncode, expected, r.stdout + r.stderr)
            self.assertEqual(rep["ok"], not expected)
            self.assertTrue(lines(rep, "levels", "FAIL" if expected else "PASS"))

    def test_good_export_passes_and_draws_sheet(self):
        final = self.tmp / "good.mp4"
        export(final, TONE)
        r, rep = run(final, self.tmp / "chk", "--no-words")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertTrue(rep["ok"])
        self.assertEqual(rep["output"], {"size": final.stat().st_size, "mtime": final.stat().st_mtime_ns})
        self.assertEqual(lines(rep, "file", "PASS")[0][:9], "1440x2560")
        self.assertEqual(len(lines(rep, "levels", "PASS")), 1, rep["lines"])
        from PIL import Image
        with Image.open(self.tmp / "chk" / "sheet.jpg") as im:
            self.assertEqual(im.size[0], 6 * 248 + 8)  # 12 frames, 6 a row

    def test_1080_warns(self):
        final = self.tmp / "hd.mp4"
        export(final, TONE, size="1080x1920")
        r, rep = run(final, self.tmp / "chk", "--no-words")
        self.assertEqual(r.returncode, 0, r.stdout)
        self.assertIn("1440x2560", lines(rep, "file", "WARN")[0])
        last = r.stdout.strip().splitlines()
        self.assertTrue(last[-1].startswith("OK with 1 warning to resolve"), r.stdout)  # never a bare OK
        self.assertIn("WARN  file", last[-2])  # the warning listed again
        self.assertEqual(rep["warnings"], 1)

    def test_audio_only_final_fails_and_still_reports(self):
        final = self.tmp / "audio.mp4"
        ff("-f", "lavfi", "-i", TONE, "-c:a", "aac", final)
        r, rep = run(final, self.tmp / "chk", "--no-words")
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertNotIn("Traceback", r.stderr)
        self.assertIn("0 video streams", " ".join(lines(rep, "file", "FAIL")))

    def test_expected_words_not_checked_fails(self):
        final = self.tmp / "good.mp4"
        export(final, TONE, size="360x640")
        script = self.tmp / "script.txt"
        script.write_text("hello there")
        r, rep = run(final, self.tmp / "a", "--expect", script, "--model", self.tmp / "no-model")
        self.assertEqual(r.returncode, 1)
        self.assertTrue(any("not checked" in m for m in lines(rep, "words", "FAIL")), rep["lines"])
        r, rep = run(final, self.tmp / "b", "--expect", script, "--no-words")
        self.assertEqual(r.returncode, 1)
        self.assertTrue(lines(rep, "words", "FAIL"), rep["lines"])

    def test_bad_export_fails_each_number(self):
        final = self.tmp / "bad.mp4"
        export(final, "aevalsrc=sin(2*PI*1000*t)|sin(2*PI*1000*t):s=44100:d=2", size="720x1280", tags=False, faststart=False, rate=44100)
        r, rep = run(final, self.tmp / "chk", "--no-words")
        self.assertEqual(r.returncode, 1)
        fails = " | ".join(lines(rep, "file", "FAIL") + lines(rep, "levels", "FAIL"))
        for needle in ("720x1280", "color tagged", "44100 Hz", "moov after mdat", "LUFS", "true peak"):
            self.assertIn(needle, fails)

    def test_masking_with_stems(self):
        voice = self.tmp / "voice.wav"  # 1 kHz "syllables" every 0.25 s
        ff("-f", "lavfi", "-i", "aevalsrc=0.05*sin(2*PI*1000*t)*lt(mod(t\\,0.25)\\,0.18):s=48000:d=2", "-ac", "2", voice)
        for name, level, fails in (("ducked", "0.02", False), ("loud", "if(between(t,1,1.6),0.6,0.02)", True)):
            bed = self.tmp / f"bed-{name}.wav"
            ff("-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.5:r=48000:d=2", "-af",
               f"volume='{level}':eval=frame", "-ac", "2", bed)
            mix = self.tmp / f"mix-{name}.wav"
            ff("-i", voice, "-i", bed, "-filter_complex", "amix=inputs=2:normalize=0", mix)
            final = self.tmp / f"{name}.mp4"
            export(final, mix, size="360x640")
            _, rep = run(final, self.tmp / name, "--no-words", "--voice", voice, "--bed", bed)
            spans = rep["masking"]["spans"]
            with self.subTest(name):
                if not fails:
                    self.assertEqual(spans, [])
                    self.assertTrue(lines(rep, "masking", "PASS"))
                else:
                    self.assertTrue(lines(rep, "masking", "FAIL"))
                    self.assertTrue(all(0.8 <= s["start"] and s["end"] <= 1.85 for s in spans), spans)

    def test_stems_must_carry_speech_and_match_the_final(self):
        voice = self.tmp / "voice.wav"
        ff("-f", "lavfi", "-i", "aevalsrc=0.05*sin(2*PI*1000*t)*lt(mod(t\\,0.25)\\,0.18):s=48000:d=2", "-ac", "2", voice)
        bed = self.tmp / "bed.wav"  # music under the voice, with an effect at 1.2 s
        ff("-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.5:r=48000:d=2", "-af",
           "volume='if(between(t,1.2,1.4),0.8,0.01)':eval=frame", "-ac", "2", bed)
        moved = self.tmp / "moved.wav"  # the same bed from an earlier mix: the effect at 0.4 s
        ff("-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.5:r=48000:d=2", "-af",
           "volume='if(between(t,0.4,0.6),0.8,0.01)':eval=frame", "-ac", "2", moved)
        silent = self.tmp / "silent.wav"
        ff("-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo", "-t", "2", silent)
        mix = self.tmp / "mix.wav"  # the final stage: static gain into a hard limiter, then AAC
        ff("-i", voice, "-i", bed, "-filter_complex",
           "amix=inputs=2:normalize=0,volume=6dB,alimiter=limit=-1.5dB:level=0:latency=1", mix)
        final = self.tmp / "final.mp4"
        export(final, mix, size="360x640")
        _, rep = run(final, self.tmp / "ok", "--no-words", "--voice", voice, "--bed", bed)
        self.assertEqual(rep["masking"]["stems_mismatch"], [], rep["lines"])
        self.assertAlmostEqual(rep["masking"]["stems_gain_db"], 6, delta=1.5)
        _, rep = run(final, self.tmp / "stale", "--no-words", "--voice", voice, "--bed", moved)
        self.assertFalse(rep["ok"])
        self.assertTrue(any("doesn't match" in m for m in lines(rep, "masking", "FAIL")), rep["lines"])
        self.assertTrue(all(s < 0.7 or 1.1 < s < 1.5 for s, _, _ in rep["masking"]["stems_mismatch"]))
        _, rep = run(final, self.tmp / "silent", "--no-words", "--voice", silent, "--bed", bed)
        self.assertTrue(any("no speech" in m for m in lines(rep, "masking", "FAIL")), rep["lines"])

    def test_expect_takes_a_cue_list(self):
        cues = self.tmp / "cues.json"
        cues.write_text(json.dumps([{"start": 0, "end": 1, "text": "Hello there"}, {"start": 2, "end": 3, "text": "bye"}]))
        self.assertEqual([w["token"] for w in check.expected([{"path": cues, "keep": [(1.5, 4)]}])], ["bye"])
        self.assertEqual(len(check.expected([{"path": cues, "keep": []}])), 3)

    def test_word_diff(self):
        exp = check.tokens([{"text": t} for t in "it crashed into the ground around fifty thousand years ago".split()])
        heard = [{"text": t, "start": i * 0.3, "end": i * 0.3 + 0.2, "probability": 0.9}
                 for i, t in enumerate("it crashed around fifty thousand year ago".split())]
        rep = check.Report()
        with contextlib.redirect_stdout(io.StringIO()):
            out = check.check_words(heard, exp, rep)
        kinds = {x["kind"]: x for x in out["issues"]}
        self.assertTrue(kinds["missing"]["lost"])                  # "into the ground": 3 words in a row
        self.assertAlmostEqual(kinds["missing"]["at"][0], 0.5)      # the gap after "crashed"
        self.assertFalse(kinds["changed"]["lost"])                 # years -> year: a place to check
        self.assertTrue(rep.failed)
        self.assertFalse(any("listen" in x["message"] for x in rep.lines))  # the agent can't hear

    def test_expect_keeps_ranges_in_play_order(self):
        words = {"segments": [{"words": [{"text": t, "start": s, "end": s + 0.2, "probability": 1}
                                         for t, s in (("one", 0), ("two", 1), ("three", 2), ("four", 3))]}]}
        take = self.tmp / "take.json"
        take.write_text(json.dumps(words))
        p = argparse.ArgumentParser()
        p.add_argument("--expect", type=Path, action=check.Expect)
        p.add_argument("--keep", action=check.Expect)
        a = p.parse_args(["--expect", str(take), "--keep", "2.5:4", "--keep", "0:1.5"])
        self.assertEqual([w["token"] for w in check.expected(a.expect)], ["four", "one", "two"])

    @unittest.skipUnless(HAVE_SPEECH and shutil.which("say"), "needs faster-whisper, models/small and macOS say")
    def test_words_against_script(self):
        speech = self.tmp / "speech.aiff"
        sp.run(["say", "-o", str(speech), "We drove out to the crater on Sunday."], check=True)
        final = self.tmp / "speech.mp4"
        export(final, speech, extra=("-af", "apad=whole_dur=2.5"))
        script = self.tmp / "script.txt"
        script.write_text("We drove out to the giant crater on Sunday.")
        _, rep = run(final, self.tmp / "chk", "--expect", script)
        self.assertTrue(any('missing "giant"' in m for m in lines(rep, "words", "WARN")), rep["lines"])


if __name__ == "__main__":
    unittest.main()
