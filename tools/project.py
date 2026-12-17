#!/usr/bin/env python3
"""Set up RAIL projects, add media to them, and find media across them.

  project.py new NAME
  project.py add PROJECT FILE... [--broll] [--about TEXT] [--tags a,b]
                 [--source URL] [--license L] [--credit C]
  project.py find WORDS... [--json]

Projects live in projects/ next to tools/ (override with --root DIR or the
RAIL_PROJECTS environment variable). A project.json manifest is optional. See
projects/README.md. Standard library only; uses ffprobe for metadata when present.
"""
import argparse
import datetime
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import uuid

if __package__:
    from . import history, layout, words as speech
else:
    import history, layout
    import words as speech
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
FOLDERS = ["inputs", "versions"]
PHOTO_EXT = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".webp", ".gif", ".tif", ".tiff", ".bmp"}
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9._-]*$")


def fail(msg):
    print(f"project.py: {msg}", file=sys.stderr)
    sys.exit(1)


def root_dir(args):
    return Path(args.root or os.environ.get("RAIL_PROJECTS") or REPO / "projects").expanduser().resolve()


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def save(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", encoding="utf-8", delete=False) as out:
        json.dump(data, out, indent=2, ensure_ascii=False)
        out.write("\n")
    os.replace(out.name, path)


def cmd_new(args):
    name = args.name
    if not NAME_RE.match(name):  # A title, such as "Museum trip". The folder gets a plain version of it.
        args.title = args.title or name
        plain = unicodedata.normalize("NFKD", name).encode("ascii", "ignore").decode().lower()
        name = re.sub("[^a-z0-9]+", "-", plain).strip("-")[:80] or "project"
    dest = root_dir(args) / name
    if dest.exists():
        fail(f"{dest} already exists; pick another name")
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent, prefix=".new-") as tmp:
        staged = Path(tmp) / name
        initialize(staged, name, args)
        if args.files:
            add_media(staged, args)
        staged.rename(dest)
    print(dest)


def initialize(dest, name, args):
    """The same folder the app makes."""
    for d in FOLDERS:
        (dest / d).mkdir(parents=True)
    save(dest / "project.json", {
        "name": name, "displayName": args.title or name,
        **({"summary": args.summary} if args.summary else {}),
    })


def probe(path):
    """Duration, fps, size in pixels and shot date from ffprobe; {} when unavailable."""
    if not shutil.which("ffprobe"):
        return {}
    try:
        out = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries",
             "format=duration:format_tags:stream=codec_type,width,height,avg_frame_rate,r_frame_rate:stream_tags"
             ":stream_side_data=rotation",
             "-of", "json", str(path)],
            capture_output=True, text=True, check=True).stdout
        info = json.loads(out)
    except (subprocess.CalledProcessError, json.JSONDecodeError):
        return {}
    meta = {}
    fmt = info.get("format", {})
    video = next((s for s in info.get("streams", []) if s.get("codec_type") == "video"), None)
    try:
        dur = float(fmt.get("duration", ""))
        meta["duration"] = round(dur, 3)
    except ValueError:
        pass
    if video:
        rate = video.get("avg_frame_rate") or video.get("r_frame_rate") or "0/0"
        num, _, den = rate.partition("/")
        try:
            if float(den or 1) > 0 and float(num) > 0:
                meta["fps"] = round(float(num) / float(den or 1), 3)
        except ValueError:
            pass
        if video.get("width"):
            meta["width"], meta["height"] = video["width"], video["height"]
            rot = next((d["rotation"] for d in video.get("side_data_list", []) if "rotation" in d),
                       (video.get("tags") or {}).get("rotate", 0))
            try:
                if round(float(rot)) % 180:  # a phone clip stored on its side plays upright: record it as seen
                    meta["width"], meta["height"] = video["height"], video["width"]
            except (TypeError, ValueError):
                pass
    tags = {k.lower(): v for k, v in {**fmt.get("tags", {}), **((video or {}).get("tags") or {})}.items()}
    shot = tags.get("com.apple.quicktime.creationdate") or tags.get("creation_time")
    if shot:
        meta["shot"] = shot
    return meta


def clone(src, dst):
    """Copy-on-write clone where the filesystem allows it (free on APFS), else a normal copy."""
    if sys.platform == "darwin":
        if subprocess.run(["cp", "-c", str(src), str(dst)], capture_output=True).returncode == 0:
            return
    shutil.copy2(src, dst)


def cmd_add(args):
    proj = Path(args.project)
    if not proj.is_absolute() and len(proj.parts) == 1:
        proj = root_dir(args) / args.project
    if not layout.is_project(proj):
        fail(f"no project in {proj}; run: project.py new NAME")
    for path in add_media(proj.resolve(), args):
        print(f"{proj.name}/{path}")


def sources(paths):
    """Every file given, looking inside folders. Hidden files and links found there are skipped."""
    for path in paths:
        path = Path(path).expanduser().resolve()
        if path.is_dir():
            yield from sorted(p for p in path.rglob("*") if p.is_file() and not p.is_symlink()
                              and not any(part.startswith(".") for part in p.relative_to(path).parts))
        elif path.is_file():
            yield path
        else:
            fail(f"not a file: {path}")


def add_media(proj, args):
    """Stage the entire batch, then publish with fresh manifest state under one lock."""
    files = list(sources(args.files))
    with tempfile.TemporaryDirectory(dir=proj, prefix=".import-") as tmp:
        staged = []
        for i, src in enumerate(files):
            kind = src.suffix.lower()
            group = ("audio" if kind in layout.AUDIO_EXT else
                     "broll" if kind in PHOTO_EXT or (args.broll and kind in layout.VIDEO_EXT) else
                     "clips" if kind in layout.VIDEO_EXT else None)  # Anything else is just a file to read.
            part = Path(tmp) / (str(i) + src.suffix)
            clone(src, part)
            staged.append((src, part, group, {} if group is None or kind in PHOTO_EXT else probe(part)))
        with history.project_lock(proj):
            manifest = proj / "project.json"
            data = layout.manifest(proj)
            data.update(layout.media(proj, data))
            inputs = proj / "inputs"
            if inputs.is_symlink():
                fail(f"invalid import location: {inputs}")
            inputs.mkdir(exist_ok=True)
            used = {p.stem.casefold() for p in inputs.iterdir()}
            used.update(Path(c["file"]).stem.casefold() for c in data["clips"])
            published = []
            try:
                for src, part, group, meta in staged:
                    stem = src.stem
                    n = 2
                    while stem.casefold() in used:
                        stem = f"{src.stem}-{n}"
                        n += 1
                    used.add(stem.casefold())
                    dst = inputs / (stem + src.suffix)
                    os.link(part, dst)
                    published.append(dst)
                    if group is None:
                        continue
                    rel = dst.relative_to(proj)
                    entry = dict(id=uuid.uuid4().hex, file=rel.as_posix(),
                                 about=args.about or "", tags=[t.strip() for t in (args.tags or "").split(",") if t.strip()])
                    if group == "audio":
                        entry.update(kind="audio", size=part.stat().st_size, duration=meta.get("duration"),
                                     license=args.license or "", credit=args.credit or "")
                    elif group == "broll":
                        entry.update(kind="photo" if src.suffix.lower() in PHOTO_EXT else "video",
                                     source=args.source or "user", license=args.license or "", credit=args.credit or "")
                    else:
                        entry.update(original=str(src), duration=None, size=part.stat().st_size, fps=None,
                                     width=None, height=None, shot=None,
                                     transcript=layout.transcript_for(rel).as_posix())
                    entry.update(meta)
                    data[group].append(entry)
                save(manifest, data)
            except BaseException:
                for dst in published:
                    dst.unlink(missing_ok=True)
                raise
            history.record(proj, f"Import {len(files)} files")
            return [p.relative_to(proj) for p in published]


def words_match(text, words):
    low = text.lower()
    return all(w in low for w in words)


def search(root, words, *, project=None, file=None):
    hits = []
    for proj in [project] if project else sorted(root.glob("*")):
        manifest_path = proj / "project.json"
        if proj.name.startswith(("_", ".")) or not layout.is_project(proj):
            continue
        try:
            data = layout.manifest(proj)
            data.update(layout.media(proj, data))
        except (OSError, ValueError) as e:
            print(f"project.py: skipping {manifest_path}: {e}", file=sys.stderr)
            continue
        if data.get("summary") and words_match(data["summary"], words):
            hits.append({"project": proj.name, "file": "project.json", "path": str(manifest_path),
                         "kind": "summary", "text": data["summary"]})
        for kind in ("clips", "broll", "audio"):
            for item in data.get(kind, []):
                text = " ".join([item.get("file", ""), item.get("about", ""), " ".join(item.get("tags", []))])
                if words_match(text, words):
                    hits.append({"project": proj.name, "file": item.get("file", ""),
                                 "path": str(proj / item.get("file", "")), "kind": kind[:-1] if kind == "clips" else kind,
                                 "text": item.get("about", "")})
        # Transcripts: map each to its clip through the manifest, else through its "source" field.
        by_transcript = {}
        for c in data.get("clips", []):
            by_transcript.setdefault(c.get("transcript"), []).append(c.get("file"))
        if (proj / "transcripts").is_symlink():
            continue
        paths = list((proj / "transcripts").glob("*.json"))
        if not (proj / "transcripts/inputs").is_symlink():
            paths.extend((proj / "transcripts/inputs").glob("*.json"))
        for tpath in sorted(paths):
            rel = tpath.relative_to(proj).as_posix()
            if tpath.is_symlink() or (file and tpath.stem != Path(file).stem
                                    and file not in by_transcript.get(rel, ())):
                continue
            try:
                words_json = load(tpath)
            except (OSError, json.JSONDecodeError):
                continue
            if isinstance(words_json, list):  # a cue list [{"start","end","text"}], as captions.py takes
                segs, source = words_json, None
            elif isinstance(words_json, dict):
                segs, source = words_json.get("segments") or words_json.get("cues") or [], words_json.get("source")
            else:
                continue
            matches = by_transcript.get(rel, [])
            if len(matches) > 1:
                matches = [m for m in matches if m and Path(m).name == Path(str(source)).name]
                if len(matches) != 1:
                    continue
            clip = (matches and matches[0]) or f"clips/{Path(str(source or tpath.stem)).name}"
            if file and clip != file:
                continue
            if project and (not isinstance(clip, str) or Path(clip).parent.as_posix() not in layout.SOURCES):
                continue
            src = proj / clip
            if src.is_file() and src.resolve() == src and speech.stale_timing(src, tpath):
                hits.append({"project": proj.name, "file": clip, "kind": "stale",
                             "text": "Source changed. Review transcript timing before use."})
                continue
            for seg in segs:
                if isinstance(seg, dict) and words_match(str(seg.get("text", "")), words):
                    hits.append({"project": proj.name, "file": clip, "path": str(proj / clip),
                                 "kind": "speech", "start": seg.get("start"), "end": seg.get("end"),
                                 "text": seg.get("text", "").strip()})
    return hits


def catalog(project, *, query="", file=None, offset=0, at=0, duration=None):
    """A bounded page of project-relative inputs or matching, timed excerpts."""
    if (type(offset) is not int or offset < 0 or not math.isfinite(at) or at < 0
            or (duration is not None and (not math.isfinite(duration) or duration <= 0))):
        raise ValueError("Choose a nonnegative offset and start, and a positive duration.")
    if not layout.is_project(project):
        raise ValueError("Unknown project")
    if file and Path(file).parent.as_posix() not in layout.SOURCES:
        raise ValueError("Choose a project clip.")
    if query.strip() or file:
        matches = search(project.parent, query.lower().split(), project=project, file=file)
        items = []
        for hit in matches:
            if file and hit["kind"] not in ("speech", "stale"):
                continue
            if hit["kind"] == "speech":
                start, end = hit.get("start"), hit.get("end")
                if not all(isinstance(t, (float, int)) and math.isfinite(t) for t in (start, end)):
                    continue
                if end <= at or (duration is not None and start >= at + duration):
                    continue
            items.append({k: v for k, v in hit.items() if k not in ("path", "project")})
    else:
        if at or duration:
            raise ValueError("Choose a transcript file or search term for a time range.")
        items = []
        for group, rows in layout.media(project, layout.manifest(project)).items():
            for row in rows:
                rel = row["file"]
                if Path(rel).parent.as_posix() not in layout.FOLDERS:
                    continue
                path = project / rel
                if path.parent.is_symlink() or path.is_symlink():
                    continue
                item = {"file": rel, **{k: row[k] for k in ("duration", "about") if row.get(k)}}
                if not path.is_file():
                    item["missing"] = True
                elif group == "clips":
                    transcript = project / layout.transcript_for(rel)
                    item["transcribed"] = (transcript.resolve() == transcript and transcript.is_file()
                                            and not speech.stale_timing(path, transcript))
                items.append(item)
        for directory in ("versions", "renders", "exports"):
            extensions = layout.VIDEO_EXT | ({".json"} if directory == "versions" else set())
            items.extend({"file": rel} for rel in layout.files(project, directory, extensions))
    page, size = [], 0
    for row in items[offset:offset + 40]:
        for key in ("text", "about"):
            if len(str(row.get(key, ""))) > 1600:
                row[key] = str(row[key])[:1600]
                row["truncated"] = True
        length = len(json.dumps(row, ensure_ascii=False))
        if page and size + length > 7600:
            break
        page.append(row)
        size += length
    end = offset + len(page)
    result = {"total": len(items), "next": end if end < len(items) else None, "items": page}
    if file and not items and not (project / layout.transcript_for(file)).exists():
        result["status"] = "No transcript. Request speech for this clip first."
    return result


def cmd_catalog(args):
    if Path(args.project).name != args.project or args.project.startswith(("_", ".")):
        fail("Choose a project name")
    try:
        page = catalog(root_dir(args) / args.project, query=args.find, file=args.file, offset=args.offset,
                       at=args.at, duration=args.duration)
        print(json.dumps(page, ensure_ascii=False))
    except (OSError, ValueError) as error:
        fail(str(error))


def cmd_find(args):
    words = [w.lower() for w in args.words]
    hits = search(root_dir(args), words)
    if args.json:
        print(json.dumps(hits, indent=2, ensure_ascii=False))
        return
    if not hits:
        print("no matches")
        return
    for h in hits:
        when = f" {h['start']:.2f}-{h['end']:.2f}s" if h["kind"] == "speech" else ""
        print(f"{h['project']}  {h['file']}{when}  [{h['kind']}]  {h['text']}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--root", help="projects folder (default: projects/ in this repo, or $RAIL_PROJECTS)")
    sub = p.add_subparsers(dest="cmd", required=True)

    n = sub.add_parser("new", help="make a project folder")
    n.add_argument("name", help="any title, such as \"Museum trip\"")
    n.add_argument("--summary", help="one line: what this video is")
    n.add_argument("--title")
    n.add_argument("--files", nargs="*", help="files or whole folders to copy in")
    n.set_defaults(func=cmd_new, broll=False, about=None, tags=None,
                   source=None, license=None, credit=None)

    a = sub.add_parser("add", help="copy files or whole folders into a project")
    a.add_argument("project", help="project name or folder")
    a.add_argument("files", nargs="+")
    a.add_argument("--broll", action="store_true", help="record videos as B-roll, not the person's own footage")
    a.add_argument("--about", help="one line: what is in it and who")
    a.add_argument("--tags", help="comma-separated")
    a.add_argument("--source", help="URL it came from (default: user)")
    a.add_argument("--license")
    a.add_argument("--credit")
    a.set_defaults(func=cmd_add)

    c = sub.add_parser("catalog", help="page through project files, search results or one transcript")
    c.add_argument("project")
    c.add_argument("--file", help="clip path such as inputs/take.mov")
    c.add_argument("--find", default="")
    c.add_argument("--offset", type=int, default=0)
    c.add_argument("--at", type=float, default=0)
    c.add_argument("--duration", type=float)
    c.set_defaults(func=cmd_catalog)

    f = sub.add_parser("find", help="search every project's media notes and transcripts")
    f.add_argument("words", nargs="+", help="all must appear (case-insensitive)")
    f.add_argument("--json", action="store_true")
    f.set_defaults(func=cmd_find)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
