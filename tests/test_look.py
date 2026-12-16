"""tools/look.py: sheet size and labels, rotated video, photos, and HLG tone mapping."""
from pathlib import Path
import subprocess as sp
import sys
import tempfile
import unittest

from PIL import Image

TOOL = Path(__file__).resolve().parents[1] / "tools" / "look.py"
sys.path.insert(0, str(TOOL.parent))
import look  # noqa: E402


def ff(*args):
    sp.run(["ffmpeg", "-v", "error", "-y", *map(str, args)], check=True)


class Look(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def look(self, *args):
        return sp.run([sys.executable, str(TOOL), *map(str, args)], capture_output=True, text=True, check=True).stdout

    def test_sheet_from_rotated_video(self):
        # landscape pixels tagged to display rotated, as phones record
        ff("-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=4", "-c:v", "libx264", "-pix_fmt", "yuv420p",
           self.d / "flat.mp4")
        ff("-display_rotation", "90", "-i", self.d / "flat.mp4", "-c", "copy", self.d / "rot.mp4")
        out = self.look(self.d / "rot.mp4", self.d / "s.jpg", "--every", "1")
        self.assertIn("4 frames", out)
        with Image.open(self.d / "s.jpg") as im:
            size = im.size
        self.assertLessEqual(max(size), 2000)
        self.assertEqual(look.frame(self.d / "rot.mp4", 1.0, False, 400).size, (225, 400))  # upright

    def test_every_zero_is_an_error(self):
        ff("-f", "lavfi", "-i", "testsrc2=s=180x320:r=30:d=1", "-c:v", "libx264", "-pix_fmt", "yuv420p",
           self.d / "v.mp4")
        r = sp.run([sys.executable, str(TOOL), self.d / "v.mp4", self.d / "s.jpg", "--every", "0"],
                   capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        self.assertIn("--every", r.stderr)
        self.assertFalse((self.d / "s.jpg").exists())

    def test_exact_times_and_photo(self):
        ff("-f", "lavfi", "-i", "color=red:s=300x200", "-frames:v", "1", self.d / "p.jpg")
        out = self.look(self.d / "p.jpg", self.d / "s.jpg")
        self.assertIn("1 frames", out)
        ff("-f", "lavfi", "-i", "testsrc2=s=180x320:r=30:d=2", "-c:v", "libx264", "-pix_fmt", "yuv420p",
           self.d / "v.mp4")
        self.assertIn("3 frames", self.look(self.d / "v.mp4", self.d / "s2.jpg", "--at", "0", "1.5", "9"))

    def test_hlg_reference_white_maps_like_apple(self):
        # HLG signal 0.75 (reference white): Apple's SDR export puts it near 154 of 255; reading it raw gives ~191
        ff("-f", "lavfi", "-i", "color=black:s=64x64:d=1,format=yuv444p,lutyuv=y=180:u=128:v=128,"
           "setparams=color_trc=arib-std-b67:color_primaries=bt2020:colorspace=bt2020nc", "-c:v", "ffv1",
           self.d / "hlg.mkv")
        dur, hdr = look.probe(self.d / "hlg.mkv")
        self.assertTrue(hdr)
        v = look.frame(self.d / "hlg.mkv", 0, hdr, 64).convert("L").getpixel((32, 32))
        self.assertTrue(145 < v < 165, v)


if __name__ == "__main__":
    unittest.main()
