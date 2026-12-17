"""Collect a Rail project without copying workspace settings, links or caches."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile

if __package__:
    from . import history, studio, layout, provenance
else:
    import history, studio, layout, provenance

MEDIA = studio.AUDIO_EXT | studio.VIDEO_EXT | studio.IMAGE_EXT | {".ttf", ".otf", ".ttc"}
SECRET = re.compile(rb'''(?ix)
    (?:api[_-]?key | access[_-]?token | refresh[_-]?token | password | client[_-]?secret |
       authorization | credentials? | secret | token)["']?\s*[:=]\s*["']?[^\s"'}\],]+
    | \b(?:sk-|ghp_|github_pat_|xox[baprs]-)[A-Za-z0-9_-]{12,}
    | \bbearer\s+\S{8,} | -----BEGIN\ [A-Z\ ]*PRIVATE\ KEY-----
    | https?://[^\s/]+:[^\s/]+@
''')
PRIVATE_PATH = re.compile(rb'(?i)(?:file:/|/(?:Users|Volumes|private|home|tmp)/|[A-Z]:\\\\|~/)')


def check_text(data, name, share=False):
    if SECRET.search(data):
        raise ValueError(f"Possible credential in {name}. Remove it before copying or exclude that document.")
    if share and PRIVATE_PATH.search(data):
        raise ValueError(f"Private path in {name}. Review its content before sharing.")


def encode(doc):
    return (json.dumps(doc, ensure_ascii=False, indent=2) + "\n").encode()


def fields(doc, keys):
    return {k: doc[k] for k in keys.split() if k in doc}


def public_transcript(doc):
    if isinstance(doc, list):
        return [fields(cue, "start end text") for cue in doc]
    if isinstance(doc.get("cues"), list) and "segments" not in doc:
        return {"cues": public_transcript(doc["cues"])}
    result = fields(doc, "language")
    result["segments"] = []
    for segment in doc["segments"]:
        row = fields(segment, "start end text")
        if "words" in segment:
            row["words"] = [fields(word, "start end text probability") for word in segment["words"]]
        result["segments"].append(row)
    return result


def public_manifest(doc):
    result = fields(doc, "name created platform status sfx")
    for group in ("clips", "broll", "audio"):
        result[group] = [fields(row, "id file kind duration size fps width height transcript license credit")
                         for row in doc.get(group, [])]
    result["music"] = fields(doc.get("music") or {}, "track credit")
    result["renders"] = [fields(row, "file version preset date") for row in doc.get("renders", [])]
    return result


def safe_path(base, name):
    path = Path(name)
    if (not path.parts or path.is_absolute() or path.as_posix() != name or "\\" in name
            or name.startswith("~") or any(c < " " for c in name)
            or any(part.startswith(".") for part in path.parts)):
        raise ValueError(f"Unsafe project path {name!r}")
    full = base / path
    if full.resolve() != full or full.is_symlink():
        raise ValueError(f"Replace the link at {name} with a local file first")
    return full


def stamp(path):
    st = path.stat()
    return st.st_size, st.st_mtime_ns, st.st_ctime_ns, st.st_dev, st.st_ino


class Plan:
    """A plan enumerates exact files. No recursive copy and no fallback to original import paths."""
    def __init__(self, project, share=False):
        self.project = project
        self.share = share
        self.files = {}
        self.missing = set()
        self.font = None
        self.head = None
        self.objects = None
        self.read_project()
        if not share:
            self.read_history()

    def destination(self, name):
        # A nested project name can itself be confidential. Retain clips/ and
        # transcripts/ as siblings so Studio's automatic transcript lookup still works.
        parts = Path(name).parts
        if self.share and len(parts) >= 3 and parts[0] == "projects":
            alias = hashlib.sha256(parts[1].encode()).hexdigest()[:16]
            return Path("assets", alias, *parts[2:]).as_posix()
        return name

    def add(self, name, kind, optional=False, body=None):
        if name in self.files:
            return True
        path = safe_path(self.project, name)
        if not path.exists() and Path(name).parts[0] in studio.ROOT_DIRS:
            path = safe_path(self.project.parent.parent, name)
        if not path.is_file():
            if not optional:
                self.missing.add(name)
            return False
        if kind == "transcript":
            doc = json.loads(path.read_bytes())
            if not (isinstance(doc, list) or (isinstance(doc, dict)
                    and isinstance(doc.get("segments", doc.get("cues")), list))):
                raise ValueError(f"Expected a transcript at {name}")
            if self.share:
                body = encode(public_transcript(doc))
            else:
                receipt = path.with_name("." + path.name + ".words")
                if receipt.is_symlink():
                    raise ValueError(f"Unexpected linked transcript receipt beside {name}")
                if receipt.is_file():
                    receipt_name = Path(name).with_name(receipt.name).as_posix()
                    raw = receipt.read_bytes()
                    if json.loads(raw).get("schema") != 1:
                        raise ValueError(f"Unexpected transcript receipt beside {name}")
                    check_text(raw, receipt_name)
                    self.files[receipt_name] = (receipt, "timing", stamp(receipt), raw)
        if path.suffix.lower() == ".wav":
            receipt, record = provenance.voice_record(path)
            if record:
                # Retain the source binding across moves. Device and inode stamps stay private.
                receipt_name = Path(name).with_name(receipt.name).as_posix()
                raw = encode(fields(record, "schema source sha256 output") if self.share else record)
                check_text(raw, receipt_name, self.share)
                self.files[receipt_name] = (receipt, "dialogue receipt", stamp(receipt), raw)
        if path.suffix.lower() in {".json", ".md", ".txt"}:
            if body is None:
                body = path.read_bytes()
            check_text(body, name, self.share)
        self.files[name] = (path, kind, stamp(path), body)
        return True

    def asset(self, name, kind, optional=False):
        if (not isinstance(name, str) or any(part.lower() == "chats" for part in Path(name).parts)
                or ("versions" in Path(name).parts and Path(name).suffix.lower() not in studio.VIDEO_EXT)
                or Path(name).suffix.lower() not in ({".json"} if kind == "transcript" else MEDIA)):
            raise ValueError(f"Expected a {kind} file at {name!r}")
        return self.add(name, kind, optional)

    def recipe(self, doc):
        for layer in doc["layers"]:
            if self.share:
                layer.pop("note", None)
                layer.pop("label", None)
            kind = layer["type"]
            if kind in ("captions", "text") and self.font is None:
                self.font = "system bold sans (required for text, not copied)"
            if "src" in layer:
                self.asset(layer["src"], "overlay" if kind == "image" else kind)
            for field in ("voice", "transcript", "font", "overlay"):
                if layer.get(field):
                    self.asset(layer[field], field)
            if kind == "video" and not layer.get("transcript") and layer.get("src") in self.files:
                # Follow the resolved clip, never a namesake in the other root.
                src = self.files[layer["src"]][0]
                if src.parent.name in (*layout.SOURCES, "broll"):
                    base = self.project if src.is_relative_to(self.project) else self.project.parent.parent
                    transcript = src.parent.parent / layout.transcript_for(src)
                    name = transcript.relative_to(base).as_posix()
                    if safe_path(base, name).is_file():
                        self.asset(name, "transcript")
                        if self.files[name][0] != transcript:
                            raise ValueError(f"Ambiguous transcript for {layer['src']}. Set an explicit path.")
            if self.share:
                for field in ("src", "voice", "transcript"):
                    if layer.get(field):
                        layer[field] = self.destination(layer[field])
        if self.share:
            doc.pop("note", None)

    def folder(self, directory, kind, extensions):
        root = safe_path(self.project, directory)
        if root.is_dir():
            for path in sorted(root.iterdir()):
                if not path.name.startswith(".") and path.suffix.lower() in extensions:
                    name = path.relative_to(self.project).as_posix()
                    if kind == "chat" and path.stem.lower() in {
                            "drafts", "settings", "credentials", "secrets", "auth", "tokens"}:
                        continue
                    self.add(name, kind)

    def preview_cards(self):
        """Back up referenced preview files without copying the whole render cache."""
        prefix = f"projects/{self.project.name}/"
        for _, kind, _, body in list(self.files.values()):
            if kind != "chat":
                continue
            tab = json.loads(body)
            for message in tab.get("messages", []) if isinstance(tab, dict) else ():
                if not isinstance(message, dict) or not isinstance(message.get("text"), str):
                    continue
                for block in re.findall(r"(?ms)^[ \t]*```[ \t]*rail-card[ \t]*\n(.*?)^[ \t]*```[ \t]*$", message["text"]):
                    try:
                        cards = json.loads(block)
                    except ValueError:
                        continue  # Incomplete examples are ordinary prose.
                    for card in cards if isinstance(cards, list) else [cards]:
                        path = card.get("path") if isinstance(card, dict) else None
                        if isinstance(path, str) and path.startswith(prefix):
                            rel = path.removeprefix(prefix)
                            if Path(rel).parent == Path("work/previews") and Path(rel).suffix.lower() in MEDIA:
                                self.asset(rel, "card", optional=True)

    def read_project(self):
        if not layout.is_project(self.project):
            raise ValueError("Choose a project with media folders or project.json.")
        manifest = layout.manifest(self.project)
        manifest.update(layout.media(self.project, manifest))
        if self.share:
            manifest = public_manifest(manifest)
        for group in ("clips", "broll", "audio", "renders"):
            for item in manifest.get(group, []):
                self.asset(item["file"], group)
                if item.get("transcript"):
                    # New imports reserve a path even before the first transcription.
                    self.asset(item["transcript"], "transcript", optional=True)
                if not self.share and item.get("stems"):
                    for leaf in ("voice-stem.wav", "bed-stem.wav"):
                        self.asset(item["stems"] + "/" + leaf, "stem", optional=True)
        track = (manifest.get("music") or {}).get("track")
        if track:
            self.asset(track, "music")
        for effect in manifest.get("sfx", []):
            self.asset(effect, "sfx")
        if self.share:
            for group in ("clips", "broll", "audio", "renders"):
                for item in manifest[group]:
                    for field in ("file", "transcript"):
                        if item.get(field):
                            item[field] = self.destination(item[field])
            if track:
                manifest["music"]["track"] = self.destination(track)
            manifest["sfx"] = [self.destination(name) for name in manifest.get("sfx", [])]
        self.add("project.json", "manifest", optional=True, body=encode(manifest) if self.share else None)
        for path in sorted(safe_path(self.project, "versions").glob("*.json")):
            if path.name.startswith("."):
                continue
            name = "versions/" + path.name
            doc = json.loads(safe_path(self.project, name).read_bytes())
            self.recipe(doc)
            if self.share:
                # Avoid sharing arbitrary extension metadata in an unrecognized recipe.
                studio.normalize(doc)
            self.add(name, "recipe", body=encode(doc) if self.share else None)
        for group in layout.FOLDERS:
            self.folder(group, group, studio.VIDEO_EXT if group == "versions" else MEDIA)
        if not self.share or not any(kind == "recipe" for _, kind, _, _ in self.files.values()):
            self.folder("samples", "sample", MEDIA)
        if self.share:
            return
        self.add("current.txt", "working cut", optional=True)
        for name in (*history.DOCUMENTS[1:], "preferences.md"):
            self.add(name, "notes", optional=True)
        for folder in ("chats", "chats/closed"):
            self.folder(folder, "chat", {".json"})
        self.preview_cards()
        for directory in ("samples/styles", "work/inspections"):
            for child in safe_path(self.project, directory).glob("*"):
                if not child.name.startswith("."):
                    self.folder(child.relative_to(self.project).as_posix(), "card", MEDIA)
        for directory in ("transcripts", "transcripts/inputs"):
            self.folder(directory, "transcript", {".json"})
        for folder in ("fonts", "overlays", "music", "sfx", "work", "work/inputs"):
            self.folder(folder, folder, MEDIA)
        self.add("work/script.txt", "script", optional=True)
        for path in safe_path(self.project, "work/studio").glob("*/script.txt"):
            self.add(path.relative_to(self.project).as_posix(), "script")

    def read_history(self):
        # Only export reachable Rail documents. Never copy Git configuration, hooks,
        # credentials, reflogs, abandoned objects, external object stores or links.
        store = self.project / ".history.git"
        if store.is_symlink():
            raise ValueError("Unsafe history location")
        if not store.exists():
            return
        for root, dirs, files in os.walk(store):
            for leaf in dirs + files:
                if (Path(root) / leaf).is_symlink():
                    raise ValueError("Symbolic link inside project history")
        for name in ("objects/info/alternates", "info/grafts", "refs/replace", "shallow"):
            if (store / name).exists():
                raise ValueError("History depends on an unsupported external or altered Git store")
        head = history.repository(self.project, "rev-parse", "--verify", "HEAD", check=False)
        if head.returncode:
            if (store / "objects").exists() and not any((store / "objects").glob("[a-f0-9][a-f0-9]/*")):
                return
            raise ValueError("Could not read project history")
        self.head = head.stdout.decode().strip()
        rows = history.repository(self.project, "rev-list", "--objects", self.head).stdout.splitlines()
        names = {}
        for row in rows:
            oid, _, name = row.partition(b" ")
            names[oid] = name.decode()
        self.objects = b"".join(oid + b"\n" for oid in names)
        data = io.BytesIO(history.repository(self.project, "cat-file", "--batch", input=self.objects).stdout)
        for oid, name in names.items():
            found, kind, size = data.readline().split()
            payload = data.read(int(size))
            if oid != found or data.read(1) != b"\n":
                raise ValueError("Unreadable Git object")
            if kind == b"tree":
                continue
            check_text(payload, "project history")
            if kind == b"commit" or name in history.DOCUMENTS:
                continue
            if not re.fullmatch(r"versions/[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\.json", name):
                raise ValueError("History includes files outside the Rail checkpoint format")
            self.recipe(json.loads(payload))

    def report(self):
        rows = []
        for name, (path, kind, signature, body) in sorted(self.files.items()):
            rows.append({"file": name, "destination": self.destination(name), "kind": kind,
                         "shared": not path.is_relative_to(self.project),
                         "bytes": len(body) if body is not None else signature[0]})
        result = {"mode": "share" if self.share else "backup", "files": rows,
                  "missing": sorted(self.missing), "history": self.head, "font": self.font,
                  "excluded": ["workspace settings", "drafts", "unreferenced previews", "caches"]
                  + (["project notes", "chats", "history", "original import paths"] if self.share else [])}
        digest = hashlib.sha256(encode(result))
        for name in sorted(self.files):
            digest.update(encode(self.files[name][2]))
        result["plan"] = digest.hexdigest()
        return result

    def write(self, target):
        if self.missing:
            raise ValueError("Relink before copying: " + ", ".join(sorted(self.missing)))
        target = target.expanduser().absolute()
        if target.exists() or target.is_symlink() or target.resolve().is_relative_to(self.project):
            raise ValueError("Choose a new project folder outside the source project")
        if target.name.startswith((".", "_")):
            raise ValueError("Choose a visible project name")
        with tempfile.TemporaryDirectory(dir=target.parent, prefix=".collect-") as tmp:
            stage = Path(tmp).resolve()
            seen = {}
            saved = 0
            for name, (path, kind, signature, body) in self.files.items():
                out = stage / self.destination(name)
                out.parent.mkdir(parents=True, exist_ok=True)
                if body is not None:
                    with out.open("xb") as f:
                        f.write(body)
                    continue
                # Preserve every logical path for restored versions. Link only immutable
                # imported media within this copy, never back to a source or editable file.
                digest = hashlib.sha256()
                with path.open("rb") as src, out.open("xb") as dst:
                    if os.fstat(src.fileno()).st_ino != signature[-1]:
                        raise ValueError(f"{name} changed during collection")
                    while chunk := src.read(1024 * 1024):
                        digest.update(chunk)
                        dst.write(chunk)
                os.utime(out, ns=(signature[1], signature[1]))
                if not set(Path(name).parts[:-1]).intersection({"renders", "work", "samples"}):
                    key = digest.digest()
                    if key in seen:
                        link = stage / ".duplicate"
                        try:
                            os.link(seen[key], link)
                        except OSError:
                            continue  # Some removable disks do not support hard links.
                        os.replace(link, out)
                        saved += signature[0]
                    else:
                        seen[key] = out
            if self.head:
                pack = history.repository(self.project, "pack-objects", "--stdout", input=self.objects)
                history.repository(stage, "index-pack", "--stdin", input=pack.stdout)
                history.repository(stage, "update-ref", "HEAD", self.head)
            with history.project_lock(self.project):
                if Plan(self.project, self.share).report()["plan"] != self.report()["plan"]:
                    raise ValueError("Project changed during collection. Review the new inventory.")
                if target.exists() or target.is_symlink():
                    raise ValueError("Destination already exists")
                stage.rename(target)
        return saved


def relink(plan, name, replacement):
    if name not in plan.missing:
        raise ValueError("Choose an exact missing path from the inventory. Existing files are never replaced.")
    target = safe_path(plan.project, name)
    replacement = replacement.expanduser()
    if not replacement.is_file() or replacement.suffix.lower() != target.suffix.lower():
        raise ValueError("Choose a replacement of the same file type")
    if target.suffix.lower() == ".json":
        data = replacement.read_bytes()
        check_text(data, name)
        if not isinstance(json.loads(data).get("segments"), list):
            raise ValueError("Expected a transcript")
    target.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.NamedTemporaryFile(dir=target.parent) as tmp:
        with replacement.open("rb") as f:
            while chunk := f.read(1024 * 1024):
                tmp.write(chunk)
        tmp.flush()
        os.link(tmp.name, target)


def main(argv, project_path):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for command in ("inventory", "collect", "relink"):
        sub = commands.add_parser(command)
        sub.add_argument("project", type=Path)
        sub.add_argument("--share", action="store_true", help="omit notes, private paths, chats and history")
        if command == "relink":
            sub.add_argument("missing")
            sub.add_argument("replacement", type=Path)
        else:
            sub.add_argument("--json", action="store_true")
        if command == "collect":
            sub.add_argument("destination", type=Path, help="new project folder")
            sub.add_argument("--dry-run", action="store_true", help="only list proposed contents")
            sub.add_argument("--expect-plan", help="require this inventory plan ID")
    args = parser.parse_args(argv)
    project = project_path(args.project).resolve()
    with history.project_lock(project):
        plan = Plan(project, args.share)
        if args.command == "relink":
            relink(plan, args.missing, args.replacement)
            print(args.missing)
            return
    report = plan.report()
    if args.command == "collect" and not args.dry_run:
        if args.expect_plan and report["plan"] != args.expect_plan:
            raise ValueError("Project changed. Review the inventory before copying.")
        report["deduplicated_bytes"] = plan.write(args.destination)
        if not args.json:
            print(f"Saved {report['deduplicated_bytes']} bytes through deduplication")
            print(args.destination)
            return
    if args.json:
        # The app reads bounded lines. Keep inventories of large libraries parseable.
        length = 0
        for chunk in json.JSONEncoder().iterencode(report):
            if length >= 32768:
                print()
                length = 0
            sys.stdout.write(chunk)
            length += len(chunk)
        print()
        return
    print(f"{report['mode'].title()} · plan {report['plan']}")
    for row in report["files"]:
        path = row["file"]
        if row["destination"] != path:
            path += " → " + row["destination"]
        print(f"{row['kind']:12} {path} ({row['bytes']} bytes)" + (" [shared]" if row["shared"] else ""))
    if report["history"]:
        print("History through " + report["history"])
    if report["font"]:
        print("Font: " + report["font"])
    print("Excluded: " + ", ".join(report["excluded"]))
    for name in report["missing"]:
        print("Missing: " + name)


def cli(argv, project_path):
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        main(argv, project_path)
    except (KeyError, TypeError, AttributeError, ValueError, RuntimeError, OSError,
            subprocess.CalledProcessError, studio.RecipeError) as error:
        sys.exit(f"portable: {error}")


if __name__ == "__main__":
    cli(sys.argv[1:], Path)
