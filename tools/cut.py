"""Propose the cut of a take from its audio, and map times between the takes and the cut.

  python3 tools/cut.py plan CLIP [--voice CLEAN.wav] [--words WORDS.json] -o KEEP.json [--beat T:S ...]
  python3 tools/cut.py map KEEP.json [KEEP2.json ...] [--at CLIP@T ...] [--cut T ...]

plan  writes KEEP.json, the ranges of CLIP to keep, in source seconds snapped to its frames:
        [{"clip": "inputs/A.MOV", "in": 1.0333, "out": 4.2, "text": "what is said in it"}, ...]
      Speech comes from the audio level of the cleaned voice (--voice, from tools/voice.py) or CLIP's
      own audio, never from word times: the recognizer marks word ends about 0.1 s early. A 10 ms frame
      is speech when it is --threshold dB over the noise floor (the quietest 10%); sounds shorter than
      --blip (breaths, lip smacks) are ignored. Pauses over --gap are trimmed to --post after the last
      sound and --pre before the next, the defaults.md numbers. --beat T:S keeps the first pause that
      ends after source time T at S seconds, for a sound effect or a photo to enter.
      With --words (from tools/words.py), fillers (um, uh, er, ah, hmm) and the first of an immediately
      repeated word are removed between the dips in the audio around them, and each range is labelled
      with its words. It only proposes: it never removes other words. Read the summary, then edit the
      JSON by hand: delete ranges, move an in or out, add "speed": 1.5 to a range for a ramp.
map   where a source moment lands on the cut's clock, over every KEEP file in the order the cut plays
      them (a range's length on the cut is (out - in) / speed). --at "CLIP@T" (clip path, file name
      or stem) prints the cut time; --cut T prints the take and source time. Use it to place photos,
      effects and caption hides. A moment that was cut out maps to the next kept frame.
"""
import argparse
import json
import math
import re
import subprocess as sp
import sys
from pathlib import Path

try:
    import numpy as np
except ImportError:  # reported after --help is handled
    np = None

RATE, HOP = 48000, 0.01
FILLERS = {"um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "ahh", "hmm", "hm", "mm", "mhm"}


def die(msg):
    sys.exit(f"cut.py: {msg}")


def load_audio(src):
    r = sp.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(src), "-map", "0:a:0", "-ac", "1",
                "-ar", str(RATE), "-f", "f32le", "-"], capture_output=True)
    if r.returncode or not r.stdout:
        die(f"no audio read from {src}: {r.stderr.decode(errors='replace').strip()[-200:]}")
    return np.frombuffer(r.stdout, "<f4").astype(np.float64)


def envelope(x):
    """RMS level in dB of each 10 ms frame."""
    n = int(RATE * HOP)
    m = len(x) // n
    return 10 * np.log10(np.mean(x[: m * n].reshape(m, n) ** 2, axis=1) + 1e-12)


def frame_rate(clip):
    r = sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=r_frame_rate",
                "-of", "csv=p=0", str(clip)], capture_output=True, text=True).stdout.strip()
    num, _, den = r.partition("/")
    try:
        return float(num) / float(den or 1) if 1 <= float(num) / float(den or 1) <= 240 else None
    except (ValueError, ZeroDivisionError):
        return None


def runs(mask):
    """(first, end) frame index pairs of each run of True."""
    d = np.diff(np.concatenate(([0], mask.astype(np.int8), [0])))
    return list(zip(np.flatnonzero(d == 1), np.flatnonzero(d == -1)))


def norm(word):
    return re.sub(r"[^\w']", "", word.lower())


def dips(e, k0, k1, thr, depth):
    """Frames in [k0, k1] fit to cut at: under the speech threshold, or a local low point at least
    `depth` dB under the loudest frame 80 ms to each side."""
    out = []
    for k in range(max(k0, 1), min(k1, len(e) - 2) + 1):
        if e[k] < thr or (e[k] <= e[k - 1] and e[k] <= e[k + 1] and e[max(0, k - 8):k].max() - e[k] >= depth
                          and e[k + 1:k + 9].max() - e[k] >= depth):
            out.append(k)
    return out


def filler_cuts(words, e, thr, dip):
    """[(start, end, text, tight)] spans to remove: runs of fillers and first-of-a-repeat words."""
    def drop(i):
        t = norm(words[i]["text"])
        return t in FILLERS or (i + 1 < len(words) and t and t == norm(words[i + 1]["text"]))
    dur = len(e) * HOP
    fr = lambda t: min(len(e) - 1, max(0, int(round(t / HOP))))  # noqa: E731
    out, i = [], 0
    while i < len(words):
        if not drop(i):
            i += 1
            continue
        j = i
        while j + 1 < len(words) and drop(j + 1):
            j += 1
        ws, we = words[i]["start"], words[j]["end"]
        prev_end = words[i - 1]["end"] if i else 0.0
        next_start = words[j + 1]["start"] if j + 1 < len(words) else dur
        before = dips(e, fr(prev_end), fr(ws + 0.05), thr, dip)  # the last dip before it
        after = dips(e, fr(we - 0.02), fr(next_start + 0.05), thr, dip)  # the first after it
        tight = not (before and after)
        a = before[-1] if before else min(range(fr(ws - 0.05), fr(ws + 0.05) + 1), key=lambda k: e[k])
        b = after[0] if after else min(range(fr(we), fr(min(we + 0.15, next_start)) + 1), key=lambda k: e[k])
        if b > a:
            out.append(((a + 0.5) * HOP, (b + 0.5) * HOP, " ".join(w["text"] for w in words[i:j + 1]), tight))
        i = j + 1
    return out


def plan(a):
    if not a.clip.is_file():
        die(f"{a.clip} is not a file")
    if a.voice:
        if __package__:
            from .provenance import validate_voice
        else:
            from provenance import validate_voice
        try:
            validate_voice(a.clip, a.voice)
        except (OSError, ValueError) as error:
            die(str(error))
    e = envelope(load_audio(a.voice or a.clip))
    if len(e) < 10:
        die("audio is shorter than 0.1 s")
    dur = len(e) * HOP
    fps = a.fps or frame_rate(a.clip) or 30.0
    floor = float(np.percentile(e, 10))
    thr = floor + a.threshold
    loud = e >= thr
    for i, j in runs(loud):
        loud[i:j] = (j - i) * HOP >= a.blip
    words, cuts = [], []
    if a.words:
        data = json.loads(a.words.read_text(encoding="utf-8"))
        words = [w for s in data.get("segments", []) for w in s.get("words", [])]
        cuts = filler_cuts(words, e, thr, a.dip)
        for s, f, _, _ in cuts:
            loud[int(s / HOP):int(f / HOP)] = False
    rs = [(i * HOP, j * HOP) for i, j in runs(loud)]
    if not rs:
        die(f"no speech found over {thr:.1f} dB (floor {floor:.1f}); try a lower --threshold")
    gaps = list(zip([r[1] for r in rs], [r[0] for r in rs[1:]]))
    beats = {}
    for t, s in a.beat:
        k = next((k for k, (g0, g1) in enumerate(gaps) if g1 > t and g1 - g0 >= a.pre + a.post), None)
        if k is None:
            print(f"beat {t}: no pause after it")
            continue
        beats[k] = max(s, a.pre + a.post)
        g0, g1 = gaps[k]
        print(f"beat {t}: pause {g0:.2f}-{g1:.2f} kept at {min(beats[k], g1 - g0):.2f} s")
    keep, start = [], max(0.0, rs[0][0] - a.pre)
    for k, (g0, g1) in enumerate(gaps):
        inside = [c for c in cuts if g0 - HOP <= c[0] and c[1] <= g1 + HOP]
        if inside:
            end, nxt = min(g0 + a.post, inside[0][0]), max(g1 - a.pre, inside[-1][1])
        elif k in beats and g1 - g0 > beats[k]:
            end, nxt = g0 + beats[k] - a.pre, g1 - a.pre
        elif k not in beats and g1 - g0 > a.gap:
            end, nxt = g0 + a.post, g1 - a.pre
        else:
            continue
        keep.append([start, end])
        start = nxt
    keep.append([start, min(dur, rs[-1][1] + a.post)])
    snapped = []
    for s, f in keep:  # out to whole frames, never inward
        s, f = math.floor(s * fps + 1e-6) / fps, min(math.ceil(f * fps - 1e-6) / fps, dur)
        if snapped and s - snapped[-1][1] < 0.1:  # a jump cut that saves under 0.1 s isn't worth it
            snapped[-1][1] = f
        else:
            snapped.append([s, f])
    cut_words = {id(w) for c in cuts for w in words if c[0] <= (w["start"] + w["end"]) / 2 <= c[1]}
    labels = [[] for _ in snapped]
    for w in words:  # each word goes to the range its sound overlaps most (word ends run early)
        if id(w) in cut_words:
            continue
        lap = [min(f, w["end"] + 0.1) - max(s, w["start"]) for s, f in snapped]
        k = int(np.argmax(lap))
        labels[k].append(w["text"])
        if lap[k] <= 0:
            print(f"  '{w['text']}' at {w['start']:.2f} falls in a trimmed pause: look and listen there")
    ranges = [{"clip": str(a.clip), "in": round(s, 4), "out": round(f, 4), "text": " ".join(t)}
              for (s, f), t in zip(snapped, labels)]
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(ranges, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    kept = sum(r["out"] - r["in"] for r in ranges)
    print(f"{len(ranges)} ranges, kept {kept:.2f} s, removed {dur - kept:.2f} s of {dur:.2f} s "
          f"(floor {floor:.1f} dB, speech over {thr:.1f} dB, {fps:g} fps) -> {a.output}")
    for s, f, text, tight in cuts:
        if any(r["in"] < s and f < r["out"] for r in ranges):
            print(f"  kept '{text}' at {s:.2f}: too close to the words around it to cut")
        else:
            print(f"  removed '{text}' {s:.2f}-{f:.2f}" + ("  (no pause around it: tight cut, check it)" if tight else ""))


def load_keeps(paths):
    out = []
    for p in paths:
        try:
            rs = json.loads(Path(p).read_text(encoding="utf-8"))
            out += [dict(r, speed=float(r.get("speed", 1)), **{"in": float(r["in"]), "out": float(r["out"])})
                    for r in rs]
        except (OSError, ValueError, KeyError, TypeError) as err:
            die(f"cannot read ranges from {p}: {err}")
    t = 0.0
    for r in out:
        r["t0"], t = t, t + (r["out"] - r["in"]) / r["speed"]
        r["t1"] = t
    return out


def same_clip(a, b):
    a, b = Path(a), Path(b)
    return a == b or a.name == b.name or a.stem == b.stem


def map_times(a):
    rs = load_keeps(a.keep)
    if not rs:
        die("no ranges")
    print(f"cut length {rs[-1]['t1']:.3f} s from {len(rs)} ranges")
    for spec in a.at:
        clip, _, t = spec.rpartition("@")
        try:
            t = float(t)
        except ValueError:
            die(f"--at wants CLIP@SECONDS, got {spec!r}")
        mine = [r for r in rs if same_clip(r["clip"], clip)]
        if not mine:
            die(f"{clip!r} is in no range; clips: {', '.join(sorted({r['clip'] for r in rs}))}")
        hits = [r for r in mine if r["in"] <= t <= r["out"]]
        for r in hits:
            print(f"{spec} -> {r['t0'] + (t - r['in']) / r['speed']:.3f}")
        if not hits:
            nxt = next((r for r in mine if r["in"] > t), None)
            print(f"{spec} -> cut out; next kept frame at {nxt['t0']:.3f} (source {nxt['in']:.3f})" if nxt
                  else f"{spec} -> cut out; nothing of it kept after")
    for t in a.cut:
        r = next((r for r in rs if r["t0"] <= t < r["t1"]), rs[-1] if abs(t - rs[-1]["t1"]) < 1e-6 else None)
        print(f"{t:.3f} -> " + (f"{r['clip']}@{r['in'] + (t - r['t0']) * r['speed']:.3f}" if r else "past the end"))


def beat_arg(s):
    try:
        t, d = s.split(":")
        return float(t), float(d)
    except ValueError:
        raise argparse.ArgumentTypeError(f"--beat wants T:SECONDS such as 4.0:0.6, got {s!r}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    q = sub.add_parser("plan", help="propose KEEP.json for one take")
    q.add_argument("clip", type=Path, help="the take (video), as KEEP.json will name it")
    q.add_argument("-o", "--output", type=Path, required=True, help="KEEP.json to write")
    q.add_argument("--voice", type=Path, help="its cleaned voice from tools/voice.py (default: the clip's audio)")
    q.add_argument("--words", type=Path, help="its tools/words.py JSON: remove fillers, label ranges")
    q.add_argument("--beat", type=beat_arg, action="append", default=[], metavar="T:S",
                   help="keep the pause after source time T at S seconds (repeatable)")
    q.add_argument("--gap", type=float, default=0.30, help="trim pauses longer than this (default 0.30 s)")
    q.add_argument("--pre", type=float, default=0.10, help="keep before the next sound (default 0.10 s)")
    q.add_argument("--post", type=float, default=0.15, help="keep after the last sound (default 0.15 s)")
    q.add_argument("--blip", type=float, default=0.06, help="ignore sounds shorter than this (default 0.06 s)")
    q.add_argument("--threshold", type=float, default=15, help="speech is this many dB over the floor (default 15)")
    q.add_argument("--dip", type=float, default=6, help="a filler is cut at a dip this many dB deep, else at its word times (default 6)")
    q.add_argument("--fps", type=float, help="frame rate to snap to (default: the clip's)")
    m = sub.add_parser("map", help="source time <-> cut time")
    m.add_argument("keep", nargs="+", help="KEEP.json files in the order the cut plays them")
    m.add_argument("--at", action="append", default=[], metavar="CLIP@T", help="a source moment (repeatable)")
    m.add_argument("--cut", action="append", default=[], type=float, metavar="T", help="a cut time (repeatable)")
    a = p.parse_args()
    if a.cmd == "map":
        return map_times(a)
    if np is None:
        die("numpy is missing. Run: python3 tools/setup.py env")
    plan(a)


if __name__ == "__main__":
    main()
