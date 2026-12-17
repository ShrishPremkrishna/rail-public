"""Move disposable Rail projects to an empty offline workspace."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data if isinstance(data, bytes) else json.dumps(data).encode())
    return path


def recipe(*sources):
    return {"schema": 1, "note": "/example/Private-media/brief", "layers": [
        {"type": kind, "id": f"item{n}", "src": src, "x": 0.5, "y": 0.5, "start": 0, "end": 0.25}
        for n, (kind, src) in enumerate(sources)
    ]}


class GuideTests(unittest.TestCase):
    def test_both_agents_read_the_same_page(self):
        # Claude Code reads CLAUDE.md and, inside a project, won't follow a link from it to AGENTS.md.
        root = Path(__file__).resolve().parents[1]
        self.assertEqual((root / "CLAUDE.md").read_text(), (root / "AGENTS.md").read_text())


class PortableTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.root = self.base / "original"
        self.project = self.root / "projects/demo"
        self.dest = self.base / "fresh/projects/demo"
        self.dest.parent.mkdir(parents=True)
        self.cli("new", "demo")
        self.manifest = self.project / "project.json"
        self.version = self.project / "versions/v1.json"

    def cli(self, *args, ok=True, moved=False):
        cli = Path(__file__).resolve().parents[1] / "tools/rail.py"
        root = self.dest.parent if moved else self.project.parent
        proc = subprocess.run([sys.executable, "-Bs", cli, *args], cwd=self.base,
                              env=dict(os.environ, RAIL_PROJECTS=str(root)),
                              text=True, capture_output=True)
        self.assertEqual(proc.returncode == 0, ok, proc.stdout + proc.stderr)
        return proc.stdout if ok else proc.stderr

    def test_missing_relink_and_guarded_publication(self):
        missing = "music/tracks/first.wav"
        write(self.version, recipe(("music", missing)))
        report = json.loads(self.cli("inventory", "demo", "--json"))
        self.assertEqual(report["missing"], [missing])
        self.cli("collect", "demo", self.dest, ok=False)
        self.assertFalse(self.dest.exists())
        repl = write(self.base / "new.wav", b"replacement")
        self.cli("relink", "demo", missing, repl)
        self.cli("relink", "demo", missing, repl, ok=False)
        self.cli("collect", "demo", self.dest, "--expect-plan", report["plan"], ok=False)
        self.assertFalse(self.dest.exists())

        self.cli("collect", "demo", self.dest)
        self.assertEqual((self.dest / missing).read_bytes(), b"replacement")
        self.cli("collect", "demo", self.dest, ok=False)
        self.cli("collect", "demo", self.project / "nested", ok=False)

    def test_folder_only_backup_keeps_working_cut_and_card_media(self):
        self.manifest.unlink()
        paths = ("inputs/camera.mov", "audio/bed.wav", "exports/movie.mp4", "versions/flat.mov",
                 "samples/styles/uuid/title.jpg", "work/inspections/abcd/audio.wav", "work/previews/v1.mp4")
        for path in paths:
            write(self.project / path, path.encode())
        write(self.project / "current.txt", b"versions/flat.mov")
        write(self.project / "chats/tab.json", {"messages": [
            {"text": '```rail-card\n[{"path":"projects/demo/work/previews/v1.mp4"}]\n```'}]})
        write(self.project / "work/previews/unreferenced.mp4", b"old cache")
        write(self.project / "work/studio/cache/toss.mp4", b"cache")
        self.cli("collect", "demo", self.dest)
        self.assertFalse(self.manifest.exists())
        for path in (*paths, "current.txt"):
            self.assertEqual((self.dest / path).read_bytes(), (self.project / path).read_bytes())
        self.assertFalse((self.dest / "work/studio/cache").exists())
        self.assertFalse((self.dest / "work/previews/unreferenced.mp4").exists())

    def test_cue_list_and_subtitle_object_survive_share(self):
        cue = {"start": 0, "end": 1, "text": "Keep this line"}
        for directory, wrapper in (("clips", [cue]), ("inputs", {"cues": [cue]})):
            write(self.project / directory / "take.mov", b"sample")
            path = "transcripts/take.json" if directory == "clips" else "transcripts/inputs/take.json"
            write(self.project / path, wrapper)
        write(self.project / "versions/old.mov", b"old video")
        write(self.version, recipe(("video", "versions/old.mov")))
        self.cli("collect", "demo", self.dest, "--share")
        self.assertEqual((self.dest / "versions/old.mov").read_bytes(), b"old video")
        self.assertEqual(json.loads((self.dest / "transcripts/take.json").read_bytes()), [cue])
        self.assertEqual(json.loads((self.dest / "transcripts/inputs/take.json").read_bytes()), {"cues": [cue]})

    def test_default_cut_does_not_drop_a_missing_take(self):
        write(self.manifest, {"clips": [{"file": "clips/missing.mov"}, {"file": "clips/exists.mov"}]})
        write(self.project / "clips/exists.mov", b"second")
        self.assertIn("missing.mov", self.cli("preview", "demo", "v1", ok=False))
        self.assertFalse(self.version.exists())

    def test_all_missing_inputs_reported_before_probe(self):
        write(self.project / "clips/first.mov", b"not a playable file")
        edit = recipe(("video", "clips/first.mov"), ("image", "broll/missing.jpg"),
                      ("music", "music/absent.wav"))
        edit["layers"][0].update(voice="work/voice.wav", transcript="transcripts/words.json")
        write(self.version, edit)
        err = self.cli("preview", "demo", "v1", ok=False)
        for name in ("voice.wav", "words.json", "missing.jpg", "absent.wav", "rail relink"):
            self.assertIn(name, err)
        self.assertFalse((self.project / "work/previews/v1.mp4").exists())

    def test_moved_clip_cannot_pick_up_unrelated_transcript(self):
        source = "projects/old/clips/take.mov"
        write(self.project / source, b"local")
        write(self.root / "projects/old/transcripts/take.json", {"segments": [{"text": "unrelated"}]})
        write(self.version, recipe(("video", source)))
        self.cli("collect", "--share", "demo", self.dest)
        self.assertFalse(list(self.dest.rglob("take.json")))

    def test_share_separates_projects_with_identical_filenames(self):
        files = ["projects/private-a/clips/take.mov", "projects/private-b/clips/take.mov"]
        for index, name in enumerate(files):
            write(self.root / name, bytes([index]))
            write((self.root / name).parents[1] / "transcripts/take.json", {"segments": []})
        write(self.version, recipe(*[("video", name) for name in files]))
        self.cli("collect", "--share", "demo", self.dest)
        data = (self.dest / "versions/v1.json").read_bytes()
        self.assertNotIn(b"private-", data)
        for index, layer in enumerate(json.loads(data)["layers"]):
            source = self.dest / layer["src"]
            self.assertEqual(source.read_bytes(), bytes([index]))
            self.assertTrue((source.parents[1] / "transcripts/take.json").exists())

    @unittest.skipUnless(shutil.which("git"), "needs Git")
    def test_secret_in_old_checkpoint_blocks_backup(self):
        self.cli("note", "demo", "api_key=hidden")
        (self.project / "decisions.md").write_text("clean")
        self.cli("history", "demo", "--save", "newer")
        self.assertIn("credential", self.cli("collect", "demo", self.dest, ok=False))
        self.assertFalse(self.dest.exists())
        self.cli("collect", "demo", self.dest, "--share")
        self.assertFalse((self.dest / ".history.git").exists())

    def test_share_does_not_reintroduce_history_or_paths(self):
        write(self.manifest, {
            "name": "demo", "summary": "/example/Private-media",
            "clips": [{"file": "clips/a.mov", "original": "/example/Private-media/a.mov",
                       "about": "Private", "transcript": "transcripts/a.json"}],
            "apiKey": "private", "renders": []})
        write(self.project / "clips/a.mov", b"synthetic")
        write(self.project / "transcripts/a.json",
              {"segments": [{"text": "corrected", "note": "Private"}], "source": "/example/Private-media"})
        write(self.project / "chats/tabs.json", {"message": "Private"})
        write(self.project / ".rail/credentials.json", {"token": "Private"})
        write(self.project / "work/previews/v1.mp4", b"Private")
        write(self.version, recipe(("video", "clips/a.mov")))
        self.cli("note", "demo", "Private")
        self.cli("collect", "demo", self.dest, ok=False)
        report = json.loads(self.cli("collect", "demo", self.dest, "--dry-run", "--share", "--json"))
        self.assertFalse(self.dest.exists())
        self.cli("collect", "demo", self.dest, "--share", "--expect-plan", report["plan"])
        self.assertFalse((self.dest / ".history.git").exists())
        paths = [f for f in self.dest.rglob("*") if f.is_file()]
        self.assertEqual({str(p.relative_to(self.dest)) for p in paths},
                         {"project.json", "versions/v1.json", "clips/a.mov", "transcripts/a.json"})
        self.assertNotIn(b"private", b"".join(f.read_bytes().lower() for f in paths))
        self.assertIn("corrected", (self.dest / "transcripts/a.json").read_text())

    def test_reject_unsafe_sources(self):
        write(self.project / ".rail/private.mov", b"private")
        for source in (".rail/private.mov", "../other/clip.mov", "/tmp/clip.mov", "chats/a.json"):
            write(self.version, recipe(("video", source)))
            self.cli("collect", "demo", self.dest, ok=False)
        (self.project / "clips").mkdir()
        (self.project / "clips/link.mov").symlink_to(self.project / ".rail/private.mov")
        write(self.version, recipe(("video", "clips/link.mov")))
        self.cli("collect", "demo", self.dest, ok=False)
        self.assertFalse(self.dest.exists())

    @unittest.skipUnless(shutil.which("git"), "needs Git")
    def test_backup_restore_and_deduplication(self):
        source = write(self.project / "clips/a.mov", b"same")
        write(self.root / "projects/second/clips/a.mov", b"other")
        write(self.root / "projects/second/transcripts/a.json", {"segments": []})
        write(self.project / "clips/b.mov", b"same")
        write(self.project / "chats/closed/test.json", {"text": "archived"})
        write(self.project / "chats/drafts.json", {"text": "unsent"})
        write(self.project / ".rail/keys.json", {"token": "not for export"})
        write(self.project / "work/studio/cache/tmp.mov", b"cache")
        write(self.project / "fonts/regular.ttf", b"local font")
        write(self.root / "sfx/old.wav", b"old")
        write(self.project / "work/a-voice.wav", b"voice")
        old = recipe(("sfx", "sfx/old.wav"))
        write(self.version, old)
        self.cli("history", "demo", "--save", "early")
        head = json.loads(self.cli("history", "demo", "--json"))[0]["id"]
        current = recipe(("video", "clips/a.mov"), ("video", "projects/second/clips/a.mov"))
        current["layers"][0]["voice"] = "work/a-voice.wav"
        write(self.version, current)
        self.cli("note", "demo", "keep the pause")
        write(self.project / ".history.git/hooks/post-checkout", b"must not be copied")
        report = json.loads(self.cli("collect", "demo", self.dest, "--json"))
        self.assertEqual(report["deduplicated_bytes"], 4)
        self.assertFalse(os.path.samefile(source, self.dest / "clips/a.mov"))
        self.root.rename(self.base / "disconnected")
        self.cli("history", "demo", "--restore", head, "v1", "recovered", moved=True)
        self.assertEqual(json.loads((self.dest / "versions/recovered.json").read_text()), old)
        self.assertEqual((self.dest / "sfx/old.wav").read_bytes(), b"old")
        self.assertEqual((self.dest / "projects/second/clips/a.mov").read_bytes(), b"other")
        self.assertEqual((self.dest / "decisions.md").read_text(), "keep the pause\n")
        for included in ("work/a-voice.wav", "projects/second/transcripts/a.json",
                         "chats/closed/test.json", "fonts/regular.ttf"):
            self.assertTrue((self.dest / included).exists(), included)
        for excluded in ("work/studio/cache", "chats/drafts.json", ".history.git/hooks", ".rail"):
            self.assertFalse((self.dest / excluded).exists(), excluded)

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs FFmpeg")
    def test_offline_preview_with_shared_music(self):
        clip = self.base / "take.mov"
        sound = self.root / "music/tracks/bed.wav"
        sound.parent.mkdir(parents=True)
        for source, path in (("color=c=red:s=96x160:d=0.6", clip), ("sine=d=0.6", sound)):
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", source, path],
                           check=True)
        self.cli("add", "demo", clip)
        write(self.version, recipe(("video", "inputs/take.mov"), ("music", "music/tracks/bed.wav")))
        self.cli("collect", "demo", self.dest, "--share")
        self.root.rename(self.base / "disconnected")
        clip.unlink()
        self.cli("preview", "demo", "v1", moved=True)
        self.assertTrue((self.dest / "versions/v1.mp4").is_file())
