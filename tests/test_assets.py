"""Offline checks for sfx/ and music/. Run: python3 -m unittest tests/test_assets.py"""
import hashlib
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SFX, MEME, MUSIC = ROOT / "sfx", ROOT / "sfx/meme", ROOT / "music"


def load(path):
    return json.loads(path.read_text())


class Sfx(unittest.TestCase):
    def test_indexed_files_exist_and_match(self):
        sounds = load(SFX / "index.json")["sounds"]
        self.assertEqual(len({s["id"] for s in sounds}), len(sounds))
        for s in sounds:
            data = (SFX / s["file"]).read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), s["sha256"], s["id"])
            self.assertTrue(s["use"] and s["when"] and s["lufs"] is not None, s["id"])
            self.assertEqual(s["license"], "CC0-1.0", s["id"])
            self.assertTrue((SFX / s["license_file"]).is_file(), s["id"])

    def test_nothing_unindexed(self):
        indexed = {s["file"] for s in load(SFX / "index.json")["sounds"]} | {"index.json", "README.md"}
        stray = {p.name for p in SFX.iterdir() if p.is_file() and not p.name.startswith(".")} - indexed
        self.assertEqual(stray, set())


class MemeCatalog(unittest.TestCase):
    """The catalog is committed; the audio is local and checked only when installed."""

    @classmethod
    def setUpClass(cls):
        cls.sounds = load(MEME / "index.json")["sounds"]

    def test_shape(self):
        self.assertEqual(len({s["id"] for s in self.sounds}), len(self.sounds))
        self.assertEqual(len({s["file"] for s in self.sounds}), len(self.sounds))
        for s in self.sounds:
            self.assertTrue(s["file"].endswith(".mp3") and "/" not in s["file"], s["id"])
            self.assertTrue(s["title"] and s["use"].strip() and s["when"] and s["rights"], s["id"])
            self.assertEqual(s["bed"], s["duration"] > 10, s["id"])
            self.assertIsInstance(s["vulgar"], bool)
            url = s.get("url")
            if url is None:
                self.assertIn("compilation", s["rights"], s["id"])
            else:
                self.assertTrue(url.startswith("https://www.myinstants.com/media/sounds/"), s["id"])

    def test_vulgar_flagged(self):
        self.assertEqual(sum(s["vulgar"] for s in self.sounds), 18)

    def test_installed_audio(self):
        installed = [s for s in self.sounds if (MEME / s["file"]).exists()]
        if not installed:
            self.skipTest("meme-sfx pack not installed")
        for s in installed:
            head = (MEME / s["file"]).read_bytes()[:3]
            self.assertTrue(head == b"ID3" or head[0] == 0xFF, s["file"])
        known = {s["file"] for s in self.sounds} | {"index.json", "README.md"}
        stray = {p.name for p in MEME.iterdir() if not p.name.startswith(".")} - known
        self.assertEqual(stray, set(), "audio in sfx/meme/ missing from index.json")


class Music(unittest.TestCase):
    def test_tracks_exist_with_credit(self):
        index = load(MUSIC / "index.json")
        for t in index["assets"]:
            path = MUSIC / t["file"]
            if path.exists():
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), t["sha256"], t["id"])
            self.assertTrue(t["source"].startswith("https://"))
            self.assertIn("Kevin MacLeod", t["attribution"], t["id"])
            self.assertIn("creativecommons.org/licenses/by/4.0", t["attribution"], t["id"])
        for link in index["links"]:
            self.assertTrue(link["source"].startswith("https://"), link["title"])


if __name__ == "__main__":
    unittest.main()
