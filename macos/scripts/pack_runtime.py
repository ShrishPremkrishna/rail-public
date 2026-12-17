"""Build a relocatable runtime for one kind of Mac. Run it with the Python that has that Mac's packages."""
import hashlib
import html
import importlib.metadata
import json
import os
import platform
import plistlib
import re
from pathlib import Path
import shutil
import subprocess
import sys
import sysconfig

from packaging.requirements import Requirement

SOURCE = Path(__file__).resolve().parents[2]
PYTHON = Path(sys.base_prefix)
VERSION = f"python{sys.version_info.major}.{sys.version_info.minor}"
ARCH = platform.machine()
MEDIA = SOURCE / "macos/.build/media" / ARCH
# Rail decodes sound with its own FFmpeg. faster-whisper only needs this name to import.
NO_AV = '"""Not included. Rail reads sound with its own FFmpeg before calling faster-whisper."""\n'
TOOLS = [  # name, version, terms, home, source file
    ("FFmpeg", "9.1", "GPL 3 or later, as built here", "https://ffmpeg.org", "ffmpeg-9.1.tar.xz"),
    ("x264", "b35605a", "GPL 2 or later", "https://www.videolan.org/developers/x264.html", "x264-b35605a.tar.bz2"),
    ("LAME", "4.0", "LGPL 2 or later", "https://lame.sourceforge.io", "lame-4.0.tar.gz"),
    ("dav1d", "1.5.5", "BSD 2-Clause", "https://code.videolan.org/videolan/dav1d", "dav1d-1.5.5.tar.xz"),
    ("Git", "2.56.1", "GPL 2", "https://git-scm.com", "git-2.56.1.tar.xz"),
]


def packages(dest):
    """Copy installed wheel records, never the whole developer environment."""
    pending = ["faster-whisper", "numpy", "Pillow"]
    seen = {"av"}
    rows = []
    while pending:
        pkg = importlib.metadata.distribution(pending.pop())
        if pkg.name in seen:
            continue
        seen.add(pkg.name)
        meta = pkg.metadata
        terms = meta.get("License-Expression") or next(
            (c.split(" :: ")[-1] for c in meta.get_all("Classifier") or [] if c.startswith("License :: OSI Approved :: ")),
            (meta.get("License") or "").strip().split("\n")[0][:60])
        included = any(re.match(r"(?i)(licen[sc]e|copying|notice|copyright)", f.name) for f in pkg.files or ())
        rows.append((pkg.name, pkg.version, terms, f"https://pypi.org/project/{pkg.name}/", included))
        for dep in map(Requirement, pkg.requires or []):
            if not dep.marker or dep.marker.evaluate():
                pending.append(dep.name)
        for item in pkg.files or ():
            if (".." in item.parts or item.is_absolute() or item.suffix in (".pyc", ".pth")
                    or item.name in ("direct_url.json", "uv_cache.json", "uv_build.json")):
                continue
            src = Path(item.locate())
            if not src.is_file() or src.is_symlink():
                continue
            out = dest / item
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(src, out)
    (dest / "av").mkdir()
    (dest / "av/__init__.py").write_text(NO_AV)
    return sorted(rows, key=lambda row: row[0].lower())


def credits(root, rows):
    """Whose work this is, its terms, and the exact source of the tools whose terms ask for it."""
    folder = root / "licenses"
    shutil.copytree(MEDIA / "licenses", folder)
    (folder / "python").mkdir()
    shutil.copyfile(Path(sysconfig.get_path("stdlib")) / "LICENSE.txt", folder / "python/LICENSE.txt")
    source = folder / "source"
    source.mkdir()
    for *_, name in TOOLS:
        shutil.copyfile(MEDIA.parent / "sources" / name, source / name)
    shutil.copyfile(SOURCE / "macos/scripts/build_media.sh", source / "build_media.sh")
    texts = folder / "speech"
    texts.mkdir()
    shutil.copyfile(SOURCE / "macos/scripts/licenses/whisper.txt", texts / "whisper.txt")
    for name, *_, included in rows:
        if not included:  # These come without their terms, so Rail keeps a copy. A new one stops the build.
            shutil.copyfile(SOURCE / f"macos/scripts/licenses/{name}.txt", texts / f"{name}.txt")
    speech = [("Whisper small, by OpenAI", "", "MIT", "https://github.com/openai/whisper"), *rows,
              ("Python", platform.python_version(), "PSF License", "https://www.python.org")]
    if ARCH == "x86_64":
        shutil.copyfile(SOURCE / "macos/scripts/licenses/intel-math.txt", texts / "intel-math.txt")
        speech.append(("Intel oneMKL and OpenMP, inside ctranslate2", "", "Intel Simplified Software License",
                       "https://www.intel.com/content/www/us/en/developer/tools/oneapi/onemkl.html"))
    rule = lambda items: "".join(
        f'<li><a href="{home}">{html.escape(name)}</a> {version} <span>{html.escape(terms)}</span></li>'
        for name, version, terms, home, *_ in items)
    (folder / "credits.html").write_text(f"""<!doctype html><meta charset="utf-8"><title>Rail credits</title>
<style>body{{font:15px/1.6 -apple-system;max-width:680px;margin:48px auto;padding:0 24px;color-scheme:light dark}}
li{{margin:3px 0}}span{{opacity:.6}}</style>
<h1>Credits and licenses</h1>
<p>Rail is made possible by the work of many other people. Thank you.</p>
<h2>Video, sound and history</h2>
<p>Rail runs these as separate programs, unchanged.</p><ul>{rule(TOOLS)}</ul>
<p>FFmpeg here includes x264, LAME and dav1d. It is licensed under the GNU General Public License, version 3 or later.
<b>The exact source of each one is included</b> in the <a href="source/">source</a> folder, with build_media.sh, the script
that built them. You may change and share them under their own terms. The full terms: <a href="ffmpeg/COPYING.GPLv3">FFmpeg</a>,
<a href="x264/COPYING">x264</a>, <a href="lame/COPYING">LAME</a>, <a href="dav1d/COPYING">dav1d</a>, <a href="git/COPYING">Git</a>.</p>
<h2>Speech</h2><ul>{rule(speech)}</ul>
<p>The full terms are in the <a href="speech/">speech</a> and <a href="python/">python</a> folders, and in each package's own
folder in <a href="../lib/{VERSION}/site-packages/">site-packages</a>.</p>
<h2>Sounds and music</h2>
<p>The sound effects that come with Rail are by <a href="https://kenney.nl">Kenney</a> and are public domain (CC0). Rail only
includes a list of music, not the music. Before you publish a video with a track from it, read what its composer asks for in
music/README.md in the Rail folder.</p>
<p>Claude Code is made by Anthropic and Codex by OpenAI. Rail doesn't include them and isn't affiliated with either company.</p>
""")


def minimum_macos(binaries):
    """Read deployment targets, never infer compatibility from the build machine."""
    targets = []
    for path in binaries:
        load = subprocess.check_output(["otool", "-arch", ARCH, "-l", path], text=True)
        match = re.search(r"cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:1|macos|MACOS)\s+minos ([\d.]+)", load)
        if not match:
            match = re.search(r"cmd LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version ([\d.]+)", load)
        if not match:
            raise ValueError(f"No macOS deployment target in {path}")
        targets.append(tuple(map(int, match[1].split("."))))
    return max(targets)


def relocate(root):
    """Rewrite external Mach-O references. Wheel-relative loader paths stay intact."""
    lib = root / "lib"
    copied = {}
    pending = [p for p in root.rglob("*") if p.is_file() and
               (p.parent == root / "bin" or p.suffix in (".so", ".dylib") or p == lib / "Python")]
    binaries = []
    identity = os.environ.get("SIGN_IDENTITY") or "-"
    signing = ["codesign", "--force", "--sign", identity]
    # Intel's math library writes its fastest code while it runs, which Apple blocks unless asked.
    jit = ["--entitlements", SOURCE / "macos/scripts/intel-python.entitlements"] if ARCH == "x86_64" else []
    if identity != "-":
        signing += ["--timestamp", "--options", "runtime"]
    while pending:
        path = pending.pop()
        binaries.append(path)
        path.chmod(0o755)
        # A file for both kinds of Mac keeps only this one's half.
        if len(subprocess.check_output(["lipo", "-archs", path], text=True).split()) > 1:
            subprocess.run(["lipo", path, "-thin", ARCH, "-output", path], check=True)
        changes = []
        lines = subprocess.check_output(["otool", "-arch", ARCH, "-L", path], text=True)
        for i, line in enumerate(lines.splitlines()[1:]):
            if i == 0 and (path.suffix == ".dylib" or path == lib / "Python"):
                changes += ["-id", "@rpath/" + path.name]
                continue
            ref = line.strip().split(" (compatibility")[0]
            if not ref.startswith("/") or ref.startswith(("/usr/lib/", "/System/")):
                continue
            src = Path(ref).resolve(strict=True)
            if src == (PYTHON / "Python").resolve():
                target = lib / "Python"
            else:
                target = lib / src.name
                if target in copied and copied[target] != src:
                    raise ValueError(f"Conflicting libraries for {target}")
                if not target.exists():
                    copied[target] = src
                    shutil.copyfile(src, target)
                    pending.append(target)
            if path == target:
                changes += ["-id", "@rpath/" + path.name]
            else:
                changes += ["-change", ref, "@loader_path/" + os.path.relpath(target, path.parent)]
        if changes:
            subprocess.run(["install_name_tool", *changes, path], check=True, stderr=subprocess.PIPE)
        subprocess.run([*signing, *(jit if path.name == "python3" else []), path], check=True)
    return binaries


def build(root):
    bin_dir = root / "bin"
    bin_dir.mkdir(parents=True)
    stdlib = root / "lib" / VERSION
    shutil.copytree(sysconfig.get_path("stdlib"), stdlib, ignore=shutil.ignore_patterns(
        "site-packages", "test", "tests", "__pycache__", "*.pyc", "*.a", "tkinter", "_tkinter*",
        "idlelib", "ensurepip", "turtledemo", "config-*", "*.pth"))
    credits(root, packages(stdlib / "site-packages"))
    shutil.copyfile(PYTHON / "Python", root / "lib/Python")
    shutil.copyfile(PYTHON / "Resources/Python.app/Contents/MacOS/Python", bin_dir / "python3")
    for exe in ("ffmpeg", "ffprobe", "git"):
        shutil.copyfile(MEDIA / "bin" / exe, bin_dir / exe)
    binaries = relocate(root)
    contents = root.parent.parent
    info = contents / "Info.plist"
    with info.open("rb") as src:
        plist = plistlib.load(src)
    floor = tuple(map(int, plist["LSMinimumSystemVersion"].split(".")))
    actual = minimum_macos([contents / "MacOS" / plist["CFBundleExecutable"], *binaries])
    minimum = ".".join(map(str, max(floor, actual)))
    plist["LSMinimumSystemVersion"] = minimum
    print(f"Standalone build requires macOS {minimum} or later on {ARCH}.")
    with info.open("wb") as dst:
        plistlib.dump(plist, dst)
    model = SOURCE / "models/small"
    dest = root / "small"
    dest.mkdir()
    manifest = json.loads((model / "manifest.json").read_text())
    for row in manifest["files"]:
        name = row["name"]
        if name not in {"model.bin", "tokenizer.json", "vocabulary.txt", "config.json"}:
            raise ValueError("Unexpected speech model file")
        shutil.copyfile(model / name, dest / name)
        with (dest / name).open("rb") as f:
            if hashlib.file_digest(f, "sha256").hexdigest() != row["sha256"]:
                raise ValueError("Invalid model digest")
    shutil.copyfile(model / "manifest.json", dest / "manifest.json")
    env = {"PATH": f"{bin_dir}:/usr/bin:/bin", "HOME": os.environ["HOME"]}
    for args in (["ffprobe", "-version"], ["ffmpeg", "-version"], ["git", "--version"],
                 ["python3", "-Bs", "-c", "import PIL.Image,numpy,faster_whisper; "
                  "faster_whisper.WhisperModel('small',device='cpu',compute_type='int8',local_files_only=True)"]):
        subprocess.run(args, env=env, cwd=root, stdout=subprocess.DEVNULL, check=True)


if __name__ == "__main__":
    build(Path(sys.argv[1]).resolve())
