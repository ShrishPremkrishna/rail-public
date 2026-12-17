"""Check a finished export: file numbers, levels, every word heard, music or effects covering speech.

  python3 tools/check.py FINAL.mp4 -o DIR [--expect SCRIPT.txt | --expect TAKE_WORDS.json --keep IN:OUT ... ...]
                         [--voice VOICE.wav --bed BED.wav] [--platform instagram|tiktok|youtube]

Prints PASS/WARN/FAIL lines in four groups, writes DIR/report.json and DIR/sheet.jpg (time-labelled
frames from the first to the last). Look at the sheet. Exit 1 on any FAIL.

  file     export numbers for the platform (Instagram: 1440x2560 H.264 High yuv420p, BT.709 limited range
           tagged, constant 30-60 fps, AAC 48 kHz stereo, streams start within a frame, moov first)
  levels   integrated loudness (target -14 LUFS; WARN outside -16..-13, FAIL outside -20..-10),
           true peak (WARN above -1 dBTP, FAIL above 0), noise floor (quietest 10% of 50 ms windows)
  words    transcribes the final locally and diffs it with what should be heard: --expect a script
           text, or per take a words.py JSON with the --keep IN:OUT source ranges used from it,
           takes and ranges in the order the final plays them.
           Names, numbers and homophones false-alarm: each line is a place to check, not a verdict. Compare
           it with the source transcript at that time: if the source has the word and the final doesn't,
           a sound is covering it or a cut clipped it. FAIL when 3+ expected words in a row are missing,
           under 80% are heard, or --expect is given but the words could not be checked.
  masking  with --voice and --bed stems (the voice as mixed, and everything else as mixed, both the full
           length of the final): levels over 0.3 s in the speech band (300-4000 Hz) while the voice is
           active. FAIL where the bed comes within 6 dB of the voice, WARN within 12 dB, for 0.2 s or more.
           A bed ducked 15-20 dB under the voice passes. Mix the final's audio from the stems themselves
           (voice + bed, then one static gain and a limiter; recipes.md shows how).
           FAIL when the voice stem has no speech, or when voice plus bed doesn't match the final's own audio
           (speech-band level per 0.1 s, beyond one static gain, off by over 6 dB: stems from another mix).
           Without stems it falls back to the word diff and confidence drops, which is much weaker.
"""
import argparse
import difflib
import json
import math
import re
import shutil
import struct
import subprocess as sp
import sys
import tempfile
import unicodedata
from fractions import Fraction
from io import BytesIO
from pathlib import Path

try:
    import numpy as np
    from PIL import Image, ImageDraw, ImageFont
    MISSING = None
except ImportError as e:  # reported after --help is handled
    MISSING = e.name

# best size, smallest size that passes (below best is a WARN), fps range, longest seconds
PLATFORMS = {
    "source": {"best": None, "fps": (1, 120), "max_s": None},
    "instagram": {"best": (1440, 2560), "min": (1080, 1920), "fps": (30, 60), "max_s": None},
    "tiktok": {"best": (1080, 1920), "min": (1080, 1920), "fps": (23, 60), "max_s": None},
    "youtube": {"best": (1080, 1920), "min": (1080, 1920), "fps": (23, 60), "max_s": 180},
}
LUFS_TARGET, LUFS_WARN, LUFS_FAIL = -14, (-16, -13), (-20, -10)
PEAK_WARN, PEAK_FAIL = -1.0, 0.0
MASK_WARN_DB, MASK_FAIL_DB, MASK_MIN_S = 12.0, 6.0, 0.2
STEM_MATCH_DB = 6.0  # matching stems stay within 3.5 dB even through a hard limiter and AAC; stale ones 7+
MODEL_DIR = Path(__file__).resolve().parents[1] / "models" / "small"
FILLER_PROMPT = "Umm, let me think like, hmm... Okay, here's what I'm, like, thinking. Uh, so, you know, I mean."


class Report:
    def __init__(self):
        self.lines, self.data = [], {}

    def add(self, level, group, msg):
        self.lines.append({"level": level, "group": group, "message": msg})
        print(f"{level:4}  {group:7}  {msg}", flush=True)

    @property
    def failed(self):
        return any(x["level"] == "FAIL" for x in self.lines)

    def summary(self, look):
        """Last lines: anything to resolve listed again, then a verdict that can't be read as all clear."""
        todo = [x for x in self.lines if x["level"] in ("FAIL", "WARN")]
        if todo:
            print("\nTo resolve:")
            for x in todo:
                print(f"{x['level']:4}  {x['group']:7}  {x['message']}")
        n_fail = sum(x["level"] == "FAIL" for x in todo)
        n_warn = len(todo) - n_fail
        plural = lambda k, word: f"{k} {word}{'s' * (k != 1)}"  # noqa: E731
        if n_fail:
            head = "FAIL: " + plural(n_fail, "failure") + (", " + plural(n_warn, "warning") if n_warn else "")
        else:
            head = f"OK with {plural(n_warn, 'warning')} to resolve" if n_warn else "OK"
        print(f"{head}: {look}")


def run(args, data=None):
    r = sp.run(args, input=data, capture_output=True)
    if r.returncode:
        sys.exit(f"check.py: {Path(args[0]).name} failed: {r.stderr.decode(errors='replace').strip()[-300:]}")
    return r


def probe(path):
    return json.loads(run(["ffprobe", "-v", "error", "-show_format", "-show_streams", "-of", "json",
                           str(path)]).stdout)


def pcm(path, rate=16000, af=None):
    """First audio stream as mono float32."""
    out = run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(path), "-map", "0:a:0", *(["-af", af] if af else []),
               "-ac", "1", "-ar", str(rate), "-f", "f32le", "-"]).stdout
    return np.frombuffer(out, "<f4").copy()


def window_db(x, rate, win=0.05):
    n = int(rate * win)
    x = x[: len(x) // n * n].reshape(-1, n).astype(np.float64)
    return 10 * np.log10(np.mean(x ** 2, axis=1) + 1e-12)


def frac(text):
    try:
        return Fraction(text) if Fraction(text) > 0 else None
    except (ValueError, ZeroDivisionError, TypeError):
        return None


def top_boxes(path):
    names, pos, end = [], 0, path.stat().st_size
    with path.open("rb") as f:
        while pos + 8 <= end:
            f.seek(pos)
            size, kind = struct.unpack(">I4s", f.read(8))
            if size == 1:
                size = struct.unpack(">Q", f.read(8))[0]
            elif size == 0:
                size = end - pos
            if size < 8:
                break
            names.append(kind.decode("latin1"))
            pos += size
    return names


def x264_crf(path):
    with path.open("rb") as f:
        m = re.search(rb"x264 - core.{0,3000}? crf=([\d.]+)", f.read(16_000_000), re.S)
    return float(m.group(1)) if m else None


# ---------- file ----------

def check_file(path, plat, rep):
    info = probe(path)
    fmt, streams = info["format"], info["streams"]
    vids = [s for s in streams if s["codec_type"] == "video" and not s.get("disposition", {}).get("attached_pic")]
    auds = [s for s in streams if s["codec_type"] == "audio"]
    if "mp4" not in fmt.get("format_name", ""):
        rep.add("FAIL", "file", f"container {fmt.get('format_name')}; deliver an MP4")
    if len(vids) != 1:
        rep.add("FAIL", "file", f"{len(vids)} video streams; need one")
        return {"duration": float(fmt.get("duration") or 0)}
    v, P = vids[0], PLATFORMS[plat]
    W, H = v["width"], v["height"]
    r, avg = frac(v.get("r_frame_rate")), frac(v.get("avg_frame_rate"))
    fps = float(avg or 0)
    nominal = round(fps * 1.001) if abs(fps * 1.001 - round(fps * 1.001)) < 0.005 else fps  # 29.97 counts as 30
    dur = float(fmt.get("duration") or 0)
    facts = {"width": W, "height": H, "fps": str(avg), "duration": round(dur, 3), "codec": v.get("codec_name"),
             "profile": v.get("profile"), "pix_fmt": v.get("pix_fmt"),
             "color": [v.get(k) for k in ("color_primaries", "color_transfer", "color_space", "color_range")]}
    n0 = len(rep.lines)
    if W % 2 or H % 2:
        rep.add("FAIL", "file", f"{W}x{H} has an odd side")
    if plat != "source":
        bw, bh = P["best"]
        if min(W, H) < min(P["min"]):
            rep.add("FAIL", "file", f"{W}x{H} is under {P['min'][0]}x{P['min'][1]}: a preview render?")
        elif min(W, H) < min(bw, bh):
            rep.add("WARN", "file", f"{W}x{H}; {plat} looks best at {bw}x{bh}")
        if abs(W * 16 - H * 9) > 16:
            rep.add("WARN", "file", f"{W}x{H} is not 9:16")
    elif max(W, H) < 1080:
        rep.add("WARN", "file", f"{W}x{H} is smaller than an HD source export")
    if v.get("codec_name") != "h264":
        rep.add("FAIL", "file", f"video codec {v.get('codec_name')}; deliver H.264")
    elif v.get("profile") != "High":
        rep.add("WARN", "file", f"H.264 {v.get('profile')} profile; High is recommended")
    if v.get("pix_fmt") != "yuv420p":
        rep.add("FAIL", "file", f"pixel format {v.get('pix_fmt')}; deliver yuv420p")
    if v.get("field_order") not in (None, "progressive", "unknown"):
        rep.add("FAIL", "file", f"interlaced ({v.get('field_order')})")
    if v.get("sample_aspect_ratio") not in (None, "1:1", "0:1", "N/A"):
        rep.add("FAIL", "file", f"non-square pixels ({v.get('sample_aspect_ratio')})")
    if facts["color"] != ["bt709", "bt709", "bt709", "tv"]:
        rep.add("FAIL", "file", "color tagged " + "/".join(map(str, facts["color"])) +
                "; need bt709/bt709/bt709/tv (HDR or untagged color shifts on upload)")
    rot = next((int(float(d["rotation"])) for d in v.get("side_data_list", []) if "rotation" in d), 0)
    if rot:
        rep.add("WARN", "file", f"rotation metadata {rot}; deliver upright pixels")
    if not r or not avg or abs(float(r) - fps) > 0.005 * float(r):
        rep.add("FAIL", "file", f"variable frame rate (r={v.get('r_frame_rate')}, avg={v.get('avg_frame_rate')})")
    if not P["fps"][0] - 0.01 <= nominal <= P["fps"][1] + 0.01:
        rep.add("FAIL", "file", f"{fps:.4g} fps; {plat} takes {P['fps'][0]}-{P['fps'][1]}")
    if P["max_s"] and dur > P["max_s"] + 0.01:
        rep.add("FAIL", "file", f"{dur:.1f} s is over {plat}'s {P['max_s']} s")
    crf = x264_crf(path)
    if crf is not None and crf >= 28:
        rep.add("FAIL", "file", f"x264 CRF {crf:g}: a draft encode")
    elif crf is not None and crf > 20:
        rep.add("WARN", "file", f"x264 CRF {crf:g}; deliver at 16-18")
    if not auds:
        rep.add("FAIL", "file", "no audio stream")
    else:
        a = auds[0]
        facts["audio"] = f"{a.get('codec_name')} {a.get('sample_rate')} Hz {a.get('channels')} ch"
        if a.get("codec_name") != "aac":
            rep.add("FAIL", "file", f"audio codec {a.get('codec_name')}; deliver AAC")
        if a.get("sample_rate") != "48000":
            rep.add("FAIL", "file", f"audio {a.get('sample_rate')} Hz; deliver 48 kHz")
        if a.get("channels", 0) > 2:
            rep.add("FAIL", "file", f"{a.get('channels')} audio channels; deliver stereo")
        elif a.get("channels") == 1:
            rep.add("WARN", "file", "mono audio; deliver stereo")
        off = float(v.get("start_time") or 0) - float(a.get("start_time") or 0)
        facts["av_offset_ms"] = round(off * 1000, 1)
        if fps and abs(off) > 1 / fps + 1e-4:
            rep.add("FAIL", "file", f"video starts {off * 1000:+.0f} ms from audio (over one frame)")
    top = top_boxes(path)
    if "moov" in top and "mdat" in top and top.index("moov") > top.index("mdat"):
        rep.add("FAIL", "file", "moov after mdat; encode with -movflags +faststart")
    if len(rep.lines) == n0:
        rep.add("PASS", "file", f"{W}x{H} H.264 {v.get('profile')} yuv420p bt709 tv, {fps:.4g} fps CFR, "
                f"{facts.get('audio')}, {dur:.2f} s")
    return facts


# ---------- levels ----------

def loudness(path):
    log = run(["ffmpeg", "-nostdin", "-nostats", "-i", str(path), "-map", "0:a:0", "-af", "ebur128=peak=true",
               "-f", "null", "-"]).stderr.decode(errors="replace")
    get = lambda pat: float(re.findall(pat, log)[-1].replace("inf", "nan"))  # noqa: E731
    return {"lufs": get(r"I:\s+(-?[\d.]+|-?inf) LUFS"), "true_peak": get(r"Peak:\s+(-?[\d.]+|-?inf) dBFS"),
            "lra": get(r"LRA:\s+(-?[\d.]+) LU")}


def check_levels(path, voice, rep):
    m = loudness(path)
    lo, hi = LUFS_WARN
    i, tp = m["lufs"], m["true_peak"]
    if not LUFS_FAIL[0] <= i <= LUFS_FAIL[1]:
        rep.add("FAIL", "levels", f"loudness {i:.1f} LUFS; aim for {LUFS_TARGET}")
    elif not lo <= i <= hi:
        rep.add("WARN", "levels", f"loudness {i:.1f} LUFS; aim for {LUFS_TARGET} ({lo} to {hi})")
    if tp > PEAK_FAIL:
        rep.add("FAIL", "levels", f"true peak {tp:+.1f} dBTP clips; limit the mix to -1.5")
    elif tp > PEAK_WARN:
        rep.add("WARN", "levels", f"true peak {tp:+.1f} dBTP; keep it under {PEAK_WARN:g} (limit the mix to -1.5)")
    src = voice or path
    x = pcm(src, 48000)
    floor = float(np.percentile(window_db(x, 48000), 10))
    ref = loudness(voice)["lufs"] if voice else i
    m.update(noise_floor=round(floor, 1), floor_under_speech=round(ref - floor, 1))
    what = "voice stem" if voice else "mix, music included"
    if voice and ref - floor < 20:
        rep.add("WARN", "levels", f"noise floor {floor:.1f} dBFS, only {ref - floor:.0f} dB under the voice: "
                "run tools/voice.py on the takes")
    rep.add("PASS" if lo <= i <= hi and tp <= PEAK_WARN else "INFO", "levels",
            f"{i:.1f} LUFS, true peak {tp:+.1f} dBTP, range {m['lra']:.1f} LU, "
            f"floor {floor:.1f} dBFS ({ref - floor:.0f} dB under the speech; {what})")
    return m


# ---------- words ----------

def transcribe(path, model_name):
    try:
        import logging
        import ctranslate2
        from faster_whisper import WhisperModel
    except ImportError:
        return None, "faster-whisper is missing. Run: python3 tools/setup.py env speech"
    ctranslate2.set_log_level(logging.ERROR)
    try:
        model = WhisperModel(str(model_name), device="cpu", compute_type="int8", cpu_threads=4,
                             local_files_only=True)
    except Exception:
        return None, f"no Whisper model at {model_name}. Run: python3 tools/setup.py speech"
    segs, _ = model.transcribe(pcm(path), word_timestamps=True, initial_prompt=FILLER_PROMPT,
                               condition_on_previous_text=False)
    return [{"text": w.word.strip(), "start": round(w.start, 3), "end": round(w.end, 3),
             "probability": round(w.probability, 3)} for s in segs for w in s.words or []], None


def tokens(items):
    out = []
    for w in items:
        text = unicodedata.normalize("NFKD", w["text"]).encode("ascii", "ignore").decode().lower()
        text = re.sub(r"(?<=\d)[,.](?=\d{3}\b)", "", re.sub(r"[’'`]", "", text))  # 3,000 -> 3000, don't -> dont
        out += [dict(w, token=t) for t in re.findall(r"[a-z0-9]+", text)]
    return out


def expected(sources):
    """Tokens in the order the final should play them: each --expect in turn, each of its --keep ranges in turn."""
    out = []
    for src in sources:
        path = src["path"]
        if path.suffix.lower() != ".json":
            out += tokens([{"text": t} for t in path.read_text(encoding="utf-8").split()])
            continue
        data = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and "segments" in data:
            items = [w for s in data["segments"] for w in s.get("words", [])]
        else:  # a cue list [{"start","end","text"}] (or {"cues": [...]}), as captions.py takes
            cues = data.get("cues", []) if isinstance(data, dict) else data
            items = [{"text": c["text"], "start": float(c["start"]), "end": float(c["end"])} for c in cues]
        for a, b in src["keep"] or [(-1e9, 1e9)]:
            out += tokens([w for w in items if a <= (w["start"] + w["end"]) / 2 < b])
    return out


def check_words(heard, exp, rep):
    got = tokens(heard)
    if exp is None:
        rep.add("INFO", "words", f"{len(got)} words heard; no --expect, so read the transcript in report.json")
        return {"pairs": []}
    if not exp:
        rep.add("FAIL", "words", "the expected words are empty (check --keep ranges)")
        return {"pairs": []}
    sm = difflib.SequenceMatcher(None, [w["token"] for w in exp], [w["token"] for w in got], autojunk=False)
    issues, pairs, matched = [], [], 0
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op == "equal":
            matched += i2 - i1
            pairs += list(zip(exp[i1:i2], got[j1:j2]))
            continue
        if j2 > j1:
            at = (got[j1]["start"], got[j2 - 1]["end"])
        else:  # nothing heard: the gap between the neighbouring heard words
            at = (got[j1 - 1]["end"] if j1 else 0.0, got[j1]["start"] if j1 < len(got) else None)
        before = " ".join(w["token"] for w in (exp[max(0, i1 - 3):i1] if i2 > i1 else got[max(0, j1 - 3):j1]))
        lost = (op == "delete" and i2 - i1 >= 3) or (op == "replace" and i2 - i1 >= 4 and j2 - j1 <= (i2 - i1) / 2)
        issues.append({"kind": {"delete": "missing", "replace": "changed", "insert": "extra"}[op],
                       "expected": " ".join(w["token"] for w in exp[i1:i2]),
                       "heard": " ".join(w["token"] for w in got[j1:j2]), "at": at, "after": before, "lost": lost})
    cover = matched / len(exp)
    shown = sorted(issues, key=lambda x: not x["lost"])[:15]  # lost phrases first; the rest are in report.json
    for x in sorted(shown, key=lambda x: x["at"][0]):
        when = f"{x['at'][0]:.2f}-" + ("end" if x["at"][1] is None else f"{x['at'][1]:.2f}s")
        what = {"missing": f"missing \"{x['expected']}\"", "extra": f"extra \"{x['heard']}\"",
                "changed": f"\"{x['expected']}\" heard as \"{x['heard']}\""}[x["kind"]]
        near = f" (after \"{x['after']}\")" if x["after"] else ""
        rep.add("FAIL" if x["lost"] else "WARN", "words", f"at {when}: {what}{near}")
    if len(issues) > len(shown):
        rep.add("WARN", "words", f"{len(issues) - len(shown)} more differences in report.json")
    if issues:
        rep.add("INFO", "words", "for each line above, read the source transcript at that point: if it has the word "
                "and the final doesn't, a sound is covering it (move, shorten or lower it) or a cut clipped it; "
                "if the source is misheard too, it is the recognizer")
    msg = f"{matched}/{len(exp)} expected words heard ({cover:.0%})"
    rep.add("FAIL" if cover < 0.8 else "PASS" if not issues else "INFO", "words", msg)
    return {"coverage": round(cover, 3), "issues": issues, "pairs": pairs}


# ---------- masking ----------

def speech_band(path, rate=16000):
    return window_db(pcm(path, rate, "highpass=f=300,lowpass=f=4000"), rate)


def stems_match(final, voice, bed, rate=16000, win=0.1):
    """Speech-band level per window of voice + bed against the final's own audio, after one static gain.
    Returns (gain_db, [(start, end, worst_db)]) for spans off by more than STEM_MATCH_DB."""
    band = "highpass=f=300,lowpass=f=4000"
    f, v, b = (pcm(p, rate, band) for p in (final, voice, bed))
    n = min(len(f), len(v), len(b))
    fd, sd = window_db(f[:n], rate, win), window_db(v[:n] + b[:n], rate, win)
    live = (np.maximum(fd - fd.max(initial=-120), sd - sd.max(initial=-120)) > -50) & (np.maximum(fd, sd) > -70)
    if not live.any():
        return 0.0, []
    gain = float(np.median((fd - sd)[live]))
    off = np.where(live, np.abs(fd - sd - gain), 0)
    spans, i = [], 0
    while i < len(off):
        if off[i] > STEM_MATCH_DB:
            j = i
            while j + 1 < len(off) and off[j + 1] > STEM_MATCH_DB:
                j += 1
            spans.append((round(i * win, 2), round((j + 1) * win, 2), round(float(off[i:j + 1].max()), 1)))
            i = j + 1
        else:
            i += 1
    return gain, spans


def check_masking(final, final_dur, voice, bed, words, rep):
    if not (voice and bed):
        rep.add("INFO", "masking", "no stems: judged only by the word diff and confidence drops. Pass --voice and "
                "--bed (each the full length of the final) for a real check")
        drops = [(e, g) for e, g in words.get("pairs", []) if e.get("probability") is not None
                 and g["probability"] < 0.5 and e["probability"] - g["probability"] > 0.3]
        for e, g in drops:
            rep.add("WARN", "masking", f"at {g['start']:.2f}-{g['end']:.2f}s: \"{g['token']}\" confidence "
                    f"{e['probability']:.2f} in the source, {g['probability']:.2f} here: a sound may cover it")
        return {"stems": False, "drops": len(drops)}
    lens = [float(probe(p)["format"]["duration"]) for p in (voice, bed)]
    if any(abs(n - final_dur) > 0.1 for n in lens):
        rep.add("WARN", "masking", f"stems are {lens[0]:.2f}/{lens[1]:.2f} s, the final {final_dur:.2f} s: "
                "render them on the final's timeline or spans will be off")
    gain, off = stems_match(final, voice, bed)
    if off:
        where = ", ".join(f"{s:.1f}-{e:.1f}s ({d:.0f} dB)" for s, e, d in off[:5]) + (" ..." if len(off) > 5 else "")
        rep.add("FAIL", "masking", f"voice plus bed doesn't match the final's audio at {where}: stems from another "
                "mix? Mix the final from these stems")
    v, b = speech_band(voice), speech_band(bed)
    n = min(len(v), len(b))
    v, b = v[:n], b[:n]
    k = np.ones(6) / 6  # 0.3 s of energy: a phrase-level comparison, not syllable by syllable
    smooth = lambda d: 10 * np.log10(np.convolve(10 ** (d / 10), k, "same") + 1e-12)  # noqa: E731
    v, b = smooth(v), smooth(b)
    active = v > max(np.percentile(v, 95) - 20, -65)  # speaking: within 20 dB of the loudest speech (breaths sit about 25 under)
    if active.sum() * 0.05 < 0.5:
        rep.add("FAIL", "masking", f"the voice stem {voice.name} has no speech (silent or the wrong file); "
                "pass the voice as mixed. For Rail edits, assign cleaned dialogue to the video layer’s voice field")
        return {"stems": True, "voice_active_s": round(float(active.sum()) * 0.05, 2), "spans": [],
                "stems_gain_db": round(gain, 1), "stems_mismatch": off}
    margin = v - b
    spans, i = [], 0
    while i < n:
        if active[i] and margin[i] < MASK_WARN_DB:
            j = i
            while j + 1 < n and active[j + 1] and margin[j + 1] < MASK_WARN_DB:
                j += 1
            if (j - i + 1) * 0.05 >= MASK_MIN_S:
                worst = float(margin[i:j + 1].min())
                spans.append({"start": round(i * 0.05, 2), "end": round((j + 1) * 0.05, 2),
                              "worst_margin_db": round(worst, 1), "fail": worst < MASK_FAIL_DB})
            i = j + 1
        else:
            i += 1
    for s in spans:
        rep.add("FAIL" if s["fail"] else "WARN", "masking",
                f"at {s['start']:.2f}-{s['end']:.2f}s: the bed is " + (
                    f"{-s['worst_margin_db']:.0f} dB over" if s["worst_margin_db"] < 0 else
                    f"only {s['worst_margin_db']:.0f} dB under") + " the voice in the speech band; duck or move it")
    med = float(np.median(margin[active]))
    if not spans:
        rep.add("PASS", "masking", ("bed silent while the voice speaks" if med > 60 else
                f"voice clears the bed while speaking (median {med:.0f} dB in the speech band)") +
                ("" if off else f"; stems match the final ({gain:+.1f} dB)"))
    return {"stems": True, "median_margin_db": round(med, 1), "spans": spans, "stems_gain_db": round(gain, 1),
            "stems_mismatch": off}


# ---------- sheet ----------

def sheet(path, dur, fps, out, count=12, cols=6, width=240):
    font = ImageFont.load_default(size=22)
    last = max(0.0, dur - 1.0 / (fps or 30))
    times = [last * i / (count - 1) for i in range(count)]
    tiles = []
    with tempfile.TemporaryDirectory() as tmp:
        for k, t in enumerate(times):
            if k == count - 1:  # the true last frame: decode the tail, keep the final picture
                args = ["-sseof", "-1", "-i", str(path), "-update", "1", "-vf", f"scale={width}:-2",
                        f"{tmp}/last.png"]
                run(["ffmpeg", "-nostdin", "-v", "error", "-y", *args])
                im = Image.open(f"{tmp}/last.png").convert("RGB")
            else:
                png = run(["ffmpeg", "-nostdin", "-v", "error", "-ss", f"{t:.3f}", "-i", str(path), "-frames:v", "1",
                           "-vf", f"scale={width}:-2", "-f", "image2pipe", "-c:v", "png", "-"]).stdout
                im = Image.open(BytesIO(png)).convert("RGB")
            tiles.append((im, f"{t:.2f}s" + (" end" if k == count - 1 else "")))
    th = max(im.height for im, _ in tiles)
    rows = (len(tiles) + cols - 1) // cols
    canvas = Image.new("RGB", (cols * (width + 8) + 8, rows * (th + 40) + 8), (24, 24, 24))
    draw = ImageDraw.Draw(canvas)
    for k, (im, label) in enumerate(tiles):
        x, y = 8 + (k % cols) * (width + 8), 8 + (k // cols) * (th + 40)
        canvas.paste(im, (x, y))
        draw.text((x + 4, y + th + 6), label, fill=(240, 240, 240), font=font)
    out.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out, quality=88)


# ---------- main ----------

class Expect(argparse.Action):
    """--expect starts a source; each --keep after it belongs to that source."""
    def __call__(self, parser, ns, value, option=None):
        sources = getattr(ns, "expect", None) or []
        if option == "--expect":
            sources.append({"path": value, "keep": []})
        elif not sources or sources[-1]["path"].suffix.lower() != ".json":
            parser.error("--keep follows the --expect SOURCE_WORDS.json it belongs to")
        else:
            try:
                sources[-1]["keep"].append(keep_range(value))
            except argparse.ArgumentTypeError as e:
                parser.error(str(e))
        ns.expect = sources


def keep_range(text):
    try:
        a, b = (float(x) for x in text.split(":"))
    except ValueError:
        raise argparse.ArgumentTypeError(f"--keep takes IN:OUT in seconds, got {text!r}")
    if b <= a:
        raise argparse.ArgumentTypeError(f"--keep {text}: OUT must follow IN")
    return a, b


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("final", type=Path, help="the finished MP4")
    p.add_argument("-o", "--out", type=Path, required=True, help="folder for report.json and sheet.jpg")
    p.add_argument("--expect", type=Path, action=Expect, help="script .txt, or a words.py JSON of a source; "
                   "repeat per take, in the order the final plays them")
    p.add_argument("--keep", action=Expect, metavar="IN:OUT", help="source seconds kept from the --expect before it; "
                   "repeat in the order the final plays them")
    p.add_argument("--voice", type=Path, help="voice stem as mixed, full length of the final")
    p.add_argument("--bed", type=Path, help="music and effects stem as mixed, full length of the final")
    p.add_argument("--audio-intent", choices=("voice", "music", "silent"), default="voice",
                   help="expected mix from the rendered layers")
    p.add_argument("--platform", choices=sorted(PLATFORMS), default="instagram")
    p.add_argument("--model", default=str(MODEL_DIR) if MODEL_DIR.is_dir() else "small", help="Whisper model")
    p.add_argument("--no-words", action="store_true", help="skip transcription (words and confidence checks)")
    a = p.parse_args()
    if MISSING:
        sys.exit(f"check.py: {MISSING} is missing. Run: python3 tools/setup.py env")
    for f in (a.final, a.voice, a.bed, *[e["path"] for e in a.expect or []]):
        if f and not f.is_file():
            p.error(f"{f} is not a file")
    if bool(a.voice) != bool(a.bed):
        p.error("--voice and --bed go together")
    if not (shutil.which("ffmpeg") and shutil.which("ffprobe")):
        sys.exit("check.py: ffmpeg is missing (brew install ffmpeg)")
    rep = Report()
    if __package__:
        from .render_store import stamp
    else:
        from render_store import stamp
    output = stamp(a.final)
    facts = check_file(a.final, a.platform, rep)
    if "audio" in facts:
        if a.audio_intent == "silent":
            peak = loudness(a.final)["true_peak"]
            if math.isfinite(peak) and peak > -80:
                rep.add("FAIL", "levels", "The edit calls for silence but the export contains sound")
            else:
                rep.add("PASS", "levels", "Silent as intended")
        else:
            rep.data["levels"] = check_levels(a.final, a.voice if a.audio_intent == "voice" else None, rep)
    words = {"pairs": []}
    if "audio" in facts and a.no_words and a.expect:
        rep.add("FAIL", "words", "--expect given but --no-words skips the word check; drop --no-words")
    elif "audio" in facts and not a.no_words and (a.audio_intent == "voice" or a.expect):
        heard, err = transcribe(a.final, a.model)
        if err:
            rep.add("FAIL" if a.expect else "WARN", "words", f"not checked: {err}")
        else:
            words = check_words(heard, expected(a.expect) if a.expect else None, rep)
            rep.data["transcript"] = " ".join(w["text"] for w in heard)
            rep.data["heard"] = heard
    if "audio" in facts and a.audio_intent == "voice":
        rep.data["masking"] = check_masking(a.final, facts["duration"], a.voice, a.bed, words, rep)
    rep.data["words"] = {k: v for k, v in words.items() if k != "pairs"}
    a.out.mkdir(parents=True, exist_ok=True)
    look = f"look at {a.out / 'sheet.jpg'}; details in {a.out / 'report.json'}"
    if "fps" in facts:  # one video stream: there is a picture to sheet
        sheet(a.final, facts["duration"], float(Fraction(facts["fps"])) if facts["fps"] != "None" else 30,
              a.out / "sheet.jpg")
    else:
        look = f"no sheet (no single video stream); details in {a.out / 'report.json'}"
    if stamp(a.final) != output:
        p.error("The movie changed during verification. Check the new file again.")
    (a.out / "report.json").write_text(json.dumps({"file": str(a.final), "output": output, "platform": a.platform, "ok": not rep.failed,
                                                   "warnings": sum(x["level"] == "WARN" for x in rep.lines),
                                                   "facts": facts, "lines": rep.lines, **rep.data}, indent=1) + "\n")
    rep.summary(look)
    sys.exit(1 if rep.failed else 0)


if __name__ == "__main__":
    main()
