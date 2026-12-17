"""Read-only project discovery shared by editing, search, and transfer."""
import json
from pathlib import Path

VIDEO_EXT = {".mov", ".mp4", ".m4v", ".mkv", ".webm", ".avi", ".mts", ".3gp"}
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".webp", ".heic", ".heif", ".gif", ".bmp", ".tif", ".tiff"}
AUDIO_EXT = {".mp3", ".wav", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".flac", ".aif", ".aiff", ".caf"}

SOURCES = ("clips", "inputs")
FINISHED = ("versions", "renders", "exports", "samples", "work/previews")
FOLDERS = (*SOURCES, "audio", "broll", "versions", "renders", "exports")


def is_project(folder):
    path = folder / "project.json"
    if folder.is_symlink() or path.is_symlink():
        return False
    return path.is_file() or any((folder / d).is_dir() and not (folder / d).is_symlink() for d in FOLDERS)


def manifest(folder):
    path = folder / "project.json"
    if path.is_symlink():
        raise ValueError("Invalid project.json link")
    if not path.exists():
        return {"name": folder.name}
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict):
        raise ValueError("Expected a project.json object.")
    return data


def transcript_for(clip):
    """Keep same-named takes separate while preserving the original clips/ layout."""
    clip = Path(clip)
    folder = "transcripts/inputs" if clip.parent.name == "inputs" else "transcripts"
    return Path(folder, clip.stem + ".json")


def files(folder, directory, extensions):
    base = folder / directory
    if base.is_dir() and not base.is_symlink():
        for path in sorted(base.iterdir()):
            if (path.suffix.lower() in extensions and not path.name.startswith(".")
                    and not path.is_symlink() and path.is_file()):
                yield path.relative_to(folder).as_posix()


def media(folder, data):
    """Preserve manifest order, including missing sources. Append files placed by other editors."""
    groups = {
        "clips": (SOURCES, VIDEO_EXT),
        "broll": (("broll", "inputs"), VIDEO_EXT | IMAGE_EXT),
        "audio": (("audio", "inputs"), AUDIO_EXT),
    }
    result = {}
    known = set()
    for group, (dirs, extensions) in groups.items():
        entries = data.get(group, [])
        if not isinstance(entries, list) or not all(
                isinstance(row, dict) and isinstance(row.get("file"), str) for row in entries):
            raise ValueError(f"Invalid project.json {group} list")
        rows = entries.copy()
        known.update(row["file"] for row in rows)
        for directory in dirs:
            for rel in files(folder, directory, extensions):
                if rel in known:
                    continue
                known.add(rel)
                row = {"file": rel}
                if group == "clips":
                    row["transcript"] = transcript_for(rel).as_posix()
                rows.append(row)
        result[group] = rows
    return result
