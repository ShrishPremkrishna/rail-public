#!/usr/bin/env python3
"""RAIL setup: optional packs the user chooses. Installs only the packs you name.

  python3 tools/setup.py                         list packs, sizes, installed or not
  python3 tools/setup.py env speech              install those packs
  python3 tools/setup.py meme-sfx --accept-rights   (only after the user said yes to the rights note)

meme-sfx options: --include-vulgar, --dest DIR (another folder, for tests),
--from DIR (copy already-processed files with the same names instead of downloading).
"""
import argparse, json, re, shutil, subprocess, sys, tempfile, time, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VENV_PY = ROOT / (".venv/Scripts/python.exe" if sys.platform == "win32" else ".venv/bin/python")
CATALOG = ROOT / "sfx/meme/index.json"
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36"
RIGHTS = """These meme sounds are user uploads from myinstants.com, and many are clips of
copyrighted shows, songs and games. Fine for private drafts. Don't use them in
videos you post or monetize unless you have the rights to that sound."""


URL_PREFIX = "https://www.myinstants.com/"
FILE_RE = re.compile(r"[a-z0-9-]+\.mp3")


def catalog(include_vulgar=False):
    sounds = json.loads(CATALOG.read_text())["sounds"]
    return [s for s in sounds if include_vulgar or not s.get("vulgar")]


def unsafe(s):
    """Why a catalog row can't be used as is (a file name that could leave the folder, a foreign url), else None."""
    if not isinstance(s.get("file"), str) or not FILE_RE.fullmatch(s["file"]):
        return f"bad file name {s.get('file')!r}"
    if s.get("url") is not None and not (isinstance(s["url"], str) and s["url"].startswith(URL_PREFIX)):
        return f"url not on {URL_PREFIX}"
    return None


# ---- env -------------------------------------------------------------------
def env_installed():
    if not VENV_PY.exists():
        return "no"
    ok = subprocess.run([str(VENV_PY), "-c", "import PIL, faster_whisper, numpy"], capture_output=True).returncode == 0
    return "yes" if ok else "partly (.venv exists, packages missing)"


def env_install(args):
    req = ROOT / "requirements.txt"
    if not req.exists():
        sys.exit("requirements.txt is missing")
    if not VENV_PY.exists():
        subprocess.run([sys.executable, "-m", "venv", str(ROOT / ".venv")], check=True)
    subprocess.run([str(VENV_PY), "-m", "pip", "install", "-r", str(req)], check=True)


# ---- speech ----------------------------------------------------------------
def speech_installed():
    return "yes" if (ROOT / "models/small/model.bin").exists() else "no"


def speech_install(args):
    if env_installed() != "yes":
        sys.exit("speech needs the env pack first: python3 tools/setup.py env")
    code = "from faster_whisper import download_model; print(download_model('small', output_dir=%r))" % str(ROOT / "models/small")
    subprocess.run([str(VENV_PY), "-c", code], check=True)


# ---- meme-sfx --------------------------------------------------------------
def meme_size():
    mb = sum(s["duration"] for s in catalog()) * 16000 / 1e6  # 128 kb/s MP3
    return f"~{mb:.0f} MB, {len(catalog())} clips"


def meme_installed(dest=None):
    dest = dest or CATALOG.parent
    have = sum((dest / s["file"]).exists() for s in catalog())
    total = len(catalog())
    return "yes" if have == total else ("no" if have == 0 else f"partly ({have}/{total})")


SILENCE = "silenceremove=start_periods=1:start_threshold=-50dB:start_silence=0.02"
# The -12 dB pad keeps clipped uploads (measured above 0 LUFS) inside loudnorm's range.
TRIM = f"{SILENCE},areverse,{SILENCE},areverse,volume=-12dB"


def process(src, out, fmt=None):
    """Trim edge silence, loudness to -16 LUFS / -1.5 dBTP, 44.1 kHz stereo 128k MP3, no tags.
    fmt forces the input format (downloads are read as MP3 only)."""
    out, force = Path(out), ["-f", fmt] if fmt else []
    r = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", *force, "-i", str(src), "-vn", "-af",
                        f"{TRIM},loudnorm=I=-16:TP=-1.5:LRA=20:print_format=json", "-f", "null", "-"],
                       capture_output=True, text=True)
    m = re.search(r"\{[^{}]*\"input_i\"[^{}]*\}", r.stderr)
    if r.returncode or not m:
        raise RuntimeError("not decodable audio")
    meas = json.loads(m.group(0))
    norm = "loudnorm=I=-16:TP=-1.5:LRA=20"
    if meas["input_i"] not in ("-inf", "inf"):
        norm += (f":measured_I={meas['input_i']}:measured_TP={meas['input_tp']}:measured_LRA={meas['input_lra']}"
                 f":measured_thresh={meas['input_thresh']}:offset={meas['target_offset']}:linear=true")
    tmp = out.with_suffix(".part.mp3")
    r = subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *force, "-i", str(src), "-map", "0:a:0",
                        "-af", f"{TRIM},{norm},aresample=44100", "-ac", "2", "-c:a", "libmp3lame", "-b:a", "128k",
                        "-map_metadata", "-1", "-id3v2_version", "0", "-write_id3v1", "0", str(tmp)],
                       capture_output=True, text=True)
    if r.returncode:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("ffmpeg: " + (r.stderr.strip().splitlines() or ["failed"])[-1])
    tmp.replace(out)


def clone(src, dst):
    """APFS clone where the disk supports it, else a plain copy."""
    if subprocess.run(["cp", "-c", str(src), str(dst)], capture_output=True).returncode:
        shutil.copy2(src, dst)


def fetch(url, path):
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Referer": "https://www.myinstants.com/"})
    with urllib.request.urlopen(req, timeout=30) as r:
        path.write_bytes(r.read())


def meme_install(args):
    if not args.accept_rights:
        print(RIGHTS + "\n\nAsk the user. If they agree, rerun with --accept-rights.", file=sys.stderr)
        sys.exit(2)
    if not shutil.which("ffmpeg"):
        sys.exit("meme-sfx needs ffmpeg on PATH")
    dest = Path(args.dest) if args.dest else CATALOG.parent
    dest.mkdir(parents=True, exist_ok=True)
    rows = catalog(args.include_vulgar)
    bad = [(s.get("id"), unsafe(s)) for s in rows if unsafe(s)]
    todo = [s for s in rows if not unsafe(s) and not (dest / s["file"]).exists()]
    no_url = [s["id"] for s in todo if not s.get("url")]
    todo = [s for s in todo if s.get("url") or (args.from_dir and (Path(args.from_dir) / s["file"]).exists())]
    if args.limit:
        todo = todo[:args.limit]
    print(f"{len(todo)} to fetch into {dest}")
    failed = []
    with tempfile.TemporaryDirectory(prefix="rail-meme-") as tmp:
        for n, s in enumerate(todo, 1):
            local = Path(args.from_dir) / s["file"] if args.from_dir else None
            if local and local.exists():
                clone(local, dest / s["file"])
                continue
            raw = Path(tmp) / "raw"
            for attempt in (1, 2):
                try:
                    fetch(s["url"], raw)
                    process(raw, dest / s["file"], "mp3")
                    print(f"[{n}/{len(todo)}] {s['file']}")
                    break
                except Exception as e:
                    if attempt == 2:
                        failed.append((s["id"], str(e)[:80]))
                    time.sleep(2)
            time.sleep(0.5)
    if no_url:
        print(f"\n{len(no_url)} have no download url (added from a compilation), copy them by hand: {', '.join(no_url)}")
    failed = bad + failed
    if failed:
        print(f"\n{len(failed)} failed (rest installed):")
        for i, e in failed:
            print(f"  {i}: {e}")
        sys.exit(1)


# ---- pack table: one entry per pack ------------------------------------------
PACKS = {
    "env": ("Python packages for tools/ (Pillow, faster-whisper, numpy) in .venv. Needed for the tools.",
            lambda: "~200 MB", env_installed, env_install),
    "speech": ("Local Whisper 'small' model in models/small. Needed for word timings and the final word check.",
               lambda: "~460 MB", speech_installed, speech_install),
    "meme-sfx": ("Meme sound effects (vine boom, bruh...) into sfx/meme/ from myinstants.com. Needs --accept-rights.",
                 meme_size, meme_installed, meme_install),
}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("packs", nargs="*", help="packs to install (none: list them)")
    p.add_argument("--accept-rights", action="store_true", help="meme-sfx: the user agreed to the rights note")
    p.add_argument("--include-vulgar", action="store_true", help="meme-sfx: also the clips marked vulgar")
    p.add_argument("--dest", help="meme-sfx: install into this folder instead of sfx/meme/")
    p.add_argument("--from", dest="from_dir", help="meme-sfx: copy processed files from this folder when present")
    p.add_argument("--limit", type=int, help="meme-sfx: fetch at most N clips")
    args = p.parse_args()
    unknown = [x for x in args.packs if x not in PACKS]
    if unknown:
        p.error(f"unknown pack {', '.join(unknown)}; packs: {', '.join(PACKS)}")
    if not args.packs:
        for name, (what, size, installed, _) in PACKS.items():
            print(f"{name:9} {size():22} installed: {installed()}\n          {what}")
        print("\nInstall with: python3 tools/setup.py PACK [PACK ...]")
        return
    for name in args.packs:
        print(f"== {name}")
        PACKS[name][3](args)


if __name__ == "__main__":
    main()
