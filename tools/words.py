"""Word timings for a clip, transcribed locally with faster-whisper. Fillers (um, uh, like) are kept.

  python3 tools/words.py SRC OUT.json [--text] [--language en] [--model DIR_OR_NAME] [--fetch]

SRC is any video or audio file (its first audio stream). OUT.json is
{"source", "language", "segments": [{"start", "end", "text", "words": [{"text", "start", "end", "probability"}]}]}
with times in seconds from the start of SRC. Low probability (< 0.5) marks a word worth listening to.
Uses models/small (python3 tools/setup.py speech puts it there). Nothing is downloaded unless you pass --fetch.
"""
import argparse
import json
import shutil
import subprocess as sp
import sys
from pathlib import Path

MODEL_DIR = Path(__file__).resolve().parents[1] / "models" / "small"
# Whisper tends to drop disfluencies; a prompt written with them makes it keep "um" and "uh".
FILLER_PROMPT = "Umm, let me think like, hmm... Okay, here's what I'm, like, thinking. Uh, so, you know, I mean."


def load_audio(src, rate=16000):
    """First audio stream as mono float32 at `rate`."""
    import numpy as np
    r = sp.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(src), "-map", "0:a:0", "-ar", str(rate),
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


def transcribe(src, model, language=None):
    segments, info = model.transcribe(load_audio(src), language=language, word_timestamps=True,
                                      initial_prompt=FILLER_PROMPT, condition_on_previous_text=False)
    return {"source": Path(src).name, "language": info.language,
            "segments": [{"start": round(s.start, 3), "end": round(s.end, 3), "text": s.text.strip(),
                          "words": [{"text": w.word.strip(), "start": round(w.start, 3), "end": round(w.end, 3),
                                     "probability": round(w.probability, 3)} for w in s.words or []]}
                         for s in segments]}


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("source", type=Path, help="video or audio file")
    p.add_argument("output", type=Path, help="JSON to write")
    p.add_argument("--text", action="store_true", help="also print the plain transcript")
    p.add_argument("--language", help="language code such as en; default auto-detect")
    p.add_argument("--model", default=str(MODEL_DIR) if MODEL_DIR.is_dir() else "small",
                   help="local model folder or a faster-whisper name (default models/small)")
    p.add_argument("--fetch", action="store_true", help="allow downloading model weights")
    p.add_argument("--threads", type=int, default=4, help="CPU threads (default 4)")
    a = p.parse_args()
    if not a.source.is_file():
        p.error(f"{a.source} is not a file")
    if not shutil.which("ffmpeg"):
        sys.exit("words.py: ffmpeg is missing (brew install ffmpeg)")
    data = transcribe(a.source, load_model(a.model, a.fetch, a.threads), a.language)
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")
    n = sum(len(s["words"]) for s in data["segments"])
    if a.text:
        print(" ".join(s["text"] for s in data["segments"]))
    print(f"{n} words, language {data['language']} -> {a.output}", file=sys.stderr)


if __name__ == "__main__":
    main()
