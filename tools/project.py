#!/usr/bin/env python3
"""Set up RAIL projects, add media to them, and find media across them.

  project.py new NAME
  project.py add PROJECT FILE... [--broll] [--about TEXT] [--tags a,b]
                 [--source URL] [--license L] [--credit C]
  project.py find WORDS... [--json]

Projects live in projects/ next to tools/ (override with --root DIR or the
RAIL_PROJECTS environment variable). Each has a project.json manifest; see
projects/README.md. Standard library only; uses ffprobe for metadata when present.
"""
import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SKELETON = REPO / "projects" / "_example"
FOLDERS = ["clips", "broll", "transcripts", "samples", "work", "renders"]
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
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(path)


def cmd_new(args):
    name = args.name
    if not NAME_RE.match(name):
        fail(f"bad name {name!r}: use lowercase letters, digits, '-', '_' or '.', starting with a letter or digit")
    dest = root_dir(args) / name
    if dest.exists():
        fail(f"{dest} already exists; pick another name")
    for d in FOLDERS:
        (dest / d).mkdir(parents=True)
    brief = SKELETON / "brief.md"
    text = brief.read_text(encoding="utf-8") if brief.exists() else "# Brief: <name>\n"
    (dest / "brief.md").write_text(text.replace("<name>", name), encoding="utf-8")
    save(dest / "project.json", {
        "name": name,
        "created": datetime.date.today().isoformat(),
        "platform": args.platform,
        "status": "planning",
        "summary": args.summary or "",
        "clips": [], "broll": [],
        "music": {"track": "", "credit": ""},
        "sfx": [], "renders": [],
    })
    print(dest)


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


def free_name(folder, name):
    dst = folder / name
    stem, ext, n = dst.stem, dst.suffix, 2
    while dst.exists():
        dst = folder / f"{stem}-{n}{ext}"
        n += 1
    return dst


def cmd_add(args):
    proj = Path(args.project)
    if not (proj / "project.json").exists():
        proj = root_dir(args) / args.project
    manifest_path = proj / "project.json"
    if not manifest_path.exists():
        fail(f"no project.json in {proj}; run: project.py new NAME")
    data = load(manifest_path)
    tags = [t.strip() for t in (args.tags or "").split(",") if t.strip()]
    for f in args.files:
        src = Path(f).expanduser().resolve()
        if not src.is_file():
            fail(f"not a file: {f}")
        folder = proj / ("broll" if args.broll else "clips")
        folder.mkdir(exist_ok=True)
        dst = free_name(folder, src.name)
        clone(src, dst)
        rel = f"{folder.name}/{dst.name}"
        meta = {} if src.suffix.lower() in PHOTO_EXT else probe(dst)
        if args.broll:
            entry = {"file": rel, "kind": "photo" if src.suffix.lower() in PHOTO_EXT else "video"}
            if "duration" in meta:
                entry["duration"] = meta["duration"]
            entry.update({"about": args.about or "", "tags": tags,
                          "source": args.source or "user", "license": args.license or "",
                          "credit": args.credit or ""})
            data.setdefault("broll", []).append(entry)
        else:
            entry = {"file": rel, "original": str(src), "duration": None, "size": dst.stat().st_size,
                     "fps": None, "width": None, "height": None, "shot": None}
            entry.update(meta)
            entry.update({"about": args.about or "", "tags": tags,
                          "transcript": f"transcripts/{dst.stem}.json"})
            data.setdefault("clips", []).append(entry)
        print(f"{proj.name}/{rel}")
    save(manifest_path, data)


def words_match(text, words):
    low = text.lower()
    return all(w in low for w in words)


def search(root, words):
    hits = []
    for manifest_path in sorted(root.glob("*/project.json")):
        proj = manifest_path.parent
        if proj.name.startswith(("_", ".")):
            continue
        try:
            data = load(manifest_path)
        except (OSError, json.JSONDecodeError) as e:
            print(f"project.py: skipping {manifest_path}: {e}", file=sys.stderr)
            continue
        if words_match(data.get("summary", ""), words):
            hits.append({"project": proj.name, "file": "project.json", "path": str(manifest_path),
                         "kind": "summary", "text": data["summary"]})
        for kind in ("clips", "broll"):
            for item in data.get(kind, []):
                text = " ".join([item.get("file", ""), item.get("about", ""), " ".join(item.get("tags", []))])
                if words_match(text, words):
                    hits.append({"project": proj.name, "file": item.get("file", ""),
                                 "path": str(proj / item.get("file", "")), "kind": kind[:-1] if kind == "clips" else kind,
                                 "text": item.get("about", "")})
        # Transcripts: map each to its clip through the manifest, else through its "source" field.
        by_transcript = {c.get("transcript"): c.get("file") for c in data.get("clips", []) if c.get("transcript")}
        for tpath in sorted((proj / "transcripts").glob("*.json")):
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
            rel = f"transcripts/{tpath.name}"
            clip = by_transcript.get(rel) or f"clips/{Path(str(source or tpath.stem)).name}"
            for seg in segs:
                if isinstance(seg, dict) and words_match(str(seg.get("text", "")), words):
                    hits.append({"project": proj.name, "file": clip, "path": str(proj / clip),
                                 "kind": "speech", "start": seg.get("start"), "end": seg.get("end"),
                                 "text": seg.get("text", "").strip()})
    return hits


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

    n = sub.add_parser("new", help="make projects/NAME from the skeleton")
    n.add_argument("name")
    n.add_argument("--platform", default="instagram")
    n.add_argument("--summary", help="one line: what this video is")
    n.set_defaults(func=cmd_new)

    a = sub.add_parser("add", help="copy files into a project and record them in project.json")
    a.add_argument("project", help="project name or folder")
    a.add_argument("files", nargs="+")
    a.add_argument("--broll", action="store_true", help="photos or B-roll (default: the user's clips)")
    a.add_argument("--about", help="one line: what is in it and who")
    a.add_argument("--tags", help="comma-separated")
    a.add_argument("--source", help="URL it came from (default: user)")
    a.add_argument("--license")
    a.add_argument("--credit")
    a.set_defaults(func=cmd_add)

    f = sub.add_parser("find", help="search every project's media notes and transcripts")
    f.add_argument("words", nargs="+", help="all must appear (case-insensitive)")
    f.add_argument("--json", action="store_true")
    f.set_defaults(func=cmd_find)

    args = p.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
