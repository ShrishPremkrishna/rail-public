"""Rail's helpers. Every one is optional.

PROJECT is a name in projects/, or . for the project you are in.

  rail new TITLE [--files FILE ...]     start a project from files or folders
  rail add PROJECT FILE ...             copy in more files or folders
  rail find WORD ...                    search media notes and transcripts
  rail catalog PROJECT [--find WORDS] [--file inputs/FILE] [--offset N]
  rail inventory PROJECT [--share]      list portable inputs and missing files
  rail collect PROJECT DEST [--share] [--dry-run]  make a self-contained project
  rail relink PROJECT MISSING_PATH REPLACEMENT     copy a missing source back
  rail look INPUT OUTPUT.jpg            contact sheet or --at SECONDS
  rail listen INPUT OUTPUT.wav          audio excerpt and levels
  rail words INPUT OUTPUT.json          transcribe speech
  rail voice INPUT OUTPUT.wav           clean dialogue
  rail init PROJECT VERSION             start an editable timeline
  rail edit PROJECT VERSION --help      trim, move or correct text
  rail save PROJECT VERSION < cut.json  validate and add a new timeline
  rail validate PROJECT VERSION         check a timeline and its inputs
  rail preview PROJECT VERSION          quick, small render of a timeline to versions/VERSION.mp4
  rail finish PROJECT VERSION [--preset instagram|tiktok|shorts|source]
                                        the same cut at full quality, replacing its preview
  rail export PROJECT VERSION [--preset instagram|tiktok|shorts|source] [--format mp4|mov]
    VERSION can be a recipe name or a movie path, e.g. versions/opening.mp4
  rail verify PROJECT FILENAME          check an export, script and available stems
  rail history PROJECT [--restore COMMIT VERSION NEW]
  rail note PROJECT "decision"          append a decision
  rail doctor                           check the local runtime

Other tools: captions, check, compose, cut, render, sample, setup. Use COMMAND --help.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys

if __package__:
    from . import layout
else:
    import layout

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parent
PROJECTS = Path(os.environ.get("RAIL_PROJECTS") or ROOT / "projects").resolve()


def project_path(name):
    project = Path.cwd().resolve() if name == "." else (PROJECTS / name).resolve()
    if project.parent != PROJECTS or project.name.startswith((".", "_")):
        raise ValueError("Choose a project in the Rail folder")
    return project


def run(tool, *args):
    return subprocess.call([sys.executable, "-Bs", str(TOOLS / (tool + ".py")), *args])


def verify(args):
    ap = argparse.ArgumentParser(description="Check an exported movie using its recorded stems")
    ap.add_argument("project")
    ap.add_argument("file")
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--no-words", action="store_true")
    group.add_argument("--expect", type=Path, help="script for this export")
    ap.add_argument("-o", "--out", type=Path)
    a = ap.parse_args(args)
    project = project_path(a.project)
    rel = Path(a.file)
    if rel.parent == Path("."):
        rel = Path("renders") / rel
    file = project / rel
    if (rel.parent.as_posix() not in ("renders", "exports", "versions") or file.resolve() != file
            or not file.is_file() or file.suffix.lower() not in layout.VIDEO_EXT):
        ap.error("Expected a movie in renders/, exports/ or versions/")
    manifest = layout.manifest(project)
    record = next((r for r in reversed(manifest.get("renders", []))
                   if isinstance(r, dict) and r.get("file") == rel.as_posix()), {})
    if rel.parent.name == "versions":
        try:
            record = json.loads((project / "work/previews" / (file.name + ".json")).read_bytes())
        except (OSError, ValueError):
            pass
    receipt = record.get("receipt")
    if isinstance(receipt, dict) and "output" in receipt:
        info = file.stat()
        if receipt["output"] != {"size": info.st_size, "mtime": info.st_mtime_ns}:
            record = {}  # A replacement movie does not inherit the old mix or script.
    check_name = file.name if rel.parent.name == "renders" else rel
    out = a.out or project / "work/checks" / check_name
    flags = ["--platform", record.get("preset", "source")]
    if record.get("audio_intent") in ("silent", "music"):
        flags.extend(["--audio-intent", record["audio_intent"]])
    if record.get("stems"):
        stems = (project / record["stems"]).resolve()
        files = [(stems / (name + "-stem.wav")).resolve() for name in ("voice", "bed")]
        if all(path.is_relative_to(project / "work") and path.is_file() for path in files):
            flags += ["--voice", files[0], "--bed", files[1]]
    # A plain movie need not match a same-named recipe or a project-wide script.
    version = record.get("version")
    script = None
    if isinstance(version, str) and version and Path(version).name == version and version != "..":
        script = project / "work/studio" / version / "script.txt"
        if not script.is_file() and len(list((project / "versions").glob("*.json"))) <= 1:
            script = project / "work/script.txt"
    if a.no_words:
        flags += ["--no-words"]
    elif a.expect:
        flags += ["--expect", a.expect]
    elif script and record.get("audio_intent") not in ("silent", "music") and script.is_file() and script.resolve().is_relative_to(project):
        flags += ["--expect", script]
    return run("check", file, "-o", out, *flags)


def main(argv):
    if not argv or argv[0] in ("help", "--help", "-h"):
        print(__doc__)
        return 0
    cmd, *args = argv
    if cmd == "verify":
        return verify(args)
    if cmd in ("inventory", "collect", "relink"):
        import portable
        return portable.cli([cmd, *args], project_path)
    if cmd in ("new", "add", "find", "catalog"):
        return run("project", cmd, *args)
    if cmd in ("history", "note", "init", "save", "edit", "preview", "finish", "export", "render", "validate", "compose", "sample"):
        if args and not args[0].startswith("-"):
            args[0] = project_path(args[0])
        if cmd == "history":
            return run("history", *args)
        if cmd == "note":
            if len(args) != 2:
                raise ValueError('rail note PROJECT "text"')
            return run("history", args[0], "--note=" + args[1])
        if cmd == "validate":
            cmd = "check"
        if cmd == "preview":
            args.append("--preview")
            cmd = "render"
        if cmd == "finish":
            args.append("--finish")
            cmd = "render"
        if cmd == "export":
            args.append("--export")
            cmd = "render"
        if cmd == "render":
            for i, arg in enumerate(args):
                if arg == "--preset=shorts":
                    args[i] = "--preset=youtube"
                elif arg == "shorts" and i and args[i-1] == "--preset":
                    args[i] = "youtube"
        return run("studio", cmd, *args)
    if cmd in ("captions", "check", "cut", "doctor", "listen", "look", "setup", "voice", "words"):
        return run(cmd, *args)
    raise ValueError("Unknown command. Run rail --help.")


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (ValueError, OSError) as err:
        sys.exit(f"rail: {err}")
