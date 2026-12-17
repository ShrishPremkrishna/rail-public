"""voice.py on a synthetic take: tone "syllables" over steady pink noise."""
import os
import re
import shutil
import subprocess as sp
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / "tools" / "voice.py"


def ff(*args):
    sp.run(["ffmpeg", "-nostdin", "-v", "error", "-y", *args], check=True)


@unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg missing")
class VoiceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = Path(tempfile.mkdtemp(prefix="rail-test-voice-"))
        cls.take = cls.tmp / "take.mov"
        # 0.3 s on / 0.2 s off "speech" at about -24 dBFS, steady noise at about -50 dBFS, 6 s
        ff("-f", "lavfi", "-i", "sine=f=220:r=48000:d=6", "-f", "lavfi", "-i", "sine=f=660:r=48000:d=6",
           "-f", "lavfi", "-i", "anoisesrc=color=pink:amplitude=0.006:r=48000:d=6",
           "-f", "lavfi", "-i", "color=c=gray:s=64x64:r=30:d=6", "-filter_complex",
           "[0][1]amix=inputs=2:normalize=0,volume='if(lt(mod(t,0.5),0.3),0.09,0)':eval=frame[s];"
           "[s][2]amix=inputs=2:normalize=0[a]", "-map", "3:v", "-map", "[a]", "-c:v", "libx264",
           "-c:a", "aac", "-ac", "2", str(cls.take))

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def run_tool(self, *args):
        return sp.run([sys.executable, str(TOOL), *map(str, args)], capture_output=True, text=True)

    def test_levels_and_noise(self):
        out = self.tmp / "clean.wav"
        r = self.run_tool(self.take, out)
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = {m[0]: (float(m[1]), float(m[2])) for m in re.findall(r"^(loudness|true peak|noise floor)\s+(-?[\d.]+)\s+(-?[\d.]+)",
                                                                     r.stdout, re.M)}
        self.assertAlmostEqual(rows["loudness"][1], -14, delta=0.5)
        self.assertLessEqual(rows["true peak"][1], -1.4)
        under = [float(x) for x in re.findall(r"(-?[\d.]+) dB (?:before|after)", r.stdout)]
        self.assertGreater(under[1] - under[0], 6, r.stdout)  # noise sits at least 6 dB further under the voice
        info = sp.run(["ffprobe", "-v", "error", "-show_entries", "stream=sample_rate,channels,codec_name",
                       "-of", "csv=p=0", str(out)], capture_output=True, text=True).stdout.strip()
        self.assertEqual(info, "pcm_s24le,48000,1")

    def test_errors(self):
        r = self.run_tool(self.tmp / "nope.wav", self.tmp / "x.wav")
        self.assertNotEqual(r.returncode, 0)
        silent = self.tmp / "silent.wav"
        ff("-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono", "-t", "1", str(silent))
        r = self.run_tool(silent, self.tmp / "y.wav")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("no usable audio", r.stderr)

    def test_reuse_tracks_content_and_preserves_edited_audio(self):
        source, output = self.tmp / "changing.mov", self.tmp / "changing.wav"
        shutil.copyfile(self.take, source)
        self.assertEqual(self.run_tool(source, output, "--reuse").returncode, 0)
        self.assertIn("Reused", self.run_tool(source, output, "--reuse").stdout)
        before = source.stat()
        # A same-size source revision with the original date must not be treated as cached.
        payload = source.read_bytes()
        self.assertIn(b"Lavf", payload)
        source.write_bytes(payload.replace(b"Lavf", b"lavf", 1))
        os.utime(source, ns=(before.st_atime_ns, before.st_mtime_ns))
        self.assertNotEqual(self.run_tool(source, output, "--check").returncode, 0)
        refreshed = self.run_tool(source, output, "--reuse")
        self.assertEqual(refreshed.returncode, 0, refreshed.stderr)
        self.assertNotIn("Reused", refreshed.stdout)
        self.assertEqual(self.run_tool(source, output, "--check").returncode, 0)
        edited = b"creator override"
        output.write_bytes(edited)
        self.assertNotEqual(self.run_tool(source, output, "--reuse").returncode, 0)
        self.assertEqual(output.read_bytes(), edited)
        self.assertNotEqual(self.run_tool(source, source).returncode, 0)


if __name__ == "__main__":
    unittest.main()
