"""Clean a voice take: high-pass, gentle stationary denoise, even loudness. Use it when you want cleaned dialogue.

  python3 tools/voice.py SRC OUT.wav [--target -14] [--reduce 12] [--highpass 80] [--no-compress]

Process the whole continuous take once, then cut from OUT. A denoiser restarted at each cut shifts
the room tone at the joins. SRC is any video or audio file (its first audio stream).
OUT is a 48 kHz mono 24-bit WAV.

Steps (no adaptive leveling: the noise profile and gains are fixed for the whole take):
  1. high-pass at 80 Hz (rumble, handling noise)
  2. stationary denoise: the noise spectrum is measured once from the quietest 10% of the take,
     then each frequency is lowered by up to 12 dB where it sits near that noise (--reduce 6 is lighter)
  3. a gentle fixed compressor, 2:1 on loud syllables only (4 dB above the target), so a take sits evenly
  4. one static gain to -14 LUFS, the voice level a -14 LUFS final mix needs under a ducked bed
  5. a peak limiter at -1.5 dBTP, only on peaks that would cross it (phone takes often need 5-7 dB)
Prints before/after loudness, true peak, loudness range and noise floor (quietest 10% of 50 ms windows).
"""
import argparse
import json
import os
import tempfile
import re
import shutil
import subprocess as sp
import sys
from pathlib import Path

if __package__:
    from .provenance import digest, same_source, stamp, validate_voice, voice_record
else:
    from provenance import digest, same_source, stamp, validate_voice, voice_record

try:
    import numpy as np
except ImportError:  # reported after --help is handled
    np = None

RATE = 48000


def ff(args, data=None):
    r = sp.run(["ffmpeg", "-nostdin", "-hide_banner", *args], input=data, capture_output=True)
    if r.returncode:
        sys.exit(f"voice.py: ffmpeg failed: {r.stderr.decode(errors='replace').strip()[-300:]}")
    return r


def pipe(x, af):
    """Run a mono float32 signal through an ffmpeg audio filter chain."""
    raw = ["-f", "f32le", "-ar", str(RATE), "-ac", "1"]
    out = ff([*raw, "-i", "-", "-af", af, *raw, "-"], x.astype("<f4").tobytes()).stdout
    return np.frombuffer(out, "<f4").copy()


def stats(x):
    """Integrated LUFS, true peak dBTP, loudness range LU, noise floor dBFS."""
    raw = ["-f", "f32le", "-ar", str(RATE), "-ac", "1"]
    log = ff(["-nostats", *raw, "-i", "-", "-af", "ebur128=peak=true", "-f", "null", "-"],
             x.astype("<f4").tobytes()).stderr.decode(errors="replace")
    num = lambda pat: float(re.findall(pat, log)[-1].replace("inf", "nan"))  # noqa: E731
    n = RATE // 20
    rms = np.sqrt(np.mean(x[: len(x) // n * n].reshape(-1, n).astype(np.float64) ** 2, axis=1))
    rms = rms[rms > 1e-9]
    return {"lufs": num(r"I:\s+(-?[\d.]+|-?inf) LUFS"), "peak": num(r"Peak:\s+(-?[\d.]+|-?inf) dBFS"),
            "lra": num(r"LRA:\s+(-?[\d.]+) LU"),
            "floor": float(20 * np.log10(np.percentile(rms, 10))) if len(rms) else float("nan")}


def denoise(x, reduce_db=12.0, n=2048, hop=512):
    """Stationary spectral gate: one noise profile for the take, smoothed gains, at most reduce_db."""
    if reduce_db <= 0 or len(x) < n * 4:
        return x
    win = np.hanning(n + 1)[:-1].astype(np.float32)
    pad = np.concatenate([np.zeros(n), x, np.zeros(n + hop)]).astype(np.float32)
    frames = np.lib.stride_tricks.sliding_window_view(pad, n)[::hop] * win
    spec = np.fft.rfft(frames, axis=1)
    db = 10 * np.log10(spec.real ** 2 + spec.imag ** 2 + 1e-12)
    level = db.mean(1)
    inner = level[n // hop:-(n // hop) - 1]                # leave out the zero padding
    quiet = db[n // hop:-(n // hop) - 1][inner <= np.percentile(inner, 10)]
    threshold = quiet.mean(0) + quiet.std(0)               # noise mean + 1 std, per frequency
    keep = np.clip((db - threshold) / 6, 0, 1)             # fully kept 6 dB above the threshold
    k = np.ones(5) / 5                                     # smooth ~50 ms and ~120 Hz against musical noise
    keep = np.apply_along_axis(lambda c: np.convolve(c, k, "same"), 0, keep)
    keep = np.apply_along_axis(lambda r: np.convolve(r, k, "same"), 1, keep)
    floor = 10 ** (-reduce_db / 20)
    frames = np.fft.irfft(spec * (floor + (1 - floor) * keep), n, axis=1) * win
    out = np.zeros(len(pad), np.float64)
    norm = np.zeros(len(pad), np.float64)
    for i, f in enumerate(frames):                         # overlap-add
        out[i * hop:i * hop + n] += f
        norm[i * hop:i * hop + n] += win ** 2
    return (out / np.maximum(norm, 1e-8))[n:n + len(x)].astype(np.float32)


def db_gain(x, db):
    return x * np.float32(10 ** (db / 20))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("source", type=Path, help="video or audio file with the voice")
    p.add_argument("output", type=Path, help="WAV to write")
    p.add_argument("--target", type=float, default=-14.0, help="integrated loudness, LUFS (default -14)")
    p.add_argument("--reduce", type=float, default=12.0, help="most noise reduction, dB (default 12; 0 = off)")
    p.add_argument("--highpass", type=float, default=80.0, help="high-pass Hz (default 80; 0 = off)")
    p.add_argument("--no-compress", action="store_true", help="skip the gentle compressor")
    p.add_argument("--peak", type=float, default=-1.5, help="peak ceiling, dBFS (default -1.5)")
    reuse = p.add_mutually_exclusive_group()
    reuse.add_argument("--reuse", action="store_true", help="reuse verified results and preserve user-edited files")
    reuse.add_argument("--check", action="store_true", help="verify a generated track without writing anything")
    a = p.parse_args()
    if np is None:
        sys.exit("voice.py: numpy is missing. Run: python3 tools/setup.py env")
    if not a.source.is_file():
        p.error(f"{a.source} is not a file")
    if a.output.is_symlink() or a.source.resolve() == a.output.resolve():
        p.error("Choose a separate, local output file.")
    settings = {k: getattr(a, k) for k in ("highpass", "target", "peak", "reduce", "no_compress")}
    settings["tool"] = digest(Path(__file__))
    try:
        if a.check:
            validate_voice(a.source, a.output, require_record=True)
            return
        receipt, old = voice_record(a.output)
        prior_output = stamp(a.output) if a.output.exists() else None
        if a.reuse and prior_output:
            if not old or digest(a.output) != old.get("output"):
                p.error(f"Preserved untracked or modified {a.output.name}. Choose another output.")
            if same_source(a.source, old) and old.get("settings") == settings:
                print(f"Reused verified dialogue at {a.output}")
                return
    except (ValueError, OSError) as e:
        p.error(str(e))
    source_stamp = stamp(a.source)
    if not shutil.which("ffmpeg"):
        sys.exit("voice.py: ffmpeg is missing (brew install ffmpeg)")
    raw = ff(["-v", "error", "-i", str(a.source), "-map", "0:a:0", "-ac", "1", "-ar", str(RATE),
              "-f", "f32le", "-"]).stdout
    x = np.frombuffer(raw, "<f4").copy()
    if len(x) < RATE // 2 or not np.any(x):
        sys.exit(f"voice.py: {a.source} has no usable audio (silent or under 0.5 s)")
    before = stats(x)
    if a.highpass > 0:
        x = pipe(x, f"highpass=f={a.highpass:g}")
    x = denoise(x, a.reduce)
    x = db_gain(x, a.target - stats(x)["lufs"])
    if not a.no_compress:
        thr = 10 ** ((a.target + 4) / 20)
        x = pipe(x, f"acompressor=threshold={thr:.5f}:ratio=2:attack=15:release=250:detection=rms")
    lim = 10 ** ((a.peak - 0.3) / 20)  # sample-peak limit, with room for true-peak overshoot
    limited = 0.0
    for _ in range(6):  # static gain to the target; limit only the peaks that would cross the ceiling
        now = stats(x)
        if abs(now["lufs"] - a.target) <= 0.2 and now["peak"] <= a.peak:
            break
        x = db_gain(x, a.target - now["lufs"])
        peak = stats(x)["peak"]
        if peak > a.peak:
            limited = max(limited, peak - a.peak)
            x = pipe(x, f"alimiter=limit={lim:.5f}:attack=3:release=60:level=0:latency=1")
    after = stats(x)
    a.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=a.output.parent) as tmp:
        track, record = Path(tmp) / "clean.wav", Path(tmp) / "receipt"
        ff(["-v", "error", "-y", "-f", "f32le", "-ar", str(RATE), "-ac", "1", "-i", "-",
            "-c:a", "pcm_s24le", str(track)], x.astype("<f4").tobytes())
        record.write_text(json.dumps({"schema": 1, "source": a.source.name, "stamp": source_stamp,
                                      "sha256": digest(a.source), "settings": settings, "output": digest(track)}))
        if stamp(a.source) != source_stamp or a.output.is_symlink() or (
                stamp(a.output) if a.output.exists() else None) != prior_output:
            p.error("Source or output changed during cleaning. Retry with the current media.")
        if prior_output is None:
            os.link(track, a.output)
        else:
            os.replace(track, a.output)
        os.replace(record, receipt)
    print(f"{'':12}{'before':>9}{'after':>9}")
    for key, label, unit in [("lufs", "loudness", "LUFS"), ("peak", "true peak", "dBTP"),
                             ("lra", "range", "LU"), ("floor", "noise floor", "dBFS")]:
        print(f"{label:12}{before[key]:9.1f}{after[key]:9.1f}  {unit}")
    print(f"noise floor under the voice: {before['lufs'] - before['floor']:.1f} dB before, "
          f"{after['lufs'] - after['floor']:.1f} dB after; loudest peaks limited by {limited:.1f} dB -> {a.output}")


if __name__ == "__main__":
    main()
