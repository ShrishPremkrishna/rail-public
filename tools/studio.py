#!/usr/bin/env python3
"""Rail studio: render a project version from its recipe, deterministically and without touching the inputs.

A recipe (PROJECT/versions/VERSION.json) lists layers on one timeline: video ranges cut from any source,
photos, text, captions, music and sound effects. `render` turns it into a quick preview or a full quality
final (RAIL export.md). Read studio.md for the recipe format.

  render PROJECT VERSION [--preview] [--preset source|instagram|tiktok|youtube] [--format mp4|mov] [--output ABSFILE]
  init   PROJECT VERSION [--clip inputs/a.mov ...] [--from OTHER_VERSION] [--canvas source|landscape|square|portrait] [--fit contain|cover]
  edit   PROJECT VERSION --trim START END | --untrim | --move LAYER_ID X Y | --layer ID [--cue N] --text LINE
  check  PROJECT VERSION

PROJECT is the absolute project folder (ROOT/projects/NAME). The last stdout line is an absolute path:
the rendered movie, or the recipe for init and edit. Progress and warnings go to stderr."""
import argparse
import concurrent.futures
import hashlib
import importlib.util
import json
import math
import os
import re
import shutil
import signal
import subprocess as sp
import sys
import tempfile
import threading
import time
from fractions import Fraction
from pathlib import Path

if __package__:
    from . import history, render_store, layout
    from .layout import VIDEO_EXT, IMAGE_EXT, AUDIO_EXT
    from .provenance import validate_voice
else:
    import history, render_store, layout
    from layout import VIDEO_EXT, IMAGE_EXT, AUDIO_EXT
    from provenance import validate_voice

try:
    import fcntl
except ImportError:  # Windows: no stale-work sweep
    fcntl = None

SCHEMA = 1
PRESETS = {"instagram": (1440, 2560, 900), "tiktok": (1080, 1920, 3600), "youtube": (1080, 1920, 180)}
PREVIEW_SIZE = (720, 1280)
CANVASES = {"portrait": Fraction(9, 16), "landscape": Fraction(16, 9), "square": Fraction(1), "source": None}
PREVIEW_MAX_FPS = 30
SR = 48000
FORMATS = {".mp4": "mp4", ".m4v": "mp4", ".mov": "mov"}  # output file types and their containers
LUFS = -14.0
LIMIT = 10 ** (-1.5 / 20)            # limiter ceiling, -1.5 dBFS (export.md)
CACHE_LIMIT = 3 * 1024 ** 3          # preview cache size kept per project
ROOT_DIRS = ("music", "sfx", "library", "projects")
SLUG = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$")
COLOR = re.compile(r"^#[0-9A-Fa-f]{6}$")
BT709 = "setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv"
RGBA_TO_YUVA = f"scale=out_color_matrix=bt709:out_range=tv,format=yuva420p,{BT709}"
CAPTION_Y = 4 / 7    # RAIL tools/captions.py Y: the caption line, 4/7 down (defaults.md)


class RecipeError(Exception):
    pass


class Stopped(BaseException):
    """A stop signal arrived: unwind, running every cleanup on the way out."""
    def __init__(self, signum=signal.SIGTERM):
        super().__init__(signum)
        self.signum = signum


STALE_AGE = 6 * 3600                 # lock-less leftovers older than this are from a crashed older build
_CHILDREN, _CHILD_LOCK, _STOP = set(), threading.RLock(), threading.Event()


def kill_children():
    with _CHILD_LOCK:
        for child in list(_CHILDREN):
            try:
                child.kill()
            except OSError:
                pass


def on_signal(signum, frame):
    for sig in STOP_SIGNALS:  # a second signal must not interrupt the cleanup
        signal.signal(sig, signal.SIG_IGN)
    _STOP.set()
    kill_children()
    raise Stopped(signum)


STOP_SIGNALS = [getattr(signal, n) for n in ("SIGTERM", "SIGINT", "SIGHUP") if hasattr(signal, n)]


def log(msg):
    print(f"studio: {msg}", file=sys.stderr, flush=True)


# ---------------------------------------------------------------- recipe format

INF = math.inf
NUM, STR, BOOL, PATH, COLOR_T, FIT, CUES = "number", "string", "boolean", "path", "color", "fit", "cues"
REQ = object()
COMMON = {"id": (STR, REQ), "type": (STR, REQ), "start": (NUM, REQ, 0, INF), "end": (NUM, REQ, 0, INF),
          "x": (NUM, REQ, 0, 1), "y": (NUM, REQ, 0, 1), "label": (STR, None), "note": (STR, None)}
_BOX = {"fit": (FIT, "cover"), "zoom": (NUM, 1.0, 1, 3), "fx": (NUM, 0.5, 0, 1), "fy": (NUM, 0.5, 0, 1)}
_AUDIO = {"src": (PATH, REQ), "in": (NUM, 0.0, 0, INF), "duck": (BOOL, True), "fade_in": (NUM, 0.0, 0, 60),
          "fade_out": (NUM, 0.0, 0, 60), "loop": (BOOL, False)}
TYPES = {
    "video": {"src": (PATH, REQ), "in": (NUM, 0.0, 0, INF), "speed": (NUM, 1.0, 0.5, 4), "w": (NUM, 1.0, 0.01, 4),
              "h": (NUM, 1.0, 0.01, 4), **_BOX, "gain": (NUM, 0.0, -60, 24), "mute": (BOOL, False),
              "voice": (PATH, None), "transcript": (PATH, None), "captions": (BOOL, True)},
    "image": {"src": (PATH, REQ), "w": (NUM, 0.8, 0.01, 4), "h": (NUM, 0.5, 0.01, 4), **_BOX, "fit": (FIT, "contain")},
    "text": {"text": (STR, REQ), "size": (NUM, 0.058, 0.01, 0.3), "color": (COLOR_T, "#FFFFFF")},
    "captions": {"cues": (CUES, None), "size": (NUM, 0.058, 0.01, 0.3), "color": (COLOR_T, "#FFFFFF"),
                 "max_words": (NUM, 3, 1, 8), "hide_under_images": (BOOL, True)},
    "music": {**_AUDIO, "gain": (NUM, -16.0, -60, 24)},
    "sfx": {**_AUDIO, "gain": (NUM, -6.0, -60, 24)},
}
VISUAL = {"video", "image", "text", "captions"}


def _value(where, key, raw, spec):
    kind = spec[0]
    if kind == NUM:
        if isinstance(raw, bool) or not isinstance(raw, (int, float)) or not math.isfinite(raw):
            raise RecipeError(f"{where}: {key} must be a number, got {raw!r}")
        lo, hi = spec[2], spec[3]
        if not lo <= raw <= hi:
            raise RecipeError(f"{where}: {key} must be between {lo} and {hi}, got {raw}")
        return float(raw)
    if kind == BOOL:
        if not isinstance(raw, bool):
            raise RecipeError(f"{where}: {key} must be true or false, got {raw!r}")
        return raw
    if kind in (STR, PATH):
        if not isinstance(raw, str) or not raw.strip() or "\x00" in raw:
            raise RecipeError(f"{where}: {key} must be a non-empty string")
        return raw
    if kind == COLOR_T:
        if not isinstance(raw, str) or not COLOR.match(raw):
            raise RecipeError(f"{where}: {key} must look like \"#RRGGBB\", got {raw!r}")
        return raw.upper()
    if kind == FIT:
        if raw not in ("cover", "contain"):
            raise RecipeError(f"{where}: fit must be \"cover\" or \"contain\", got {raw!r}")
        return raw
    if kind == CUES:
        if not isinstance(raw, list):
            raise RecipeError(f"{where}: cues must be a list of {{start, end, text}}")
        out = []
        for i, c in enumerate(raw):
            w = f"{where}: cues[{i}]"
            if not isinstance(c, dict) or set(c) - {"start", "end", "text"} or not {"start", "end", "text"} <= set(c):
                raise RecipeError(f"{w} must have exactly start, end and text")
            s, e = _value(w, "start", c["start"], (NUM, REQ, 0, INF)), _value(w, "end", c["end"], (NUM, REQ, 0, INF))
            if e <= s:
                raise RecipeError(f"{w}: end must be after start")
            out.append({"start": s, "end": e, "text": _value(w, "text", c["text"], (STR, REQ)).strip()})
        return out
    raise AssertionError(kind)


def normalize(recipe):
    """Check a recipe's structure and fill defaults. Returns (layers, trim, fps); raises RecipeError."""
    if not isinstance(recipe, dict):
        raise RecipeError("the recipe must be a JSON object")
    extra = set(recipe) - {"schema", "trim", "fps", "layers", "note", "canvas"}
    if extra:
        raise RecipeError(f"unknown top-level key(s) {sorted(extra)}; allowed: schema, trim, fps, layers, note, canvas")
    if "canvas" in recipe and (not isinstance(recipe["canvas"], str) or recipe["canvas"] not in CANVASES):
        raise RecipeError(f"canvas must be one of {sorted(CANVASES)}")
    if recipe.get("schema", SCHEMA) != SCHEMA:
        raise RecipeError(f"schema {recipe.get('schema')!r} is not supported (this studio reads schema {SCHEMA})")
    layers = recipe.get("layers")
    if not isinstance(layers, list):
        raise RecipeError("\"layers\" must be a list")
    fps = recipe.get("fps")
    if fps is not None:
        fps = _value("recipe", "fps", fps, (NUM, REQ, 1, 120))
    out, seen = [], set()
    for i, raw in enumerate(layers):
        where = f"layers[{i}]"
        if not isinstance(raw, dict):
            raise RecipeError(f"{where} must be an object")
        if isinstance(raw.get("id"), str):
            where = f"layer {raw['id']!r}"
        kind = raw.get("type")
        if kind not in TYPES:
            raise RecipeError(f"{where}: type must be one of {sorted(TYPES)}, got {kind!r}")
        spec = {**COMMON, **TYPES[kind]}
        unknown = set(raw) - set(spec)
        if unknown:
            raise RecipeError(f"{where}: unknown key(s) {sorted(unknown)} for a {kind} layer; allowed: {sorted(spec)}")
        layer = {}
        for key, sp_ in spec.items():
            if key in raw and raw[key] is not None:
                layer[key] = _value(where, key, raw[key], sp_)
            elif sp_[1] is REQ:
                raise RecipeError(f"{where}: missing {key}")
            elif sp_[1] is not None:
                layer[key] = sp_[1]
        if kind == "video" and "canvas" in recipe and raw.get("fit") is None:
            layer["fit"] = "contain"
        if not SLUG.match(layer["id"]):
            raise RecipeError(f"{where}: id must be 1-64 letters, digits, - or _")
        if layer["id"] in seen:
            raise RecipeError(f"{where}: id is used twice")
        seen.add(layer["id"])
        if layer["end"] <= layer["start"]:
            raise RecipeError(f"{where}: end ({layer['end']}) must be after start ({layer['start']})")
        if kind == "captions":
            layer["max_words"] = int(layer["max_words"])
        out.append(layer)
    if not out:
        raise RecipeError("the recipe has no layers")
    if recipe.get("canvas") == "source" and not any(l["type"] in ("video", "image") for l in out):
        raise RecipeError("canvas source needs a video or image. Choose landscape, square or portrait.")
    total = max(l["end"] for l in out)
    trim = recipe.get("trim")
    if trim is not None:
        if not (isinstance(trim, list) and len(trim) == 2):
            raise RecipeError("trim must be [start, end] in seconds")
        a = _value("trim", "start", trim[0], (NUM, REQ, 0, INF))
        b = _value("trim", "end", trim[1], (NUM, REQ, 0, INF))
        if b <= a or a >= total:
            raise RecipeError(f"trim [{a}, {b}] must have start < end and start before the timeline ends ({total:.3f} s)")
        trim = (a, min(b, total))
    return out, trim, fps


# ---------------------------------------------------------------- project paths and media

class Project:
    def __init__(self, folder):
        p = Path(folder)
        if not p.is_absolute():
            raise RecipeError(f"PROJECT_FOLDER must be an absolute path, got {folder}")
        if not p.is_dir():
            raise RecipeError(f"no project folder at {p}")
        self.dir = p.resolve()
        self.root = self.dir.parent.parent
        self._probe = {}

    def recipe_path(self, version):
        if not SLUG.match(version or ""):
            raise RecipeError(f"VERSION must be a short slug like v1 (letters, digits, - and _), got {version!r}")
        return self.inside("versions", f"{version}.json")

    def inside(self, *parts):
        """A path in the project folder whose real location stays inside it: refuses work/, renders/ or
        versions/ (or the file itself) being a symlink that leads elsewhere."""
        path = self.dir.joinpath(*parts)
        probe = path
        while not probe.exists() and not probe.is_symlink() and probe != self.dir:
            probe = probe.parent
        real = probe.resolve()
        if real != self.dir and self.dir not in real.parents:
            raise RecipeError(f"{path.relative_to(self.dir)} leads outside the project (through a link); "
                              f"remove the link")
        return path

    def mkdir(self, *parts):
        path = self.inside(*parts)
        path.mkdir(parents=True, exist_ok=True)
        return self.inside(*parts)

    def resolve(self, rel, where="path"):
        """A recipe path to an existing file inside the project, or inside the RAIL root's media folders."""
        if Path(rel).is_absolute() or rel.startswith("~") or "\\" in rel or ".." in Path(rel).parts:
            raise RecipeError(f"{where}: {rel!r} must be relative to the project, without '..'")
        cands = [(self.dir / rel, self.dir)]
        if Path(rel).parts and Path(rel).parts[0] in ROOT_DIRS:
            cands.append((self.root / rel, self.root))
        for cand, base in cands:
            if cand.is_file():
                real = cand.resolve()
                if not (real == base or base in real.parents or self.root in real.parents):
                    raise RecipeError(f"{where}: {rel!r} links outside the project")
                return real
        raise RecipeError(f"{where}: no file at {rel!r} (looked in the project" +
                          (" and the RAIL root)" if len(cands) > 1 else ")"))

    def probe(self, path):
        path = Path(path)
        if path in self._probe:
            return self._probe[path]
        # In a tiled HEIC the first stream describes one tile. The grid has the picture dimensions.
        groups = ["-show_stream_groups"] if path.suffix.lower() in (".heic", ".heif") else []
        r = sp.run(["ffprobe", "-v", "error", *groups, "-show_entries",
                    "stream=index,codec_type,codec_name,width,height,sample_aspect_ratio,r_frame_rate,avg_frame_rate,color_transfer,"
                    "duration:stream_side_data=rotation:format=duration", "-of", "json", str(path)],
                   capture_output=True, text=True)
        if r.returncode:
            raise RecipeError(f"ffprobe can't read {path.name}: {r.stderr.strip()[-300:]}")
        data = json.loads(r.stdout or "{}")
        streams = data.get("streams", [])
        v = next((s for s in streams if s.get("codec_type") == "video"), None)
        a = next((s for s in streams if s.get("codec_type") == "audio"), None)

        def num(x):
            try:
                return float(x)
            except (TypeError, ValueError):
                return None

        dur = num(data.get("format", {}).get("duration"))
        vdur = num((v or {}).get("duration"))
        if vdur and media_kind(path) == "video":  # the picture's own length, when the container runs longer
            dur = vdur if dur is None else min(dur, vdur)
        fps = None
        if v:
            for key in ("r_frame_rate", "avg_frame_rate"):
                try:
                    f = Fraction(v.get(key) or "0/0")
                except (ValueError, ZeroDivisionError):
                    continue
                if 1 <= f <= 240:
                    fps = f
                    break
        rot = 0
        for sd in (v or {}).get("side_data_list", []) or []:
            if "rotation" in sd:
                rot = int(sd["rotation"])
        w, h = (v.get("width"), v.get("height")) if v else (None, None)
        for group in data.get("stream_groups", []):
            if group.get("type") == "Tile Grid" and group.get("components"):
                grid = group["components"][0]
                w, h = grid.get("width", w), grid.get("height", h)
                break
        try:
            sar = Fraction(((v or {}).get("sample_aspect_ratio") or "1:1").replace(":", "/")) or Fraction(1)
        except (ValueError, ZeroDivisionError):
            sar = Fraction(1)
        if rot % 180 and w and h:
            w, h, sar = h, w, 1 / sar
        info = {"duration": dur, "video": v is not None, "audio": a is not None, "fps": fps, "width": w, "height": h,
                "aspect": w * sar / h if w and h else None, "rotation": rot, "transfer": (v or {}).get("color_transfer")}
        self._probe[path] = info
        return info


def media_kind(path):
    ext = Path(path).suffix.lower()
    return "image" if ext in IMAGE_EXT else "audio" if ext in AUDIO_EXT else "video"


def check_color(info, src):
    if info["transfer"] == "smpte2084":
        raise RecipeError(f"{src}: PQ HDR needs tone mapping before rendering. Export an SDR BT.709 copy "
                          "in a color-managed editor, add it as a new clip and use that copy in this version.")


def sources(project, layers, check_ranges=True):
    """Resolve and probe every file a layer uses. Fills layer["_src"], ["_voice"], ["_transcript"]."""
    # Resolve the full cut before the first probe. A disconnected drive may
    # account for many broken references, including separate voice files.
    errors = {}
    for layer in layers:
        for key in ("src", "voice", "transcript"):
            if layer.get(key):
                where = f"layer {layer['id']!r}" + ("" if key == "src" else " " + key)
                try:
                    layer["_" + key] = project.resolve(layer[key], where)
                except RecipeError as error:
                    errors.setdefault(layer[key], str(error))
    if errors:
        raise RecipeError("\n".join(errors.values()) +
                          "\nCheck the files with rail inventory or restore a missing input with rail relink.")
    checked_voice = set()
    for l in layers:
        where = f"layer {l['id']!r}"
        if "src" not in l:
            continue
        info = project.probe(l["_src"])
        if l["type"] in ("video", "image"):
            check_color(info, l["src"])
        if l["type"] == "video":
            if not info["video"]:
                raise RecipeError(f"{where}: {l['src']} has no picture")
            used = l["in"] + (l["end"] - l["start"]) * l["speed"]
            dur = info["duration"]
            if check_ranges and dur is not None and used > dur + 0.05:
                raise RecipeError(f"{where}: needs {l['src']} up to {used:.3f} s but it is {dur:.3f} s long "
                                  f"(shorten end, lower in or speed)")
            if l.get("voice"):
                try:
                    pair = (l["_src"], l["_voice"])
                    if pair not in checked_voice:
                        validate_voice(*pair)
                        checked_voice.add(pair)
                except (ValueError, OSError) as error:
                    raise RecipeError(f"{where}: {error}") from error
            else:
                l["_voice"] = None
            if not l.get("transcript"):
                src = l["_src"]
                guess = (src.parent.parent / layout.transcript_for(src)) if src.parent.name in (
                    *layout.SOURCES, "broll") else None
                if guess and not guess.resolve().is_relative_to(project.root):
                    raise RecipeError(f"{where}: transcript leads outside the workspace")
                l["_default_transcript"] = guess
                l["_transcript"] = guess if guess and guess.is_file() else None
        elif l["type"] == "image":
            if not info["video"]:
                raise RecipeError(f"{where}: {l['src']} is not a picture")
        else:  # music, sfx
            if not info["audio"]:
                raise RecipeError(f"{where}: {l['src']} has no sound")
            if check_ranges and not l["loop"] and info["duration"] is not None and l["in"] >= info["duration"]:
                raise RecipeError(f"{where}: in ({l['in']}) is past the end of {l['src']} ({info['duration']:.3f} s)")


# ---------------------------------------------------------------- recipe files

def load_recipe(path, data=None):
    try:
        return json.loads(path.read_bytes() if data is None else data)
    except FileNotFoundError:
        raise RecipeError(f"no recipe at {path}; run init first")
    except json.JSONDecodeError as e:
        raise RecipeError(f"{path.name} is not valid JSON: {e}")


def write_recipe(path, recipe):
    normalize(recipe)  # never write a recipe the renderer would refuse
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    try:
        tmp.write_text(json.dumps(recipe, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def default_sources(project):
    """Recorded takes, then additions from disk. Missing recorded takes must stay visible."""
    folder = project.dir
    rows = layout.media(folder, layout.manifest(folder))["clips"]
    clips = [row["file"] for row in rows if Path(row["file"]).suffix.lower() in VIDEO_EXT]
    if clips:
        return clips
    if not any((folder / "versions").glob("*.json")):
        finished = [name for directory in ("renders", "exports", "versions")
                    for name in layout.files(folder, directory, VIDEO_EXT)]
        if finished:
            return [max(finished, key=lambda name: ((folder / name).stat().st_mtime_ns, name))]
        if (folder / "samples/sample.mp4").is_file():
            return ["samples/sample.mp4"]
    return []


def build_init(project, clips=None, *, fit=None):
    # Existing transcripts and cleaned tracks are evidence, never implicit edit decisions.
    clips = clips or default_sources(project)
    if not clips:
        raise RecipeError("the project has no clips, renders or sample to start a recipe from")
    layers, t = [], 0.0
    for i, rel in enumerate(clips, 1):
        if Path(rel).suffix.lower() not in VIDEO_EXT:
            raise RecipeError(f"--clip {rel}: init takes video files")
        path = project.resolve(rel, f"--clip {rel}")
        info = project.probe(path)
        if not info["video"] or not info["duration"]:
            raise RecipeError(f"--clip {rel}: no picture or unknown length")
        rel = path.relative_to(project.dir).as_posix() if project.dir in path.parents else rel
        dur = round(info["duration"], 3)
        layer = {"id": f"v{i}", "type": "video", "src": rel, "in": 0, "start": round(t, 3), "end": round(t + dur, 3),
                 "x": 0.5, "y": 0.5}
        if fit:
            layer["fit"] = fit
        if Path(rel).parent.as_posix() in layout.FINISHED:
            layer["captions"] = False
        layers.append(layer)
        t += dur
    return {"schema": SCHEMA, "layers": layers, "canvas": "source"}


def ensure_recipe(project, version):
    path = project.recipe_path(version)
    if not path.exists():
        write_recipe(path, build_init(project))
        log(f"made a recipe from the project's media: {path}")
    return path


# ---------------------------------------------------------------- captions and text: RAIL tools/captions.py

def need_pillow():
    try:
        import PIL  # noqa: F401
        return
    except ImportError:
        pass
    if not os.environ.get("RAIL_STUDIO_REEXEC"):
        here = Path(__file__).resolve().parent
        for base in (here.parent, here.parent.parent, Path.cwd()):
            for py in (base / ".venv" / "bin" / "python", base / ".venv" / "Scripts" / "python.exe"):
                if py.is_file():
                    os.environ["RAIL_STUDIO_REEXEC"] = "1"
                    os.execv(str(py), [str(py), str(Path(__file__).resolve()), *sys.argv[1:]])
    raise RecipeError("text and captions need Pillow: run python3 tools/setup.py env (or use the RAIL .venv)")


_RAIL = None
RAIL_NEEDS = ("group", "render", "build", "hide", "load", "load_font", "HLG_TO_SDR", "SIZE", "Y")


def rail_captions_path():
    """Where RAIL's own captions.py is: next to this file in the app (tools/), else RAIL_SOURCE (a RAIL
    folder or the file itself)."""
    cands = [Path(__file__).resolve().parent / "captions.py"]
    if os.environ.get("RAIL_SOURCE"):
        src = Path(os.environ["RAIL_SOURCE"]).expanduser()
        cands.append(src if src.suffix == ".py" else src / "tools" / "captions.py")
    return next((c for c in cands if c.is_file()), None)


def rail():
    """RAIL's tools/captions.py, loaded once from its own file under a private name (nothing is added to
    sys.path, so no other module can be picked up by accident). Studio uses its caption grouping, drawing,
    overlay builder and HDR chain rather than copies of them."""
    global _RAIL
    if _RAIL is None:
        path = rail_captions_path()
        if path is None:
            raise RecipeError("captions, text and HDR footage need RAIL's tools/captions.py next to studio.py "
                              "(or set RAIL_SOURCE to the RAIL folder)")
        spec = importlib.util.spec_from_file_location("rail_captions", path)
        mod = importlib.util.module_from_spec(spec)
        try:
            spec.loader.exec_module(mod)
        except Exception as e:
            raise RecipeError(f"can't load RAIL captions from {path}: {e}")
        missing = [n for n in RAIL_NEEDS if not hasattr(mod, n)]
        if missing:
            raise RecipeError(f"{path} is not RAIL's captions.py (no {', '.join(missing)})")
        _RAIL = mod
    return _RAIL


def hlg_chain():
    return rail().HLG_TO_SDR + ",scale=out_color_matrix=bt709:out_range=tv"


_FONTS = {}


def font(px):
    if px not in _FONTS:
        try:
            _FONTS[px] = rail().load_font(None, px)
        except SystemExit as e:  # RAIL exits when no bold sans font is installed
            raise RecipeError(str(e))
    return _FONTS[px]


def recolor(img, color):
    """RAIL draws captions white over a dark shadow and edge; scaling the channels turns the white into
    `color` and keeps every edge pixel's blend, the same as drawing in that colour."""
    if color.upper() == "#FFFFFF":
        return img
    from PIL import Image
    rgb = [int(color[i:i + 2], 16) for i in (1, 3, 5)]
    bands = img.split()
    return Image.merge("RGBA", [bands[i].point(lambda v, k=rgb[i]: v * k // 255) for i in range(3)] + [bands[3]])


def text_rows(img):
    """Top and bottom rows of what was drawn (text, edge and shadow)."""
    box = img.getchannel("A").getbbox()
    return (box[1], box[3]) if box else None


def draw_text(text, canvas_w, canvas_h, size, color):
    """A text layer: RAIL's caption look (tools/captions.py render), canvas wide, cropped to the drawn
    rows. Each line of `text` ("\n") is its own RAIL line, stacked."""
    from PIL import Image
    r, fnt = rail(), font(max(8, round(size * canvas_w)))
    rows = []
    for line in text.split("\n"):
        img = r.render(line or " ", canvas_w, canvas_h, fnt, 0.5)
        span = text_rows(img)
        if span:
            rows.append(img.crop((0, span[0], canvas_w, span[1])))
    if not rows:
        return Image.new("RGBA", (canvas_w, 2), (0, 0, 0, 0))
    gap = round(fnt.size * 0.2)
    out = Image.new("RGBA", (canvas_w, sum(i.height for i in rows) + gap * (len(rows) - 1)), (0, 0, 0, 0))
    y = 0
    for i in rows:
        out.alpha_composite(i, (0, y))
        y += i.height + gap
    return recolor(out, color)


def caption_band(texts, canvas_w, canvas_h, size):
    """Height of a band, centred on the caption line, that holds every cue as RAIL draws it."""
    r, fnt = rail(), font(max(8, round(size * canvas_w)))
    half = 0
    for text in set(texts):
        span = text_rows(r.render(text, canvas_w, canvas_h, fnt, 0.5))
        if span:
            half = max(half, canvas_h / 2 - span[0], span[1] - canvas_h / 2)
    return min(canvas_h, even(2 * half + 2 * round(fnt.size * 0.2)))


def load_words(path):
    """A transcript through RAIL's loader: (items, True) for tools/words.py words, (cues, False) for a cue list."""
    try:
        return rail().load(path)
    except RecipeError:
        raise
    except (OSError, ValueError) as e:
        raise RecipeError(f"can't read transcript {Path(path).name}: {e}")
    except (KeyError, TypeError, AttributeError):
        raise RecipeError(f"transcript {Path(path).name} is not a tools/words.py JSON or a cue list")


def caption_cues(layer, layers):
    """A captions layer's cues on the untrimmed clock: its own, or its video layers' transcript words mapped
    through each layer's in-point and speed (then grouped by RAIL), so a reordered cut keeps its captions."""
    r = rail()
    if layer.get("cues") is not None:
        cues = [dict(c) for c in layer["cues"]]
    else:
        words, ready = [], []
        for v in layers:
            if v["type"] != "video" or not v["captions"] or not v.get("_transcript"):
                continue
            a, s = v["in"], v["speed"]
            b = a + (v["end"] - v["start"]) * s
            if __package__:
                from . import words as speech
            else:
                import words as speech
            if v.get("_src") and speech.stale_timing(v["_src"], v["_transcript"]):
                raise RecipeError(f"Source changed for {v['src']}. Review its transcript before using automatic captions.")
            items, is_words = load_words(v["_transcript"])
            for w in items:
                if a <= (w["start"] + w["end"]) / 2 < b:
                    (words if is_words else ready).append({
                        "text": w["text"], "start": max(v["start"], v["start"] + (w["start"] - a) / s),
                        "end": min(v["end"], v["start"] + (w["end"] - a) / s)})
        words.sort(key=lambda w: w["start"])
        cues = sorted((r.group(words, layer["max_words"]) if words else []) + ready, key=lambda c: c["start"])
    cues = [{**c, "start": max(c["start"], layer["start"]), "end": min(c["end"], layer["end"])} for c in cues]
    cues = [c for c in cues if c["end"] - c["start"] > 1e-6]
    if layer["hide_under_images"]:
        cues = r.hide(cues, [(l["start"], l["end"]) for l in layers if l["type"] == "image"])
    return cues


# ---------------------------------------------------------------- render plan

def run(cmd, what, check=True):
    """Run a child process that a stop signal kills at once."""
    with _CHILD_LOCK:
        if _STOP.is_set():
            raise Stopped()
        child = sp.Popen(cmd, stdin=sp.DEVNULL, stdout=sp.PIPE, stderr=sp.PIPE, text=True)
        _CHILDREN.add(child)
    try:
        out, err = child.communicate()
    except BaseException:
        child.kill()
        child.wait()
        raise
    finally:
        with _CHILD_LOCK:
            _CHILDREN.discard(child)
    if _STOP.is_set():
        raise Stopped()
    if check and child.returncode:
        tail = "\n".join(err.strip().splitlines()[-12:])
        raise RuntimeError(f"ffmpeg failed {what}:\n{tail}")
    return sp.CompletedProcess(cmd, child.returncode, out, err)


def digest(*parts):
    return hashlib.sha256(json.dumps(parts, sort_keys=True, default=str).encode()).hexdigest()[:24]


def file_id(path):
    st = Path(path).stat()
    return [str(path), st.st_size, st.st_mtime_ns]


def even(v):
    return max(2, int(round(v / 2)) * 2)


def num(f):
    """A Fraction or float as an ffmpeg expression."""
    if isinstance(f, Fraction):
        return str(f.numerator) if f.denominator == 1 else f"{f.numerator}/{f.denominator}"
    return f"{f:.6f}".rstrip("0").rstrip(".") or "0"


def pick_fps(project, layers, fixed):
    if fixed:
        f = Fraction(fixed).limit_denominator(1001)
    else:
        weight = {}
        for l in layers:
            if l["type"] == "video":
                f = project.probe(l["_src"])["fps"]
                if f:
                    weight[f] = weight.get(f, 0) + l["end"] - l["start"]
        f = max(weight, key=weight.get) if weight else Fraction(30)
    return min(max(f, Fraction(30)), Fraction(60))  # Instagram's floor is 30; never above 60 (export.md)


def fit_size(aspect, w, h):
    """Square-pixel size fitting a display aspect into an even-sized box."""
    if not aspect or aspect <= 0:
        raise RecipeError("Could not determine the picture's display aspect")
    return even(min(w, h * aspect)), even(min(h, w / aspect))


def canvas_size(aspect, short_side):
    # Keep each orientation inside the same HD envelope, including unusual source ratios.
    long_side = even(short_side * 16 / 9)
    bounds = (long_side, short_side) if aspect >= 1 else (short_side, long_side)
    return fit_size(aspect, *bounds)


def canvas_aspect(project, layers, canvas):
    if canvas != "source":
        return CANVASES[canvas or "portrait"]
    first = next(l for l in layers if l["type"] in ("video", "image"))
    aspect = project.probe(first["_src"])["aspect"]
    if not aspect or aspect <= 0:
        raise RecipeError(f"Could not determine the display aspect for {first['src']}")
    return aspect


def geometry(l, bw, bh, *, to_bt709=False):
    """Crop and scale a source into a bw x bh box: `cover` fills it (zoom punches in around fx, fy),
    `contain` already has a fitted box. The crop is taken from the original before scaling."""
    z, fx, fy = num(l["zoom"]), num(l["fx"]), num(l["fy"])
    # Convert as we scale. Tagging unconverted SDR as BT.709 changes the decoded colors.
    matrix = ":out_color_matrix=bt709:out_range=tv" if to_bt709 else ""
    scale = f"scale={bw}:{bh}:flags=lanczos{matrix},setsar=1"
    if l["fit"] == "cover":
        a = num(Fraction(bw, bh))
        return (f"crop=w='floor(min(iw,ih*{a})/{z}/2)*2':h='floor(min(iw,ih*{a})/{z}/({a})/2)*2'"
                f":x='(iw-ow)*{fx}':y='(ih-oh)*{fy}',{scale}")
    crop = "" if l["zoom"] == 1 else f"crop=w='floor(iw/{z}/2)*2':h='floor(ih/{z}/2)*2':x='(iw-ow)*{fx}':y='(ih-oh)*{fy}',"
    return crop + scale


def movie_path(project, version):
    path = Path(version)
    if (path.parent.as_posix() not in (*layout.SOURCES, *layout.FINISHED, "broll")
            or path.suffix.lower() not in layout.VIDEO_EXT or path.name.startswith(".")
            or version != path.as_posix() or "\\" in version):
        raise RecipeError("Choose a project movie such as versions/opening.mp4")
    movie = project.inside(version)
    if movie.resolve() != movie or not movie.is_file():
        raise RecipeError(f"Missing or linked movie: {version}")
    return movie


def file_name(text):
    return re.sub(r"[^A-Za-z0-9_-]+", "-", text).strip("-_")[:64]


def movie_name(movie):
    return file_name(movie.stem) or "movie"


def unused_export(project, name, preset, fmt):
    """An export leaves the project, so its name starts with the title people know the project by."""
    folder = project.dir.name
    title = file_name(str(layout.manifest(project.dir).get("displayName") or folder)) or folder
    known = name.lower().startswith((title.lower(), folder.lower()))
    base = f"{name if known else f'{title}-{name}'}-{preset}"
    index = 1
    while True:
        target = project.inside("renders", f"{base if index == 1 else f'{base}-{index}'}.{fmt}")
        if not target.exists():
            return target
        index += 1


def recipe_behind(project, movie):
    """The recipe to render at full quality when a movie is its untouched preview, else None."""
    record = render_store.preview_receipt(project, movie)
    if not record:
        return None
    recipe = project.recipe_path(record["version"])
    if recipe.is_file() and hashlib.sha256(recipe.read_bytes()).hexdigest() == record["receipt"]["recipe"]:
        return record["version"], record["receipt"]["revision"]
    log(f"warning: the recipe behind {movie.name} changed, so this exports the movie as it is")
    return None


def copy_export(project, movie, preset, fmt):
    """The original is already finished. Copying it is instant and loses nothing."""
    out = unused_export(project, movie_name(movie), preset, fmt)
    project.mkdir("renders")
    part = out.with_name(f".{out.name}.{os.getpid()}.part")
    try:
        shutil.copyfile(movie, part)
        os.link(part, out)
    finally:
        part.unlink(missing_ok=True)
    return out


class Render:
    def __init__(self, project, version, preview, preset, fmt, output, expected=None, no_clobber=False,
                 unique_export=False, finish=False):
        self.p, self.version, self.preview, self.finish = project, version, preview, finish
        self.no_clobber = no_clobber
        # A finished movie is already a version. Render the equivalent single
        # layer in memory so repeated exports never manufacture extra edits.
        self.source_file = None
        if unique_export and "/" in version:
            movie = movie_path(project, version)
            self.source_file = version
            self.version = movie_name(movie)
            before = render_store.stamp(movie)
            recipe = build_init(project, [version])
            self.recipe_path = None
            self.movie_recipe = data = json.dumps(recipe, sort_keys=True).encode()
        else:
            with render_store.project_lock(project.dir):
                if unique_export or expected:
                    self.recipe_path = project.recipe_path(version)
                    if not self.recipe_path.is_file():
                        raise RecipeError(f"No recipe named {version}. For a movie, use its path, e.g. versions/{version}.mp4")
                else:
                    self.recipe_path = ensure_recipe(project, version)
                data = self.recipe_path.read_bytes()
            recipe = load_recipe(self.recipe_path, data)
        self.layers, trim, fixed = normalize(recipe)
        self.preset = preset or ("source" if "canvas" in recipe else "instagram")
        if self.preset == "source" and "canvas" not in recipe:
            raise RecipeError("Set canvas in the recipe before exporting with --preset source.")
        sources(project, self.layers)
        self.snapshot = render_store.fingerprint(data, project, self.layers)
        revision = self.snapshot["revision"]
        if self.source_file:
            if self.snapshot["inputs"].get(version) != before:
                raise RecipeError(f"{version} changed while opening. Refresh before exporting.")
            revision = f"file-{before['size']}-{before['mtime']}"
        if expected and revision != expected:
            raise RecipeError(f"{version} changed. Refresh and review its preview before exporting.")
        if any(l["type"] in ("text", "captions") for l in self.layers):
            need_pillow()
        aspect = canvas_aspect(project, self.layers, recipe.get("canvas"))
        self.max_len, self.delivery = INF, None
        if preview:
            self.W, self.H = canvas_size(aspect, PREVIEW_SIZE[0])
        elif self.preset == "source":
            self.W, self.H = canvas_size(aspect, 1080)
        else:
            width, height, self.max_len = PRESETS[self.preset]
            self.W, self.H = fit_size(aspect, width, height)
            if (self.W, self.H) != (width, height):
                self.delivery = (width, height)
        fps = pick_fps(project, self.layers, fixed)
        self.F = min(fps, Fraction(PREVIEW_MAX_FPS)) if preview else fps
        self.t0, self.t1 = trim or (0.0, max(l["end"] for l in self.layers))
        self.N = self.frame(self.t1)
        if self.N < 1:
            raise RecipeError("the trimmed timeline is shorter than one frame")
        self.dur = self.N / self.F
        self.fmt = fmt
        if unique_export and not output:
            output = str(unused_export(project, self.version, self.preset, fmt or "mp4"))
        self.out = self.output_path(output)
        self.work = project.mkdir("work", "studio")
        self.cache = project.mkdir("work", "studio", "cache")

    def frame(self, t):
        return max(0, round((Fraction(t).limit_denominator(100000) - Fraction(self.t0).limit_denominator(100000)) * self.F))

    def output_path(self, output):
        d = self.p.dir
        if output:
            out = Path(output)
            if not out.is_absolute():
                raise RecipeError("--output must be an absolute file path")
            if out.suffix.lower() not in FORMATS:
                raise RecipeError("--output must end in .mp4, .m4v or .mov")
        elif self.preview or self.finish:
            # What the creator watches. Re-rendering a recipe updates its own movie and no other.
            out = self.p.inside("versions", f"{self.version}.mp4")
            if out.exists() and not out.is_symlink() and not render_store.preview_receipt(self.p, out):
                raise RecipeError(f"versions/{out.name} is already a different cut. Give this recipe a new name.")
            self.fmt = "mp4"
        else:
            out = self.p.inside("renders", f"{self.version}.{self.fmt or 'mp4'}")
        if out.is_symlink():
            raise RecipeError(f"won't write through the link {out}")
        out = out.parent.resolve() / out.name
        protected = {l[k] for l in self.layers for k in ("_src", "_voice", "_transcript") if l.get(k)}
        if out in protected or (out.exists() and out.resolve() in protected):
            raise RecipeError(f"won't write over {out.name}: this recipe reads it")
        cuts = () if not output and (self.preview or self.finish) else ("versions",)
        for folder in (*layout.SOURCES, "broll", "audio", "transcripts", *cuts):
            if (d / folder).resolve() in out.parents:
                raise RecipeError(f"won't write into the project's {folder}/ folder")
        if not self.fmt:
            self.fmt = FORMATS[out.suffix.lower()]
        return out

    # --- visible windows on the output clock
    def window(self, l):
        a, b = max(l["start"], self.t0), min(l["end"], self.t1)
        fa, fb = self.frame(a), self.frame(b)
        return (fa, fb, a) if fb > fa else None

    def box(self, l):
        box = even(l["w"] * self.W), even(l["h"] * self.H)
        if l["fit"] == "contain":
            return fit_size(self.p.probe(l["_src"])["aspect"], *box)
        return box

    # --- stage 1: one prepared asset per visual layer
    def video_job(self, l, win, tmpdir):
        fa, fb, vis = win
        n = fb - fa
        bw, bh = self.box(l)
        info = self.p.probe(l["_src"])
        src_in = l["in"] + (vis - l["start"]) * l["speed"]
        src_len = n / self.F * l["speed"]
        hdr = info["transfer"] == "arib-std-b67"
        chain = ",".join(filter(None, [
            geometry(l, bw, bh, to_bt709=not hdr), hlg_chain() if hdr else "", f"format=yuv420p,{BT709}",
            f"setpts=(PTS-STARTPTS)/{num(l['speed'])}", f"fps={num(self.F)}",
            f"tpad=stop_mode=clone:stop_duration={num(float(n / self.F) + 1)}"]))
        enc = (["-c:v", "libx264", "-preset", "veryfast", "-crf", "18"] if self.preview else
               ["-c:v", "libx264", "-preset", "ultrafast", "-qp", "0"])
        key = digest("v2", file_id(l["_src"]), round(src_in, 6), round(src_len, 6), n, chain, enc)
        out = (self.cache if self.preview else tmpdir) / f"seg-{key}.mp4"
        cmd = lambda hw: ["ffmpeg", "-nostdin", "-v", "error", "-y", *hw, "-ss", f"{src_in:.6f}",
                          "-t", f"{src_len + 2 / float(self.F):.6f}", "-i", str(l["_src"]), "-map", "0:v:0",
                          "-an", "-sn", "-dn", "-vf", chain, "-frames:v", str(n), *enc, "-g", str(max(1, round(self.F))),
                          "-video_track_timescale", str(self.F.numerator * (1000 if self.F.denominator == 1 else 1)),
                          "-f", "mp4"]
        return out, cmd

    def image_job(self, l, tmpdir):
        bw, bh = self.box(l)
        chain = f"{geometry(l, bw, bh)},format=rgba"
        key = digest("i2", file_id(l["_src"]), chain)
        out = self.cache / f"img-{key}.png"
        src = l["_src"]
        if src.suffix.lower() in (".heic", ".heif") and not out.exists():
            # an iPhone HEIC is a grid of 512 px tiles that FFmpeg joins in a graph of its own, which can't
            # take a filter: decode it whole first. No -map anywhere: FFmpeg's own pick is the full picture
            # (for a JPEG, the photo rather than its thumbnail).
            src = tmpdir / f"heic-{key}.png"
            run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(l["_src"]), "-frames:v", "1", "-update", "1",
                 "-f", "image2", "-c:v", "png", str(src)], f"reading photo {l['src']}")
        cmd = lambda hw: ["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(src),
                          "-frames:v", "1", "-vf", chain, "-update", "1", "-f", "image2", "-c:v", "png"]
        return out, cmd

    def prepare(self, tmpdir):
        jobs, plan = [], []
        for l in self.layers:
            if l["type"] not in VISUAL:
                continue
            win = self.window(l)
            if not win and l["type"] != "captions":
                continue
            if l["type"] == "video":
                out, cmd = self.video_job(l, win, tmpdir)
                jobs.append((out, cmd, l["id"]))
                plan.append({"layer": l, "kind": "video", "file": out, "win": win})
            elif l["type"] == "image":
                out, cmd = self.image_job(l, tmpdir)
                jobs.append((out, cmd, l["id"]))
                plan.append({"layer": l, "kind": "image", "file": out, "win": win})
            elif l["type"] == "text":
                img = draw_text(l["text"], self.W, self.H, l["size"], l["color"])
                out = self.cache / f"txt-{digest('t2', l['text'], self.W, self.H, l['size'], l['color'])}.png"
                if not out.exists():
                    save_png(img, out, tmpdir)
                plan.append({"layer": l, "kind": "text", "file": out, "win": win, "height": img.height})
            else:
                item = self.captions(l, tmpdir)
                if item:
                    plan.append(item)
        todo = [(o, c, i) for o, c, i in jobs if not o.exists()]
        for o, c, i in jobs:
            if o.exists():
                os.utime(o)
        if todo:
            log(f"preparing {len(todo)} piece(s)" + (f" ({len(jobs) - len(todo)} cached)" if len(jobs) > len(todo) else ""))
            workers = max(1, min(4, (os.cpu_count() or 4) // 4))
            pool = concurrent.futures.ThreadPoolExecutor(workers)
            try:
                list(pool.map(lambda j: make(*j, tmpdir), todo))
            finally:  # on a stop or an error, start nothing new and let the killed children end
                pool.shutdown(wait=True, cancel_futures=True)
        return plan

    def captions(self, l, tmpdir):
        cues = caption_cues(l, self.layers)
        frames = []
        for c in sorted(cues, key=lambda c: c["start"]):
            a = max(self.frame(max(c["start"], self.t0)), frames[-1][1] if frames else 0)
            b = min(self.frame(min(c["end"], self.t1)), self.N)
            if b > a and c["text"]:
                frames.append((a, b, c["text"]))
        if not frames:
            return None
        r = rail()
        bh = caption_band(sorted({t for _, _, t in frames}), self.W, self.H, l["size"])
        key = digest("captions", render_store.RENDERER_VERSION, frames, self.W, self.H, bh, l["size"], l["color"], num(self.F))
        folder = self.cache / f"cap-{key}"
        concat = folder / "captions.ffconcat"
        if not concat.exists():
            # RAIL's own overlay builder, on a band centred on the caption line instead of the whole frame
            tmp = Path(tempfile.mkdtemp(prefix="cap-", dir=tmpdir))
            cues = [{"start": float(a / self.F), "end": float(b / self.F), "text": t} for a, b, t in frames]
            r.build(cues, tmp, (self.W, bh), self.F, font(max(8, round(l["size"] * self.W))), 0.5, self.N)
            if l["color"] != "#FFFFFF":
                from PIL import Image
                for png in tmp.glob("c*.png"):
                    with Image.open(png) as im:
                        recolor(im.convert("RGBA"), l["color"]).save(png)
            try:
                os.replace(tmp, folder)
            except OSError:  # another render made it first
                shutil.rmtree(tmp, ignore_errors=True)
        os.utime(folder)
        return {"layer": l, "kind": "captions", "file": concat, "win": (0, self.N, self.t0), "height": bh}

    # --- stage 2
    def runs(self, plan):
        """Join back-to-back video pieces with the same box into one input, so the final pass opens one
        decoder per run instead of one per piece."""
        out = []
        for item in plan:
            l = item["layer"]
            if item["kind"] == "video" and out:
                for prev in reversed(out):
                    pl = prev["layer"]
                    if (prev["kind"] == "video" and prev["win"][1] == item["win"][0]
                            and (pl["x"], pl["y"], self.box(pl), pl["fit"]) == (l["x"], l["y"], self.box(l), l["fit"])):
                        prev["files"].append(item["file"])
                        prev["win"] = (prev["win"][0], item["win"][1], prev["win"][2])
                        item = None
                        break
                    if prev["win"][0] < item["win"][1] and item["win"][0] < prev["win"][1]:
                        break  # something above it overlaps: keep the order
            if item:
                out.append({**item, "files": [item["file"]]})
        return out

    def audio_graph(self, add):
        """Voice from video layers, music and effects into [voice] and [bed], both exactly self.dur long."""
        g, voice, bed, ducked = [], [], [], []
        D = num(float(self.dur))
        for l in self.layers:
            win = self.window(l)
            if not win:
                continue
            fa, fb, vis = win
            d = float((fb - fa) / self.F)
            delay = round(fa / self.F * SR)
            if l["type"] == "video":
                if l["mute"]:
                    continue
                src = l["_voice"] or (l["_src"] if self.p.probe(l["_src"])["audio"] else None)
                if not src:
                    continue  # a clip without sound plays silent
                s = l["speed"]
                k = add(["-vn", "-ss", f"{l['in'] + (vis - l['start']) * s:.6f}", "-t", f"{d * s + 0.1:.6f}",
                         "-i", str(src)])
                tempo = f"atempo={num(s)}," if s != 1 else ""
                g.append(f"[{k}:a:0]aformat=sample_fmts=fltp:sample_rates={SR}:channel_layouts=stereo,"
                         f"asetpts=PTS-STARTPTS,{tempo}volume={num(l['gain'])}dB,atrim=0:{num(d)},"
                         f"afade=t=in:d=0.01,afade=t=out:st={num(max(0, d - 0.01))}:d=0.01,"
                         f"apad=whole_dur={num(d)},adelay={delay}S:all=1[av{k}]")
                voice.append(f"[av{k}]")
            elif l["type"] in ("music", "sfx"):
                info = self.p.probe(l["_src"])
                start = l["in"] + (vis - l["start"])
                if l["loop"] and info["duration"]:
                    start %= info["duration"]
                elif info["duration"] and start >= info["duration"]:
                    continue
                k = add([*(["-stream_loop", "-1"] if l["loop"] else []), "-vn", "-ss", f"{start:.6f}",
                         "-t", f"{d + 0.1:.6f}", "-i", str(l["_src"])])
                fades = ""
                if l["fade_in"] and vis == l["start"]:
                    fades += f",afade=t=in:d={num(min(l['fade_in'], d))}"
                if l["fade_out"]:
                    fo = min(l["fade_out"], d)
                    fades += f",afade=t=out:st={num(d - fo)}:d={num(fo)}"
                g.append(f"[{k}:a:0]aformat=sample_fmts=fltp:sample_rates={SR}:channel_layouts=stereo,"
                         f"asetpts=PTS-STARTPTS,volume={num(l['gain'])}dB,atrim=0:{num(d)}{fades},"
                         f"apad=whole_dur={num(d)},adelay={delay}S:all=1[ab{k}]")
                (ducked if l["duck"] else bed).append((f"[ab{k}]", l["type"]))
        silence = f"anullsrc=r={SR}:cl=stereo,atrim=0:{D}"
        g.append(f"{silence}[vs0]")
        g.append(f"[vs0]{''.join(voice)}amix=inputs={len(voice) + 1}:normalize=0:duration=first[vmix]")
        if ducked:
            g.append(f"[vmix]asplit={len(ducked) + 1}[voice]" + "".join(f"[key{i}]" for i in range(len(ducked))))
            for i, (lab, kind) in enumerate(ducked):  # music sits under speech; effects get out of its way fast
                p = "threshold=0.05:ratio=4:attack=10:release=800" if kind == "music" else \
                    "threshold=0.015:ratio=20:attack=2:release=120"
                g.append(f"{lab}[key{i}]sidechaincompress={p}[duck{i}]")
                bed.append((f"[duck{i}]", kind))
        else:
            g.append("[vmix]anull[voice]")
        self.audio_intent = None if self.preview else ("voice" if voice else "music" if bed else "silent")
        g.append(f"{silence}[bs0]")
        g.append(f"[bs0]{''.join(lab for lab, _ in bed)}amix=inputs={len(bed) + 1}:normalize=0:duration=first[bed]")
        return g

    def video_graph(self, plan, add):
        g = [f"color=c=black:s={self.W}x{self.H}:r={num(self.F)}:d={num(float(self.dur))},format=yuv420p,{BT709}[b0]"]
        cur = "b0"
        for i, item in enumerate(self.runs(plan)):
            l, (fa, fb, _) = item["layer"], item["win"]
            d = float((fb - fa) / self.F)
            if item["kind"] == "video":
                if len(item["files"]) > 1:
                    lst = self.tmpdir / f"run-{i}.ffconcat"
                    lst.write_text("ffconcat version 1.0\n" + "".join(
                        "file '" + str(f).replace("'", "'\\''") + "'\n" for f in item["files"]), encoding="utf-8")
                    k = add(["-f", "concat", "-safe", "0", "-i", str(lst)])
                else:
                    k = add(["-i", str(item["files"][0])])
                g.append(f"[{k}:v:0]setpts=PTS-STARTPTS+{fa}/({num(self.F)})/TB[l{i}]")
            elif item["kind"] == "captions":
                k = add(["-f", "concat", "-safe", "0", "-i", str(item["file"])])
                g.append(f"[{k}:v:0]{RGBA_TO_YUVA}[l{i}]")
            else:
                k = add(["-loop", "1", "-framerate", num(self.F), "-t", f"{d:.6f}", "-i", str(item["file"])])
                g.append(f"[{k}:v:0]{RGBA_TO_YUVA},setpts=PTS-STARTPTS+{fa}/({num(self.F)})/TB[l{i}]")
            x, y = num(l["x"]), num(l["y"])
            g.append(f"[{cur}][l{i}]overlay=x='round({x}*W-w/2)':y='round({y}*H-h/2)':eof_action=pass"
                     f":enable='between(n,{fa},{fb - 1})'[b{i + 1}]")
            cur = f"b{i + 1}"
        pad = ""
        if self.delivery:
            w, h = self.delivery
            pad = f"pad={w}:{h}:(ow-iw)/2:(oh-ih)/2:black,"
            log(f"fitting the full composition inside {w}x{h} with black padding for {self.preset}")
        g.append(f"[{cur}]{pad}format=yuv420p,{BT709}[vout]")
        return g

    def execute(self):
        if self.dur > self.max_len and not self.preview:
            log(f"warning: {float(self.dur):.1f} s is longer than this platform takes ({self.max_len} s)")
        if self.preset == "instagram" and float(self.dur) < 3 and not self.preview:
            log("warning: Instagram needs at least 3 s")
        self.out.parent.mkdir(parents=True, exist_ok=True)
        sweep(self.work, self.cache)
        part = self.out.with_name(f".{self.out.stem}.{os.getpid()}.part{self.out.suffix}")
        tmpdir, lock = claim_workdir(self.work, self.version)
        self.tmpdir = tmpdir
        try:
            (tmpdir / "parts").write_text(f"{part}\n", encoding="utf-8")  # for the sweep, if we are killed
            plan = self.prepare(tmpdir)
            inputs = []

            def add(args):
                inputs.append(args)
                return len(inputs) - 1

            stems = None
            vg = self.video_graph(plan, add)
            if self.preview:
                ag = self.audio_graph(add)
                ag.append(f"[voice][bed]amix=inputs=2:normalize=0:duration=first,"
                          f"alimiter=limit={LIMIT:.4f}:level=0:latency=1[aout]")
                enc = ["-c:v", "libx264", "-preset", "veryfast", "-crf", "26", "-g", str(round(self.F)),
                       "-c:a", "aac", "-b:a", "128k"]
            else:
                stems = self.stems(tmpdir)
                gain = loudness_gain(*stems)
                k = add(["-i", str(stems[0])])
                add(["-i", str(stems[1])])
                ag = [f"[{k}:a][{k + 1}:a]amix=inputs=2:normalize=0:duration=first,volume={gain:.2f}dB,"
                      f"alimiter=limit={LIMIT:.4f}:level=0:latency=1[aout]"]
                enc = ["-fps_mode", "cfr", "-r", num(self.F), "-c:v", "libx264", "-preset", "medium", "-crf", "17",
                       "-profile:v", "high", "-bf", "2", "-g", str(max(1, round(self.F / 2))), "-flags", "+cgop",
                       "-c:a", "aac", "-b:a", "256k"]
            graph = tmpdir / "graph.txt"
            graph.write_text(";\n".join(vg + ag), encoding="utf-8")
            log(f"rendering {'preview' if self.preview else 'final'} {self.W}x{self.H} at {num(self.F)} fps, "
                f"{float(self.dur):.2f} s")
            run(["ffmpeg", "-nostdin", "-v", "error", "-y", *[a for i in inputs for a in i], "-/filter_complex",
                 str(graph), "-map", "[vout]", "-map", "[aout]", *enc, "-pix_fmt", "yuv420p", "-ar", str(SR), "-ac", "2",
                 "-t", f"{float(self.dur):.6f}", "-map_metadata", "-1", "-movflags", "+faststart",
                 "-f", self.fmt, str(part)], "rendering")
            with render_store.project_lock(self.p.dir):
                data = self.recipe_path.read_bytes() if self.recipe_path else self.movie_recipe
                current = render_store.fingerprint(data, self.p, self.layers)
                if current != self.snapshot:
                    raise RecipeError(f"{self.version} changed during rendering. Refresh and try again.")
                render_store.publish(self.p, self.version, self.preset, self.out, part,
                                     self.snapshot, stems, self.no_clobber, audio_intent=self.audio_intent,
                                     source_file=self.source_file)
                history.record(self.p.dir, ("Preview " if self.preview else "Finish " if self.finish else "Export ") + (self.source_file or self.version))
        finally:
            part.unlink(missing_ok=True)
            shutil.rmtree(tmpdir, ignore_errors=True)
            if lock is not None:
                os.close(lock)
        if self.preview:
            prune(self.cache)
        return self.out

    def stems(self, tmpdir):
        """Final pass A: the voice and the bed (music plus effects) as mixed, before the final gain, for
        loudness and for RAIL tools/check.py --voice/--bed."""
        inputs = []

        def add(args):
            inputs.append(args)
            return len(inputs) - 1

        g = self.audio_graph(add)
        graph = tmpdir / "audio.txt"
        graph.write_text(";\n".join(g), encoding="utf-8")
        tv, tb = tmpdir / "voice-stem.wav", tmpdir / "bed-stem.wav"
        log("mixing sound")
        run(["ffmpeg", "-nostdin", "-v", "error", "-y", *[a for i in inputs for a in i], "-/filter_complex", str(graph),
             "-map", "[voice]", "-c:a", "pcm_f32le", str(tv), "-map", "[bed]", "-c:a", "pcm_f32le", str(tb)], "mixing")
        return tv, tb


def make(out, cmd, layer_id, tmpdir):
    part = tmpdir / f"part-{out.name}"
    hws = [["-hwaccel", "videotoolbox"], []] if sys.platform == "darwin" and out.suffix == ".mp4" else [[]]
    err = None
    for hw in hws:
        try:
            run([*cmd(hw), str(part)], f"preparing layer {layer_id}")
            os.replace(part, out)
            return
        except RuntimeError as e:
            err = e
        finally:
            part.unlink(missing_ok=True)
    raise err


def save_png(img, out, tmpdir):
    part = tmpdir / f"part-{out.name}"
    img.save(part)
    os.replace(part, out)


def loudness_gain(voice, bed):
    """One static gain that brings the mix to -14 LUFS integrated (export.md). Silence gets none."""
    r = run(["ffmpeg", "-nostdin", "-nostats", "-i", str(voice), "-i", str(bed), "-filter_complex",
             "amix=inputs=2:normalize=0,ebur128=framelog=quiet", "-f", "null", "-"], "measuring loudness", check=False)
    m = re.findall(r"I:\s+(-?[\d.]+|-inf) LUFS", r.stderr)
    if not m or m[-1] == "-inf" or float(m[-1]) < -70:
        return 0.0
    return max(-40.0, min(40.0, LUFS - float(m[-1])))


def claim_workdir(work, version):
    """A private folder for one render's temporary files, held by an exclusive lock for as long as this
    process lives. The lock file gets its final name only once locked, so a sweep never takes a folder
    that is being set up."""
    d = Path(tempfile.mkdtemp(prefix=f"tmp-{version}-", dir=work))
    if fcntl is None:
        return d, None
    fd = None
    try:
        fd = os.open(d / ".lock-new", os.O_CREAT | os.O_RDWR, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.replace(d / ".lock-new", d / "lock")
        return d, fd
    except BaseException:
        shutil.rmtree(d, ignore_errors=True)
        if fd is not None:
            os.close(fd)
        raise


def remove_leftovers(d):
    """Delete a dead render's folder and the half-written output it recorded."""
    try:
        for line in (d / "parts").read_text(encoding="utf-8").splitlines():
            part = Path(line.strip())
            # Imported projects may contain stale part records from another machine.
            # Never follow those records outside this project's own output directories.
            project = d.parents[2].resolve()
            if (part.is_absolute() and not part.is_symlink()
                    and part.parent.resolve() in (project / "renders", project / "versions")
                    and re.fullmatch(r"\..+\.\d+\.part\.(mp4|mov|m4v)", part.name, re.I)):
                part.unlink(missing_ok=True)
    except OSError:
        pass
    shutil.rmtree(d, ignore_errors=True)


def sweep(work, cache):
    """Remove work folders left by renders that were killed (SIGKILL, crash, power loss). A folder whose
    lock is still held belongs to a live render and is never touched."""
    if fcntl is None:
        return
    now = time.time()
    for d in work.glob("tmp-*"):
        if not d.is_dir() or d.is_symlink():
            continue
        try:
            fd = os.open(d / "lock", os.O_RDWR)
        except FileNotFoundError:
            try:  # no lock: an older build's leftover, or a folder seconds from being claimed
                if now - d.stat().st_mtime > STALE_AGE:
                    remove_leftovers(d)
            except OSError:
                pass
            continue
        except OSError:
            continue
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            os.close(fd)
            continue  # a live render holds it
        try:
            remove_leftovers(d)
        finally:
            os.close(fd)
    for p in cache.glob(".*.part.*"):  # part files from an older build that wrote them into the cache
        try:
            if now - p.lstat().st_mtime > STALE_AGE:
                shutil.rmtree(p, ignore_errors=True) if p.is_dir() and not p.is_symlink() else p.unlink(missing_ok=True)
        except OSError:
            pass


def prune(cache):
    """Keep the preview cache under CACHE_LIMIT, dropping what was used longest ago (never anything used
    in the last 10 minutes, which a render running beside this one may be about to read)."""
    items = []
    recent = time.time() - 600
    for p in cache.iterdir():
        if p.name.startswith(".") or p.stat().st_mtime > recent:
            continue
        size = sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) if p.is_dir() else p.stat().st_size
        items.append((p.stat().st_mtime, size, p))
    total = sum(s for _, s, _ in items)
    for _, size, p in sorted(items):
        if total <= CACHE_LIMIT:
            break
        shutil.rmtree(p, ignore_errors=True) if p.is_dir() else p.unlink(missing_ok=True)
        total -= size


# ---------------------------------------------------------------- commands

def cmd_render(a):
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        raise RecipeError("needs ffmpeg and ffprobe on PATH")
    if a.output and a.format and FORMATS.get(Path(a.output).suffix.lower(), a.format) != a.format:
        raise RecipeError(f"--output ends in {Path(a.output).suffix} but --format is {a.format}")
    project = Project(a.project)
    if a.export + a.preview + a.finish > 1:
        raise RecipeError("Choose one: a preview, a finished cut or an export")
    if a.finish and (a.output or a.format):
        raise RecipeError("A finished cut is always versions/VERSION.mp4. Use an export for another place or format.")
    version, expected = a.version, a.expect_revision
    if a.export and "/" in version:
        movie = movie_path(project, version)
        finished = (render_store.preview_receipt(project, movie) or {}).get("preset")
        copy = not a.output and not expected and a.format in (None, FORMATS.get(movie.suffix.lower()))
        source = recipe_behind(project, movie)
        if copy and (a.preset in ("source", finished) if finished else a.preset == "source" and not source):
            print(copy_export(project, movie, a.preset, movie.suffix.lower().lstrip(".")))
            return
        if source:
            version, expected = source[0], expected or source[1]
    out = Render(project, version, a.preview, a.preset, a.format, a.output,
                 expected, a.no_clobber or a.export, unique_export=a.export, finish=a.finish).execute()
    print(out)


def cmd_init(a):
    project = Project(a.project)
    path = project.recipe_path(a.version)
    if path.exists():
        raise RecipeError(f"{a.version} already has a recipe ({path}); init only makes new ones")
    if a.source:
        recipe = load_recipe(project.recipe_path(a.source))
        normalize(recipe)
    else:
        recipe = build_init(project, a.clip, fit=a.fit)
    if a.canvas:
        recipe["canvas"] = a.canvas
    write_recipe(path, recipe)
    print(path)


def cmd_save(a):
    """Install a complete timeline from an app, pipe or MCP client."""
    project = Project(a.project)
    path = project.recipe_path(a.version)
    recipe = json.load(sys.stdin)
    layers, _, _ = normalize(recipe)
    sources(project, layers)
    with render_store.project_lock(project.dir):
        if a.replace_hash:
            if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != a.replace_hash:
                raise RecipeError(f"{a.version} changed while editing. Refresh before trying again.")
            history.record(project.dir, "Before replacing " + a.version)
            write_recipe(path, recipe)
        else:
            project.mkdir("versions")
            write_new(project, path, recipe)
        history.record(project.dir, "Save " + a.version)
    print(path)


def cmd_edit(a):
    project = Project(a.project)
    path = (project.recipe_path(a.version) if a.expect_revision or a.text is not None
            else ensure_recipe(project, a.version))
    data = path.read_bytes()
    recipe = load_recipe(path, data)
    layers, _, _ = normalize(recipe)
    if a.expect_revision:
        sources(project, layers)
        if render_store.fingerprint(data, project, layers)["revision"] != a.expect_revision:
            raise RecipeError(f"{a.version} changed. Refresh and review its preview before editing.")
    if a.text is not None:
        layer = next((item for item in recipe["layers"] if item["id"] == a.layer), None)
        if layer is None or not a.text.strip():
            raise RecipeError("Choose an existing text layer or caption cue and enter nonempty text.")
        if layer["type"] == "text" and a.cue is None:
            layer["text"] = a.text
        elif layer["type"] == "captions" and a.cue is not None and 1 <= a.cue <= len(layer.get("cues", [])):
            layer["cues"][a.cue - 1]["text"] = a.text
        else:
            raise RecipeError("For a title omit --cue. For explicit captions use --cue 1 for the first cue. "
                              "Correct automatic captions in the transcript.")
    if a.trim:
        s, e = a.trim
        total = max(l["end"] for l in layers)
        if not (math.isfinite(s) and math.isfinite(e)) or s < 0 or e <= s or s >= total:
            raise RecipeError(f"--trim needs 0 <= START < END and START before the end ({total:.3f} s)")
        recipe["trim"] = [round(s, 3), round(min(e, total), 3)]
    if a.untrim:
        recipe.pop("trim", None)
    if a.move:
        lid, x, y = a.move
        x, y = float(x), float(y)
        if not (math.isfinite(x) and math.isfinite(y)):
            raise RecipeError("--move X Y must be numbers")
        raw = next((l for l in recipe["layers"] if isinstance(l, dict) and l.get("id") == lid), None)
        if raw is None:
            raise RecipeError(f"no layer {lid!r} in {a.version}")
        raw["x"], raw["y"] = round(min(1.0, max(0.0, x)), 4), round(min(1.0, max(0.0, y)), 4)
    write_recipe(path, recipe)
    print(path)


def cmd_check(a):
    project = Project(a.project)
    path = project.recipe_path(a.version)
    recipe = load_recipe(path)
    layers, trim, fixed = normalize(recipe)
    sources(project, layers)
    if "canvas" in recipe:
        aspect = canvas_aspect(project, layers, recipe["canvas"])
        w, h = canvas_size(aspect, 1080)
        print(f"canvas {recipe['canvas']}, {w}x{h} at export. Social presets fit the entire composition.")
    if any(l["type"] in ("text", "captions") for l in layers):
        need_pillow()
        print(f"captions and text: RAIL {rail_captions_path() or 'tools/captions.py (missing)'}")
    total = max(l["end"] for l in layers)
    print(f"{a.version}: {len(layers)} layers, {total:.3f} s" + (f", trimmed to {trim[0]:.3f}-{trim[1]:.3f}" if trim else "")
          + f", {num(pick_fps(project, layers, fixed))} fps")
    for l in layers:
        extra = l.get("src") or l.get("text") or ""
        if l["type"] == "captions":
            extra = f"{len(caption_cues(l, layers))} cues"
        print(f"  {l['id']:<12} {l['type']:<8} {l['start']:8.3f} {l['end']:8.3f}  {extra}")
    print(path)


# ---------------------------------------------------------------- compose: pieces of versions into a new one

REQUEST_LIMIT = 1024 * 1024
MAX_SEGMENTS = 200
EPS = 1e-3                           # a request end this close past a version's end means its end


def _t(x):
    return round(x + 0.0, 6)


def displayed(recipe):
    """(clock start on the untrimmed timeline, displayed length) of a normalized recipe's trimmed timeline."""
    layers, trim, _ = recipe
    a, b = trim or (0.0, max(l["end"] for l in layers))
    return a, b - a


def read_request(path):
    path = Path(path)
    if not path.is_absolute():
        raise RecipeError("REQUEST_JSON must be an absolute path")
    try:
        if path.stat().st_size > REQUEST_LIMIT:
            raise RecipeError("the request is too large")
        req = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise RecipeError(f"no request at {path}")
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as e:
        raise RecipeError(f"the request is not readable JSON: {e}")
    if not isinstance(req, dict) or set(req) != {"segments"}:
        raise RecipeError('the request must be {"segments": [{"version", "start"?, "end"?}, ...]} and nothing else')
    segs = req["segments"]
    if not isinstance(segs, list) or not 1 <= len(segs) <= MAX_SEGMENTS:
        raise RecipeError(f"segments must be a list of 1 to {MAX_SEGMENTS} pieces")
    out = []
    for i, seg in enumerate(segs):
        where = f"segments[{i}]"
        if not isinstance(seg, dict) or len(set(seg) & {"clip", "version"}) != 1:
            raise RecipeError(f"{where} needs one clip or version as its source and nothing else")
        key = "clip" if "clip" in seg else "version"
        fields = {key, "start", "end", "title"}
        if set(seg) - fields:
            raise RecipeError(f"{where} accepts {sorted(fields)} and nothing else")
        value = _value(where, key, seg[key], (STR, REQ))
        if key == "version" and not SLUG.match(value):
            raise RecipeError(f"{where}: version must be a version name like v1 of this project")
        if key == "clip" and (Path(value).parent.as_posix() not in (*layout.SOURCES, *layout.FINISHED, "broll")
                              or Path(value).suffix.lower() not in VIDEO_EXT or Path(value).name.startswith(".")):
            raise RecipeError(f"{where}: choose a project video")
        piece = {key: value}
        if "title" in seg:
            piece["title"] = _value(where, "title", seg["title"], (STR, REQ))
        start = _value(where, "start", seg.get("start", 0), (NUM, REQ, 0, INF))
        end = None if seg.get("end") is None else _value(where, "end", seg["end"], (NUM, REQ, 0, INF))
        if end is not None and end <= start:
            raise RecipeError(f"{where}: end ({end}) must be after start ({start})")
        out.append({**piece, "start": start, "end": end})
    return out


def compose(project, segments):
    """A new recipe that plays each segment (a window of a version's displayed, trimmed clock) back to back.
    Only layers that show in a window are copied; each is cut to it and moved onto the new clock, with its
    source in-point, caption cues and sound re-timed, so the result renders the same pieces from the
    original sources and stays an ordinary editable recipe."""
    cache, layers_out, ids, notes, fps, canvas = {}, [], set(), [], None, None
    t = 0.0
    for i, seg in enumerate(segments):
        v = seg.get("clip") or seg["version"]
        if v not in cache:
            if "clip" in seg:
                raw = build_init(project, [v])
            else:
                raw = load_recipe(project.recipe_path(v))
            cache[v] = (raw, normalize(raw))
        raw, norm = cache[v]
        if i == 0:
            canvas = raw.get("canvas")
        elif raw.get("canvas") != canvas:
            log(f"note: {v} uses a different canvas. Keeping the first version's canvas.")
        clock, length = displayed(norm)
        start, end = seg["start"], length if seg["end"] is None else seg["end"]
        if end > length + EPS:
            raise RecipeError(f"segments[{i}]: {v} is {length:.3f} s long; end {end} is past it")
        end = min(end, length)
        if start >= end - EPS:
            raise RecipeError(f"segments[{i}]: start {start} is at or past the end of {v} ({length:.3f} s)")
        if norm[2] is not None:
            fps = fps if fps is not None else norm[2]
            if fps != norm[2]:
                log(f"note: {v} sets fps {norm[2]}, the new version keeps {fps}")
        a, b = clock + start, clock + end
        shift = t - a
        for rl, nl in zip(raw["layers"], norm[0]):
            s, e = max(nl["start"], a), min(nl["end"], b)
            if e - s < EPS:
                continue  # not on screen or heard in this window
            cut = s - nl["start"]
            layer = json.loads(json.dumps(rl))
            if nl["type"] == "video" and raw.get("canvas") != canvas and not layer.get("fit"):
                layer["fit"] = "contain"
            layer["start"], layer["end"] = _t(s + shift), _t(e + shift)
            if nl["type"] == "video" and cut > 0:
                layer["in"] = _t(nl["in"] + cut * nl["speed"])
            elif nl["type"] in ("music", "sfx") and cut > 0:
                layer["in"] = _t(nl["in"] + cut)
                if nl["fade_in"]:
                    layer.pop("fade_in", None)  # as the trimmed version played it: it starts mid-track
            elif nl["type"] == "captions" and nl.get("cues") is not None:
                layer["cues"] = [{"start": _t(max(c["start"], s) + shift), "end": _t(min(c["end"], e) + shift),
                                  "text": c["text"]} for c in nl["cues"] if min(c["end"], e) - max(c["start"], s) > EPS]
            base, k, lid = nl["id"], 2, nl["id"]
            while lid in ids:
                suffix = f"-{k}"
                lid, k = base[:64 - len(suffix)] + suffix, k + 1
            ids.add(lid)
            layer["id"] = lid
            layers_out.append(layer)
        if "title" in seg:
            title_id = f"title-{i+1}"
            while title_id in ids:
                title_id += "a"
            ids.add(title_id)
            layers_out.append({"type": "text", "id": title_id, "start": _t(t), "end": _t(t + end - start),
                               "text": seg["title"], "x": 0.5, "y": 0.2})
        notes.append(f"{v} {start:g}-{end:g} s")
        t += end - start
    if not layers_out:
        raise RecipeError("nothing shows in those segments")
    recipe = {"schema": SCHEMA, "note": "Composed from " + ", then ".join(notes) + ".", "layers": layers_out}
    if canvas:
        recipe["canvas"] = canvas
    if fps is not None:
        recipe["fps"] = fps
    layers, _, _ = normalize(recipe)
    end = max(l["end"] for l in layers)
    if end < t - EPS:  # a timeline ends with its last layer, so empty time at the very end can't be kept
        log(f"note: nothing shows in the last {t - end:.3f} s, so the new version ends at {end:.3f} s")
    sources(project, layers)  # every source and in-point still checks out
    return recipe


def write_new(project, out, recipe):
    """Write a recipe to a file that must not exist yet, atomically and without ever replacing one."""
    out = Path(out)
    if not out.is_absolute() or out.suffix.lower() != ".json":
        raise RecipeError("OUTPUT_JSON must be an absolute path ending in .json")
    if out.exists() or out.is_symlink():
        raise RecipeError(f"{out} already exists; choose a new output")
    if not out.parent.is_dir():
        raise RecipeError(f"no folder {out.parent}")
    if project.dir in out.parent.resolve().parents or out.parent.resolve() == project.dir:
        rel = out.parent.resolve().relative_to(project.dir)
        project.inside(*rel.parts, out.name)
        if rel.parts and rel.parts[0] in (*layout.SOURCES, "broll", "audio", "transcripts"):
            raise RecipeError(f"won't write into the project's {rel.parts[0]}/ folder")
    normalize(recipe)
    tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
    try:
        tmp.write_text(json.dumps(recipe, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        try:
            os.link(tmp, out)  # fails if the name was taken meanwhile: never overwrites
        except FileExistsError:
            raise RecipeError(f"{out} already exists; choose a new output")
    finally:
        tmp.unlink(missing_ok=True)
    return out.parent.resolve() / out.name


def cmd_compose(a):
    project = Project(a.project)
    recipe = compose(project, read_request(a.request))
    with render_store.project_lock(project.dir):
        if Path(a.output).parent.resolve() == project.dir / "versions":
            project.mkdir("versions")
        path = write_new(project, a.output, recipe)
        if path.parent == project.dir / "versions":
            history.record(project.dir, "Compose " + path.stem)
    print(path)


# ---------------------------------------------------------------- sample: one real frame, nothing saved

SAMPLE_EXT = {".png": "png", ".jpg": "jpeg", ".jpeg": "jpeg"}


def sample_output(project, output, protected):
    out = Path(output)
    if not out.is_absolute() or out.suffix.lower() not in SAMPLE_EXT:
        raise RecipeError("--output must be an absolute .png or .jpg path")
    if out.is_symlink():
        raise RecipeError(f"won't write through the link {out}")
    if not out.parent.is_dir():
        raise RecipeError(f"no folder {out.parent}")
    out = out.parent.resolve() / out.name
    if out in protected:
        raise RecipeError(f"won't write over {out.name}: the sample reads it")
    d = project.dir
    for folder in (*layout.SOURCES, "broll", "audio", "transcripts", "versions"):
        if (d / folder).resolve() in out.parents:
            raise RecipeError(f"won't write into the project's {folder}/ folder")
    return out


def cmd_sample(a):
    """One frame of a clip framed exactly as a video layer would be (the renderer's own crop, zoom and HDR
    chain at full canvas size), with an optional caption-style line drawn by RAIL. Writes only --output."""
    project = Project(a.project)
    where = "sample"
    fit = a.fit or ("contain" if a.canvas else "cover")
    layer = {"fit": fit, "zoom": _value(where, "--zoom", a.zoom, TYPES["video"]["zoom"]),
             "fx": _value(where, "--fx", a.fx, TYPES["video"]["fx"]),
             "fy": _value(where, "--fy", a.fy, TYPES["video"]["fy"])}
    at = _value(where, "--at", a.at, (NUM, REQ, 0, INF))
    y = _value(where, "--y", a.y, COMMON["y"])
    size = _value(where, "--size", a.size, TYPES["text"]["size"])
    color = _value(where, "--color", a.color, TYPES["text"]["color"])
    if a.text is not None and not a.text.strip():
        raise RecipeError("--text is empty")
    src = project.resolve(a.clip, "--clip")
    info, kind = project.probe(src), media_kind(src)
    check_color(info, a.clip)
    if kind == "audio" or not info["video"]:
        raise RecipeError(f"--clip {a.clip} has no picture")
    if kind == "video" and info["duration"] is not None and at >= info["duration"]:
        raise RecipeError(f"--at {at} is past the end of {a.clip} ({info['duration']:.3f} s)")
    out = sample_output(project, a.output, {src})
    if a.text:
        need_pillow()
    W, H, _ = PRESETS[a.preset]
    if a.canvas:
        W, H = canvas_size(CANVASES[a.canvas] or info["aspect"], 1080)
    bw, bh = fit_size(info["aspect"], W, H) if fit == "contain" else (W, H)
    work = project.mkdir("work", "studio")
    sweep(work, project.mkdir("work", "studio", "cache"))
    part = out.with_name(f".{out.stem}.{os.getpid()}.part{out.suffix}")
    tmpdir, lock = claim_workdir(work, "sample")
    try:
        (tmpdir / "parts").write_text(f"{part}\n", encoding="utf-8")
        source = src
        if src.suffix.lower() in (".heic", ".heif"):  # a tiled HEIC can't take a filter directly
            source = tmpdir / "photo.png"
            run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(src), "-frames:v", "1", "-update", "1",
                 str(source)], f"reading {a.clip}")
        chain = ",".join(filter(None, [geometry(layer, bw, bh),
                                       f"pad={W}:{H}:(ow-iw)/2:(oh-ih)/2:black" if fit == "contain" else "",
                                       hlg_chain() if info["transfer"] == "arib-std-b67" else "", "format=rgb24"]))
        frame = tmpdir / "frame.png"
        seek = ["-ss", f"{at:.6f}"] if kind == "video" else []
        run(["ffmpeg", "-nostdin", "-v", "error", "-y", *seek, "-i", str(source), "-frames:v", "1", "-vf", chain,
             "-update", "1", str(frame)], f"reading {a.clip} at {at} s")
        if not frame.is_file():
            raise RecipeError(f"no frame in {a.clip} at {at} s")
        if a.text:
            from PIL import Image
            with Image.open(frame) as im:
                still = im.convert("RGBA")
            fnt = font(max(8, round(size * W)))
            still.alpha_composite(recolor(rail().render(a.text, W, H, fnt, y), color))
            still.convert("RGB").save(part, format=SAMPLE_EXT[out.suffix.lower()].upper(), quality=92)
        elif out.suffix.lower() == ".png":
            shutil.copyfile(frame, part)
        else:
            run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(frame), "-q:v", "2", "-update", "1",
                 "-f", "image2", str(part)], "writing the sample")
        os.replace(part, out)
    finally:
        part.unlink(missing_ok=True)
        shutil.rmtree(tmpdir, ignore_errors=True)
        if lock is not None:
            os.close(lock)
    print(out)


def main(argv=None):
    p = argparse.ArgumentParser(prog="studio.py", description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="command", required=True)
    r = sub.add_parser("render", help="render a preview or a final")
    r.add_argument("project")
    r.add_argument("version", help="version name or, with --export, a movie such as versions/opening.mp4")
    r.add_argument("--preview", action="store_true", help="quick render in the recipe canvas to versions/VERSION.mp4")
    r.add_argument("--finish", action="store_true", help="full-quality render to versions/VERSION.mp4, replacing its preview")
    r.add_argument("--expect-revision", help="only render this reviewed revision from the preview receipt")
    r.add_argument("--export", action="store_true", help="create a unique named final and preserve earlier exports")
    r.add_argument("--no-clobber", action="store_true", help="refuse to replace an existing output")
    r.add_argument("--preset", choices=["source", *sorted(PRESETS)],
                   help="default source for explicit canvases, otherwise instagram")
    r.add_argument("--format", choices=["mp4", "mov"])
    r.add_argument("--output", help="absolute output file (default renders/VERSION.mp4)")
    i = sub.add_parser("init", help="make a new recipe from the project's clips (or its render, for older projects)")
    i.add_argument("project")
    i.add_argument("version")
    i.add_argument("--clip", action="append", help="project-relative video, repeatable, in play order")
    i.add_argument("--canvas", choices=sorted(CANVASES), help="preserve full pictures on this canvas")
    i.add_argument("--fit", choices=("contain", "cover"), help="fit the whole picture or deliberately crop")
    i.add_argument("--from", dest="source", metavar="VERSION", help="copy another version's recipe")
    e = sub.add_parser("edit", help="trim, move a layer or correct a title or caption")
    e.add_argument("project")
    e.add_argument("version")
    e.add_argument("--trim", nargs=2, type=float, metavar=("START", "END"), help="seconds on the untrimmed timeline")
    e.add_argument("--untrim", action="store_true", help="remove the trim")
    e.add_argument("--move", nargs=3, metavar=("LAYER_ID", "X", "Y"), help="layer centre, 0..1 of the canvas")
    e.add_argument("--layer", help="ID of a title or explicit captions layer")
    e.add_argument("--cue", type=int, help="caption number in this layer, starting at 1")
    e.add_argument("--text", help="replacement text, preserving all timing and styling")
    e.add_argument("--expect-revision", help="only edit this reviewed revision from the preview receipt")
    save = sub.add_parser("save", help="save a new recipe from JSON on stdin")
    save.add_argument("project")
    save.add_argument("version")
    save.add_argument("--replace-hash", help="replace only the existing recipe with this SHA-256")
    c = sub.add_parser("check", help="validate a recipe and list its layers")
    c.add_argument("project")
    c.add_argument("version")
    sm = sub.add_parser("sample", help="one real frame of a clip, framed and captioned, to a picture")
    sm.add_argument("project")
    sm.add_argument("--clip", required=True, help="project-relative video or photo")
    sm.add_argument("--output", required=True, help="absolute .png or .jpg to write")
    sm.add_argument("--at", type=float, default=0.0, help="seconds into the clip (default 0)")
    sm.add_argument("--zoom", type=float, default=1.0, help="punch-in, 1-3 (default 1)")
    sm.add_argument("--fx", type=float, default=0.5, help="crop focus across, 0-1 (default 0.5)")
    sm.add_argument("--fy", type=float, default=0.5, help="crop focus down, 0-1 (default 0.5)")
    sm.add_argument("--text", help="a line drawn in RAIL's caption style (default none)")
    sm.add_argument("--y", type=float, default=CAPTION_Y, help="text centre, 0-1 down (default 4/7)")
    sm.add_argument("--color", default="#FFFFFF", help="text colour #RRGGBB (default white)")
    sm.add_argument("--size", type=float, default=0.058, help="font size / canvas width (default 0.058)")
    sm.add_argument("--canvas", choices=sorted(CANVASES), help="sample the recipe canvas before social padding")
    sm.add_argument("--fit", choices=["contain", "cover"])
    sm.add_argument("--preset", choices=sorted(PRESETS), default="instagram", help="canvas size (default 1440x2560)")
    k = sub.add_parser("compose", help="a new recipe that plays windows of versions back to back")
    k.add_argument("project")
    k.add_argument("request", help='absolute JSON file: {"segments": [{"version": "v1", "start": 0, "end": 2}, ...]}')
    k.add_argument("output", help="absolute path of the new recipe; must not exist")
    a = p.parse_args(argv)
    if a.command == "edit":
        if (a.text is not None) != (a.layer is not None) or (a.cue is not None and a.text is None):
            e.error("use --layer ID [--cue NUMBER] --text LINE together")
        if not (a.trim or a.move or a.untrim or a.text is not None):
            e.error("give --trim, --untrim, --move or --layer ID [--cue NUMBER] --text LINE")
    if a.command == "init" and (a.clip or a.fit) and a.source:
        i.error("--from cannot be combined with --clip or --fit")
    if threading.current_thread() is threading.main_thread():
        for sig in STOP_SIGNALS:
            signal.signal(sig, on_signal)
    try:
        if a.command in ("init", "edit"):
            folder = Project(a.project).dir
            with render_store.project_lock(folder):
                history.record(folder, "Before " + a.command)
                (cmd_init if a.command == "init" else cmd_edit)(a)
                history.record(folder, a.command.capitalize() + " " + a.version)
        else:
            {"render": cmd_render, "save": cmd_save, "check": cmd_check, "compose": cmd_compose, "sample": cmd_sample}[a.command](a)
    except Stopped as stop:
        print("studio: stopped; temporary files removed", file=sys.stderr)
        return 128 + int(stop.signum)
    except RecipeError as err:
        print(f"studio: error: {err}", file=sys.stderr)
        return 2
    except (RuntimeError, OSError, ValueError) as err:
        print(f"studio: {err}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
