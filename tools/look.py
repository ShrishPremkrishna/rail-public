"""A contact sheet of time-labelled frames from a video (or a photo), upright and tone-mapped from iPhone HDR.
  python3 tools/look.py cut.mp4 sheet.jpg                  12 frames spread over the video
  python3 tools/look.py cut.mp4 sheet.jpg --every 2        one frame every 2 s
  python3 tools/look.py cut.mp4 sheet.jpg --start 10 --duration 3   sample just seconds 10–13
  python3 tools/look.py cut.mp4 sheet.jpg --at 1.5 3.25    exact moments (seconds on the video's clock)"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from io import BytesIO
import json
import math
from pathlib import Path
import shutil
import subprocess as sp
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
    MISSING = None
except ImportError as e:  # reported after --help is handled
    MISSING = e.name

LONG_SIDE = 2000  # sheet's long side in px: enough detail for an agent to read, small enough to open fast
# iPhone HLG to SDR BT.709, matched against Apple's own SDR export (same chain as tools/captions.py).
_LIN = ("min(maxval\\,maxval*1.13*if(lte(val/maxval\\,0.5)\\,pow(val/maxval\\,2)/3\\,"
        "(exp((val/maxval-0.55991073)/0.17883277)+0.28466892)/12))")
_GAM = "maxval*pow(val/maxval\\,1/2.4)"
HLG_TO_SDR = (f"scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r={_LIN}:g={_LIN}:b={_LIN},"
              "colorchannelmixer=rr=1.6605:rg=-0.5876:rb=-0.0728:gr=-0.1246:gg=1.1329:gb=-0.0083:br=-0.0182"
              f":bg=-0.1006:bb=1.1187,lutrgb=r={_GAM}:g={_GAM}:b={_GAM}")


def probe(src):
    out = sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                  "stream=color_transfer,duration,nb_frames:format=duration", "-of", "json", str(src)],
                 capture_output=True, text=True)
    if out.returncode:
        sys.exit(f"ffprobe could not read {src}: {out.stderr.strip()[-300:]}")
    info = json.loads(out.stdout)
    s = (info.get("streams") or [{}])[0]
    dur = float(s.get("duration") or info.get("format", {}).get("duration") or 0)
    return dur, s.get("color_transfer") == "arib-std-b67"


def frame(src, t, hdr, box):
    vf = (HLG_TO_SDR + "," if hdr else "") + f"scale={box}:{box}:force_original_aspect_ratio=decrease,format=rgb24"
    seek = ["-ss", f"{t:.3f}"] if t > 0 else []  # -ss on a photo, even 0, returns nothing
    r = sp.run(["ffmpeg", "-v", "error", "-nostdin", *seek, "-i", str(src), "-frames:v", "1",
                "-vf", vf, "-f", "image2pipe", "-c:v", "png", "-"], capture_output=True)
    return Image.open(BytesIO(r.stdout)).convert("RGB") if r.stdout else None


def sheet(src, out, times, cols=None):
    dur, hdr = probe(src)
    end = max(0.0, dur - 0.05)
    times = [min(max(0.0, t), end) if dur else 0.0 for t in times]
    with ThreadPoolExecutor(4) as pool:
        frames = list(pool.map(lambda t: frame(src, t, hdr, 1000), times))
    if not any(frames):
        sys.exit(f"No frames decoded from {src}")
    w, h = next(f.size for f in frames if f)
    n = len(times)
    cols = cols or max(1, min(n, round(math.sqrt(n * h / w))))
    rows = math.ceil(n / cols)
    gap = 4
    scale = min((LONG_SIDE - (cols - 1) * gap) / (cols * w), (LONG_SIDE - (rows - 1) * gap) / (rows * h))
    tw, th = max(1, round(w * scale)), max(1, round(h * scale))
    img = Image.new("RGB", (cols * (tw + gap) - gap, rows * (th + gap) - gap), "#111")
    draw = ImageDraw.Draw(img)
    font = ImageFont.load_default(size=max(14, th // 14))
    for i, (f, t) in enumerate(zip(frames, times)):
        x, y = (i % cols) * (tw + gap), (i // cols) * (th + gap)
        if f:
            img.paste(f.resize((tw, th)), (x, y))
        label = f"{t:.2f}s" if f else f"{t:.2f}s: no frame"
        l, top, r, b = draw.textbbox((x + 6, y + 6), label, font=font)
        draw.rectangle((l - 4, top - 3, r + 4, b + 3), fill=(0, 0, 0))
        draw.text((x + 6, y + 6), label, fill=(255, 230, 0), font=font)
    Path(out).parent.mkdir(parents=True, exist_ok=True)
    img.save(out, quality=88)
    return img.size, dur, hdr


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("video")
    p.add_argument("out", help="sheet image, e.g. sheet.jpg")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--at", nargs="+", type=float, metavar="T", help="exact times in seconds")
    g.add_argument("--every", type=float, metavar="S", help="one frame every S seconds")
    g.add_argument("--count", type=int, default=12, help="frames spread evenly over the video (default 12)")
    p.add_argument("--start", type=float, default=0, help="sample from this second")
    p.add_argument("--duration", type=float, help="sample up to this many seconds")
    p.add_argument("--cols", type=int, help="columns (default: whatever makes the sheet squarest)")
    a = p.parse_args()
    if a.at and (a.start or a.duration is not None):
        p.error("Choose exact times or a start and duration")
    if not (0 <= a.start < math.inf and (a.duration is None or 0 < a.duration < math.inf)):
        p.error("Choose a nonnegative start and positive duration")
    if a.every is not None and not 0 < a.every < math.inf:
        p.error("--every takes seconds above 0")
    if MISSING:
        sys.exit("look.py needs Pillow: run python3 tools/setup.py env")
    if not shutil.which("ffmpeg"):
        sys.exit("look.py needs ffmpeg on PATH (brew install ffmpeg)")
    dur, _ = probe(a.video)
    if a.start and a.start >= dur:
        p.error("Start is outside the video")
    span = min(dur - a.start, a.duration or dur)
    if a.at:
        times = a.at
    elif a.every is not None:
        times = [a.start + i * a.every for i in range(max(1, math.ceil(span / a.every)))]
    else:
        n = max(1, a.count)
        times = [a.start + span * (i + 0.5) / n for i in range(n)] if span > 0.1 else [a.start]  # a photo: one frame
    size, dur, hdr = sheet(a.video, a.out, times, a.cols)
    print(f"wrote {a.out} ({size[0]}x{size[1]}): {len(times)} frames of {dur:.2f}s"
          + (f", sampled {a.start:.3f}s–{a.start + span:.3f}s" if a.start or a.duration else "")
          + (", tone-mapped from HDR" if hdr else ""))


if __name__ == "__main__":
    main()
