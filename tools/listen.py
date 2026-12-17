"""Extract a playable mono WAV and report levels and quiet intervals on the source clock."""
import argparse
from array import array
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import wave


def levels(path, at):
    """Measure exactly what the user can play. Quiet needn't mean a speech pause."""
    with wave.open(str(path), "rb") as audio:
        rate = audio.getframerate()
        pcm = array("h", audio.readframes(audio.getnframes()))
    if sys.byteorder != "little":
        pcm.byteswap()
    if not pcm:
        raise ValueError("No playable samples in this range.")

    def db(value):
        return f"{20 * math.log10(value / 32768):.1f}" if value else "-inf"

    def rms(block):
        return math.sqrt(sum(s*s for s in block) / len(block))

    def stamp(index):
        return f"{at + index / rate:.3f}s"

    step = rate // 20
    quiet, start = [], None
    for i in range(0, len(pcm) + step, step):
        if i < len(pcm) and rms(pcm[i:i+step]) < 32768 * 0.01:
            if start is None:
                start = i
        elif start is not None:
            end = min(i, len(pcm))
            if end - start >= rate // 5:
                quiet.append(f"{stamp(start)}–{stamp(end)}")
            start = None
    windows = [f"{stamp(i)} {db(rms(pcm[i:i+rate]))}" for i in range(0, len(pcm), rate)]
    return [
        f"Measured {stamp(0)}–{stamp(len(pcm))} mono. RMS {db(rms(pcm))} dBFS, peak {db(max(map(abs, pcm)))} dBFS.",
        "Quiet intervals (< -40 dBFS RMS for ≥0.2s, 50ms windows): " + (", ".join(quiet) or "none"),
        "RMS by second (dBFS): " + ", ".join(windows),
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--at", type=float, default=0)
    parser.add_argument("--duration", type=float, default=10)
    a = parser.parse_args()
    if not (0 <= a.at < math.inf and 0 < a.duration <= 60 and a.source.is_file()):
        parser.error("Choose a local input, a start time and up to 60 seconds")
    a.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(suffix=".wav", dir=a.output.parent) as tmp:
        p = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-ss", str(a.at),
                            "-i", a.source.resolve(), "-t", str(a.duration), "-map", "0:a:0",
                            "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", tmp.name],
                           capture_output=True, text=True)
        if p.returncode or os.stat(tmp.name).st_size < 100:
            sys.exit("No playable audio in this range. " + p.stderr[-240:])
        report = levels(tmp.name, a.at)
        try:
            os.link(tmp.name, a.output)
        except FileExistsError:
            sys.exit("Output already exists. Choose a new excerpt path.")
        print(a.output)
        print(*report, sep="\n")


if __name__ == "__main__":
    main()
