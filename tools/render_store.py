"""Link a rendered file to its exact recipe and the media it was built from.

Only hold the project lock while publishing. FFmpeg runs independently for each job.
"""
from contextlib import contextmanager
from datetime import date
import hashlib
import json
import os
from pathlib import Path
import tempfile

# Bump when the same recipe would render differently. Also recorded in every receipt.
RENDERER_VERSION = 3

try:
    import fcntl
except ImportError:
    fcntl = None


@contextmanager
def project_lock(folder):
    """Serialize short read/modify/write operations without locking a replaceable JSON file."""
    if fcntl is None:
        yield
        return
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def stamp(path):
    stat = path.stat()
    return {"size": stat.st_size, "mtime": stat.st_mtime_ns}


def fingerprint(recipe_bytes, project, layers):
    """Hash small recipe bytes. Use the preview cache's size/mtime identity for large media."""
    inputs, shared = {}, {}
    paths = {layer[key] for layer in layers for key in ("_src", "_voice") if layer.get(key)}
    if any(l["type"] == "captions" and l.get("cues") is None for l in layers):
        for layer in layers:
            if layer["type"] == "video" and layer["captions"]:
                paths.add(layer.get("_transcript") or layer.get("_default_transcript"))
    paths.discard(None)
    for path in paths:
        local = path.is_relative_to(project.dir)
        key = path.relative_to(project.dir if local else project.root).as_posix()
        # Track an absent implicit transcript too. Adding it changes automatic captions.
        (inputs if local else shared)[key] = stamp(path) if path.is_file() else None
    snapshot = {"renderer": RENDERER_VERSION, "recipe": hashlib.sha256(recipe_bytes).hexdigest(),
                "inputs": inputs, "shared": shared}
    snapshot["revision"] = hashlib.sha256(json.dumps(snapshot, sort_keys=True).encode()).hexdigest()
    return snapshot


def preview_receipt(project, movie):
    """The record of the recipe render that made this cut, or None for any other movie. Finished cuts have a preset."""
    path = project.dir / "work/previews" / (movie.name + ".json")
    try:
        record = json.loads(path.read_bytes())
        return record if record["receipt"]["output"] == stamp(movie) else None
    except (OSError, ValueError, KeyError, TypeError):
        return None


def export_record(project, out, version, preset, receipt, stems, audio_intent):
    manifest = project.inside("project.json")
    if manifest.is_symlink():
        raise RuntimeError("Invalid project.json link")
    data = json.loads(manifest.read_bytes()) if manifest.exists() else {"name": project.dir.name}
    if not isinstance(data, dict) or not isinstance(data.setdefault("renders", []), list):
        raise RuntimeError("Invalid project.json render list")
    rel = out.relative_to(project.dir).as_posix()
    data["renders"] = [r for r in data["renders"] if not isinstance(r, dict) or r.get("file") != rel]
    data["renders"].append({
        "file": rel, "version": version, "preset": preset, "date": date.today().isoformat(),
        "note": f"{preset} export of {version}", "receipt": receipt,
        "stems": stems.relative_to(project.dir).as_posix(), "audio_intent": audio_intent,
    })
    return manifest, data


def publish(project, version, preset, out, part, snapshot, stems, no_clobber, *, audio_intent=None, source_file=None):
    """Called under project_lock after rechecking the render inputs.

    Stage metadata before replacing any output. Readers verify the movie stamp, so even
    an interrupted publication can never pair the previous movie with a new recipe.
    """
    if no_clobber and out.exists():
        raise RuntimeError(f"{out.name} already exists. Try exporting again.")
    receipt = {**snapshot, "output": stamp(part)}
    metadata = None
    folder = project.mkdir("work", "studio", version) if stems else None
    if out.parent == project.dir / "versions":
        if out.exists() and not preview_receipt(project, out):
            raise RuntimeError(f"{out.name} became a different cut during rendering. Nothing was replaced.")
        record = {"version": version, "receipt": receipt}
        if stems:  # A finished cut, not a preview.
            record.update(preset=preset, stems=folder.relative_to(project.dir).as_posix(), audio_intent=audio_intent)
        metadata = (project.mkdir("work", "previews") / (out.name + ".json"), record)
    elif stems:
        if out.parent == project.dir / "renders":
            # A custom name represents a distinct export. Preserve its own verification stems.
            if source_file or (out.name != f"{version}.mp4" and project.inside("project.json").exists()):
                folder = project.mkdir("work", "studio", version, "exports", out.name)
            metadata = export_record(project, out, source_file or version, preset, receipt, folder, audio_intent)
    with tempfile.TemporaryDirectory(dir=out.parent, prefix=".publish-") as staging:
        staged = Path(staging) / "metadata.json"
        if metadata:
            staged.write_text(json.dumps(metadata[1], indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        if stems:
            for source in stems:
                os.replace(source, folder / source.name)
        if no_clobber:
            os.link(part, out)
        else:
            os.replace(part, out)
        if metadata:
            os.replace(staged, metadata[0])
