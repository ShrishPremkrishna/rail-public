"""Word timings for a clip, transcribed locally with faster-whisper. Fillers (um, uh, like) are kept.

  rail words SRC OUT.json [--text] [--language en] [--model DIR_OR_NAME] [--fetch]
  rail words SRC EXCERPT.json --at 12 --duration 5
  rail words --batch < jobs.json

Batch accepts an ordered array of {"source":"clip.mp4","output":"words.json"}.
Put priority clips first. Optional "inspectOnly":true checks existing data without
running recognition. Results are in request order. Check each status for failures.
Use distinct outputs for excerpts and full clips. A hidden .OUT.json.words receipt
tracks machine output. Edits and untracked transcripts are preserved.

SRC is any video or audio file (its first audio stream). OUT.json is
{"source", "language", "segments": [{"start", "end", "text", "words": [{"text", "start", "end", "probability"}]}]}
with times in seconds from the start of SRC. Low probability (< 0.5) marks a word worth listening to.
Uses models/small (python3 tools/setup.py speech puts it there). Nothing is downloaded unless you pass --fetch.
"""
import argparse
import json
import math
import os
import subprocess as sp
import sys
import tempfile
import time
from pathlib import Path

if __package__:
    from .provenance import digest, same_source, stamp
else:
    from provenance import digest, same_source, stamp

MODEL_DIR = Path(__file__).resolve().parents[1] / "models" / "small"
# Whisper tends to drop disfluencies; a prompt written with them makes it keep "um" and "uh".
FILLER_PROMPT = "Umm, let me think like, hmm... Okay, here's what I'm, like, thinking. Uh, so, you know, I mean."


def load_audio(src, rate=16000, at=0, duration=None):
    """First audio stream as mono float32 at `rate`."""
    import numpy as np
    seek = ["-ss", str(at)] if at else []
    limit = ["-t", str(duration)] if duration is not None else []
    r = sp.run(["ffmpeg", "-nostdin", "-v", "error", *seek, "-i", str(src), *limit, "-map", "0:a:0", "-ar", str(rate),
                "-ac", "1", "-f", "f32le", "-"], capture_output=True)
    if r.returncode or not r.stdout:
        raise SystemExit(f"words.py: no audio read from {src}: {r.stderr.decode(errors='replace').strip()[-200:]}")
    return np.frombuffer(r.stdout, dtype="<f4").copy()


def load_model(name, fetch=False, threads=4):
    try:
        from faster_whisper import WhisperModel
    except ImportError:
        raise SystemExit("words.py: faster-whisper is missing. Run: python3 tools/setup.py env")
    import logging
    import ctranslate2
    ctranslate2.set_log_level(logging.ERROR)  # hides an "experimental MPS backend" tip on every run
    try:
        return WhisperModel(str(name), device="cpu", compute_type="int8", cpu_threads=threads,
                            local_files_only=not fetch)
    except Exception as e:  # missing weights surface as several error types
        raise SystemExit(f"words.py: no Whisper model at {name}. Run: python3 tools/setup.py speech "
                         f"({type(e).__name__})")


def transcribe(src, model, language=None, at=0, duration=None):
    segments, info = model.transcribe(load_audio(src, at=at, duration=duration), language=language, word_timestamps=True,
                                      initial_prompt=FILLER_PROMPT, condition_on_previous_text=False)
    return {"source": Path(src).name, "language": info.language,
            "segments": [{"start": round(at + s.start, 3), "end": round(at + s.end, 3), "text": s.text.strip(),
                          "words": [{"text": w.word.strip(), "start": round(at + w.start, 3), "end": round(at + w.end, 3),
                                     "probability": round(w.probability, 3)} for w in s.words or []]}
                         for s in segments]}


def _receipt(output):
    path = output.with_name("." + output.name + ".words")
    if path.is_symlink():
        raise ValueError("Unsafe speech receipt path")
    if not path.exists():
        return path, {}
    data = json.loads(path.read_bytes())
    if not isinstance(data, dict) or data.get("schema") != 1:
        raise ValueError("Unknown speech receipt. Choose a new transcript path.")
    return path, data


def stale_timing(src, output):
    """True if a recorded transcript no longer matches the media. Never infer from mtime alone."""
    try:
        _, receipt = _receipt(Path(output))
        return bool(receipt) and not same_source(Path(src), receipt)
    except (OSError, ValueError):
        # Treat an unreadable or unsafe receipt as suspect without hiding other clips.
        return True


def _publish(output, receipt, data, metadata, before, src):
    # Stage both files. An interruption between replacements leaves a protected
    # untracked/edited transcript, never permission to overwrite an edit.
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        text = Path(stage) / "words"
        record = Path(stage) / "receipt"
        text.write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
        record.write_text(json.dumps({**metadata, "output": digest(text)}), encoding="utf-8")
        if stamp(src) != metadata["stamp"] or output.is_symlink() or (
                digest(output) if output.exists() else None) != before:
            raise ValueError("Source or transcript changed during recognition. Retry to check the new files.")
        if before is None:
            os.link(text, output)
        else:
            os.replace(text, output)
        os.replace(record, receipt)


def _process(src, out, inspect_only, settings, recognize):
    if not src.is_file():
        raise ValueError(f"{src.name} is not a file")
    if out.is_symlink() or src.resolve() == out.resolve():
        raise ValueError("Choose a separate, local transcript file.")
    receipt, old = _receipt(out)
    before = digest(out) if out.exists() else None
    stale = False
    if before is not None:
        if not old:
            # No trustworthy provenance. Never overwrite manually supplied timings.
            data = json.loads(out.read_bytes())
            if not isinstance(data, dict) or not isinstance(data.get("segments"), list):
                raise ValueError("Existing file is not a transcript. Choose another output.")
            if data.get("source") and data["source"] != src.name:
                return "stale", "Source name differs. Existing transcript preserved."
            return "untracked", "Existing transcript preserved. Check timing against the source."
        stale = not same_source(src, old)
        corrected = before != old.get("output")
        if stale and (corrected or inspect_only):
            return "stale", "Source changed. Timing is stale. Preserved transcript. Transcribe to a new file."
        if old.get("range") != settings["range"]:
            return "error", "Existing transcript covers a different range. Choose another output."
        if corrected:
            edited = json.loads(out.read_bytes())
            if not isinstance(edited, dict) or not isinstance(edited.get("segments"), list):
                return "error", "Edited transcript preserved. Check its segments before use."
            return "corrected", "Using edited transcript."
        if not stale and (inspect_only or old.get("settings") == settings):
            return "cached", ""
    if inspect_only:
        return "missing", "No transcript."
    out.parent.mkdir(parents=True, exist_ok=True)
    metadata = {"schema": 1, "source": src.name, "stamp": stamp(src), "sha256": digest(src),
                "range": settings["range"], "settings": settings}
    data = recognize(src)
    _publish(out, receipt, data, metadata, before, src)
    return "transcribed", "Source changed. Replaced stale machine timing." if stale else ""


def batch(jobs, *, model, language=None, fetch=False, threads=4, at=0, duration=None):
    """Run sequentially with a single lazy model. A failure on one input doesn't discard the rest."""
    start = time.monotonic()
    if not isinstance(jobs, list) or not jobs:
        raise ValueError("Expected a nonempty array of speech jobs")
    if not (0 <= at < math.inf and (duration is None or 0 < duration < math.inf) and 1 <= threads <= 32):
        raise ValueError("Choose a nonnegative start, positive duration and 1–32 threads")
    weights = Path(model) / "model.bin"
    settings = {"tool": digest(Path(__file__)), "model": Path(model).name,
                "weights": stamp(weights)[:2] if weights.is_file() else None,
                "language": language, "threads": threads, "range": [at, duration]}
    result = {"model_loads": 0, "transcriptions": 0, "cache_hits": 0, "results": []}
    recognizer = failure = None

    def recognize(src):
        nonlocal recognizer, failure
        if failure:
            raise ValueError(failure)
        if recognizer is None:
            result["model_loads"] += 1
            try:
                recognizer = load_model(model, fetch, threads)
            except (SystemExit, Exception) as err:
                failure = str(err)
                raise ValueError(failure) from err
        result["transcriptions"] += 1
        return transcribe(src, recognizer, language, at, duration)

    outputs = {}
    for job in jobs:
        try:
            if not isinstance(job, dict) or set(job) - {"source", "output", "inspectOnly"}:
                raise ValueError("Expected source, output and optional inspectOnly")
            src, out = Path(job["source"]), Path(job["output"])
            if outputs.setdefault(out.resolve(), src) != src:
                raise ValueError("Choose a distinct transcript output per source.")
            status, message = _process(src, out, job.get("inspectOnly", False), settings, recognize)
        except (Exception, SystemExit) as err:
            status, message = "error", str(err)[-300:]
        result["results"].append({"status": status, "message": message})
        if status in ("cached", "corrected", "untracked"):
            result["cache_hits"] += 1
    result["elapsed_ms"] = round(1000 * (time.monotonic() - start))
    return result


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("source", nargs="?", type=Path, help="video or audio file")
    p.add_argument("output", nargs="?", type=Path, help="JSON to write")
    p.add_argument("--batch", action="store_true", help="read an ordered array of jobs from stdin")
    p.add_argument("--at", type=float, default=0, help="start in seconds on the source clock")
    p.add_argument("--duration", type=float, help="excerpt length in seconds")
    p.add_argument("--text", action="store_true", help="also print the plain transcript")
    p.add_argument("--language", help="language code such as en; default auto-detect")
    p.add_argument("--model", default=str(MODEL_DIR) if MODEL_DIR.is_dir() else "small",
                   help="local model folder or a faster-whisper name (default models/small)")
    p.add_argument("--fetch", action="store_true", help="allow downloading model weights")
    p.add_argument("--threads", type=int, default=4, help="CPU threads (default 4)")
    a = p.parse_args()
    if a.batch:
        if a.source or a.output or a.text:
            p.error("--batch reads jobs from stdin and returns JSON")
    elif not a.source or not a.output:
        p.error("Specify both SOURCE and OUTPUT, or use --batch")
    elif not a.source.is_file():
        p.error(f"{a.source} is not a file")
    try:
        jobs = json.load(sys.stdin) if a.batch else [{"source": a.source, "output": a.output}]
        report = batch(jobs, model=a.model, language=a.language, fetch=a.fetch, threads=a.threads,
                       at=a.at, duration=a.duration)
    except ValueError as err:
        p.error(str(err))
    if a.batch:
        print(json.dumps(report))
        return
    row = report["results"][0]
    if row["status"] in ("error", "stale"):
        sys.exit(row["message"])
    data = json.loads(a.output.read_bytes())
    n = sum(len(s.get("words") or []) for s in data["segments"])
    if a.text:
        print(" ".join(s["text"] for s in data["segments"]))
    print(f"{row['status']}: {n} words, language {data.get('language','?')} -> {a.output} {row['message']}",
          file=sys.stderr)


if __name__ == "__main__":
    main()
