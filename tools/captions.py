"""Burn-in captions in the default reel style: bold system sans, white with a soft shadow, a few words at a time,
centred on the line 4/7 down the frame. Writes one transparent overlay (PNGs sequenced by captions.ffconcat)
and prints the ffmpeg command that lays it over your video.

Simple route: transcribe the CUT voice track (python3 tools/words.py voice.wav words.json) so times are already
on the cut's clock, fix spellings in the JSON's "text" fields, then:
  python3 tools/captions.py words.json --video cut.mp4 -o caps
Input is a tools/words.py JSON or a cue list [{"start","end","text"}] in seconds on the captioned video's clock.
Show the style first: python3 tools/captions.py words.json --sample clip.mov@3.5 sample.jpg"""
import argparse
from fractions import Fraction
import json
import math
from pathlib import Path
import re
import shlex
import shutil
import subprocess as sp
import sys

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps
    MISSING = None
except ImportError as e:  # reported after --help is handled
    MISSING = e.name

FONTS = ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
         "/Library/Fonts/Arial Bold.ttf", "C:/Windows/Fonts/arialbd.ttf",
         "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
         "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
         "/usr/share/fonts/dejavu-sans-fonts/DejaVuSans-Bold.ttf", "/System/Library/Fonts/Helvetica.ttc"]
SIZE = 0.058        # font size as a fraction of the frame width (84 px at 1440 wide, ~23 pt on a phone)
Y = 4 / 7           # vertical centre of the caption, as a fraction of the height from the top
GAP = 0.6           # a pause this long (s) always starts a new caption
HOLD = 0.7          # a caption stays up until the next one if the gap is shorter than this; else +0.2 s
WEAK = {"a", "an", "the", "to", "of", "and", "or", "but", "in", "on", "at", "for", "with", "my", "your", "our", "is", "i"}
PRONOUNS = {"it", "we", "you", "they", "he", "she", "this", "that"}
JOINS = {"and", "but", "so", "because", "then", "or", "when", "if", "which", "who"}
# iPhone HLG to SDR BT.709, matched against Apple's own SDR export (about 2-3 levels of 255 apart).
_LIN = ("min(maxval\\,maxval*1.13*if(lte(val/maxval\\,0.5)\\,pow(val/maxval\\,2)/3\\,"
        "(exp((val/maxval-0.55991073)/0.17883277)+0.28466892)/12))")
_GAM = "maxval*pow(val/maxval\\,1/2.4)"
HLG_TO_SDR = (f"scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r={_LIN}:g={_LIN}:b={_LIN},"
              "colorchannelmixer=rr=1.6605:rg=-0.5876:rb=-0.0728:gr=-0.1246:gg=1.1329:gb=-0.0083:br=-0.0182"
              f":bg=-0.1006:bb=1.1187,lutrgb=r={_GAM}:g={_GAM}:b={_GAM}")


def load_font(path, px):
    for p in [path] if path else FONTS:
        if p and Path(p).is_file():
            font = ImageFont.truetype(p, px)
            try:  # San Francisco and other variable fonts: Bold, display optical size
                axes = {a["name"]: a for a in font.get_variation_axes()}
                font.set_variation_by_axes([{b"Weight": 700, b"Optical Size": a["maximum"]}.get(n, a["default"])
                                            for n, a in axes.items()])
            except (OSError, AttributeError):
                pass
            return font
    sys.exit(f"Font not found: {path}" if path else "No bold sans font found; pass --font FILE.ttf")


def load(path):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if isinstance(data, dict) and "segments" in data:
        return [{"text": w["text"], "start": float(w["start"]), "end": float(w["end"])}
                for s in data["segments"] for w in s.get("words", []) if w["text"].strip()], True
    cues = data.get("cues", data) if isinstance(data, dict) else data
    return [{"text": c["text"].strip(), "start": float(c["start"]), "end": float(c["end"])} for c in cues], False


def group(words, max_words):
    """Words to cues: split at punctuation and pauses, then into chunks of <= max_words."""
    phrases, cur = [], []
    for w in words:
        if cur and w["start"] - cur[-1]["end"] >= GAP:
            phrases.append(cur)
            cur = []
        cur.append(w)
        if re.search(r"[.?!,;:]$|[-–—]$", w["text"]):
            phrases.append(cur)
            cur = []
    phrases += [cur] if cur else []
    low = lambda w: w["text"].lower().strip(" .,?!;:\"'")

    def cost(ph, a, b):  # chunk ph[a:b]
        c = 3 + 0.5 * (max_words - (b - a)) ** 2 + 3 * (b - a == 1 < len(ph))
        if b < len(ph):
            nxt, last = ph[b]["text"].strip(), ph[b - 1]["text"].strip()
            c += 5 * (low(ph[b - 1]) in WEAK) + (low(ph[b - 1]) in PRONOUNS) - 1.5 * (low(ph[b]) in JOINS)
            c += 20 * (ph[b]["text"][:1] in ",.'%") + 7 * (low(ph[b]) == "of") + 3 * (last[:1].isupper() and nxt[:1].isupper())  # 'kind of', names
        return c

    chunks = []
    for ph in phrases:  # fewest, most even chunks that don't end on 'the', 'to', 'and'...
        best = [(0, 0)] + [(math.inf, 0)] * len(ph)
        for b in range(1, len(ph) + 1):
            best[b] = min((best[a][0] + cost(ph, a, b), a) for a in range(max(0, b - max_words), b))
        cuts, b = [], len(ph)
        while b:
            cuts.append(b)
            b = best[b][1]
        chunks += [ph[a:b] for a, b in zip([0] + cuts[::-1], cuts[::-1])]
    cues = []
    for k, ch in enumerate(chunks):
        nxt = chunks[k + 1][0]["start"] if k + 1 < len(chunks) else math.inf
        end = nxt if nxt - ch[-1]["end"] < HOLD else ch[-1]["end"] + 0.2
        text = re.sub(r"[.,;:]+$", "", "".join(w["text"] if w["text"][:1] in " ,.'%" else " " + w["text"]
                                               for w in ch).strip())
        cues.append({"start": ch[0]["start"], "end": end, "text": text})
    return cues


def render(text, w, h, font, y=Y):
    """A transparent WxH frame with the caption drawn on it."""
    draw = ImageDraw.Draw(Image.new("L", (1, 1)))
    lines = []
    # Authored line breaks are part of a cue. Wrap each line to the safe width.
    for row in text.splitlines():
        line = ""
        for word in row.split():
            trial = f"{line} {word}".strip()
            if line and draw.textlength(trial, font=font) > 0.84 * w:
                lines.append(line)
                line = word
            else:
                line = trial
        lines.append(line)
    px = font.size
    asc, desc = font.getmetrics()
    lh = round(px * 1.2)
    top = round(h * y - (lh * (len(lines) - 1) + asc + desc) / 2)
    mask = Image.new("L", (w, h), 0)
    md = ImageDraw.Draw(mask)
    for i, ln in enumerate(lines):
        md.text((w / 2, top + i * lh), ln, font=font, fill=255, anchor="mt")
    shadow = mask.filter(ImageFilter.GaussianBlur(px * 0.09)).point(lambda v: min(255, int(v * 1.25)))
    edge = mask.filter(ImageFilter.MaxFilter(3 if px < 90 else 5))
    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    out.paste((0, 0, 0, 110), (0, round(px * 0.04)), shadow)  # soft drop shadow
    out.paste((0, 0, 0, 150), (0, 0), edge)                    # thin dark edge
    out.paste((255, 255, 255, 255), (0, 0), mask)
    return out


def hide(cues, spans):
    out = []
    for c in cues:
        pieces = [(c["start"], c["end"])]
        for a, b in spans:
            pieces = [p for s, e in pieces for p in ((s, min(e, a)), (max(s, b), e)) if p[1] - p[0] > 1e-6]
        out += [{**c, "start": s, "end": e} for s, e in pieces]
    return out


def build(cues, out, size, fps, font, y, total=None):
    out.mkdir(parents=True, exist_ok=True)
    w, h = size
    frame = lambda t: round(t * fps)
    Image.new("RGBA", (w, h), (0, 0, 0, 0)).save(out / "blank.png")
    seq, drawn, cursor, made = [], [], 0, {}
    emit = lambda name, frames: seq.append([name, frames])

    for c in sorted(cues, key=lambda c: c["start"]):
        a, b = max(frame(c["start"]), cursor), min(frame(c["end"]), total or math.inf)
        if b <= a:
            continue
        if a > cursor:
            emit("blank.png", a - cursor)
        if c["text"] not in made:
            made[c["text"]] = f"c{len(made):04d}.png"
            render(c["text"], w, h, font, y).save(out / made[c["text"]], optimize=True)
        emit(made[c["text"]], b - a)
        drawn.append({"start": round(float(a / fps), 4), "end": round(float(b / fps), 4),
                      "frames": [a, b], "text": c["text"]})
        cursor = b
    if total is None or total > cursor:  # end on blank; with --video, exactly at the video's last frame
        emit("blank.png", (total or cursor + 1) - cursor)
    seq[-1][1] -= 1  # the last file plays for one frame of its own
    lines = ["ffconcat version 1.0"]
    for name, frames in seq:
        if frames:  # a zero-frame entry has no duration and the demuxer would guess one, running the track long
            lines += [f"file {name}", f"option framerate {fps}", f"duration {float(frames / fps):.6f}"]
    lines += [f"file {seq[-1][0]}", f"option framerate {fps}"]
    (out / "captions.ffconcat").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (out / "cues.json").write_text(json.dumps(drawn, indent=1), encoding="utf-8")
    return drawn


def grab(src, t, w, h):
    """One upright SDR frame of a photo or video, cropped to fill WxH."""
    probe = json.loads(sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                               "stream=color_transfer", "-of", "json", str(src)], capture_output=True).stdout or "{}")
    trc = (probe.get("streams") or [{}])[0].get("color_transfer")
    vf = (HLG_TO_SDR + "," if trc == "arib-std-b67" else "") + \
        f"scale={w}:{h}:force_original_aspect_ratio=increase,crop={w}:{h},format=rgb24"
    r = sp.run(["ffmpeg", "-v", "error", "-nostdin", *(["-ss", str(t)] if t else []), "-i", str(src),
                "-frames:v", "1", "-vf", vf, "-f", "image2pipe", "-c:v", "png", "-"], capture_output=True)
    if not r.stdout:
        sys.exit(f"No frame from {src} at {t}s: {r.stderr.decode(errors='replace')[-300:]}")
    from io import BytesIO
    return Image.open(BytesIO(r.stdout)).convert("RGBA")


def hide_span(text):
    try:
        a, b = (float(x) for x in text.split(":"))
    except ValueError:
        raise ValueError(f"--hide takes A:B in seconds, like 2.2:3.2; got {text!r}")
    if b <= a:
        raise ValueError(f"--hide {text}: B must be after A")
    return a, b


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("input", nargs="?", help="tools/words.py JSON or cue list JSON")
    p.add_argument("-o", "--out", type=Path, help="output folder for the overlay")
    p.add_argument("--video", help="the video to caption: takes its size, frame rate and length (recommended)")
    p.add_argument("--size", default="1440x2560", help="frame size WxH without --video (default 1440x2560)")
    p.add_argument("--fps", default="30", help="frame rate without --video, e.g. 30 or 30000/1001 (default 30)")
    p.add_argument("--max-words", type=int, default=3, help="most words on screen at once (default 3)")
    p.add_argument("--hide", action="append", default=[], metavar="A:B", help="no captions from A to B s (repeatable)")
    p.add_argument("--font", help="font file (default San Francisco Bold, else Arial/Helvetica/DejaVu Bold)")
    p.add_argument("--y", type=float, default=Y, help=f"caption centre, fraction of height from top (default 4/7={Y:.3f})")
    p.add_argument("--sample", nargs=2, metavar=("SOURCE[@T]", "OUT.jpg"), help="one still to approve the style")
    p.add_argument("--text", help="caption text for --sample (default: the longest of the first 10 cues)")
    a = p.parse_args()
    if MISSING:
        sys.exit("captions.py needs Pillow: run python3 tools/setup.py env")
    try:
        spans = [hide_span(s) for s in a.hide]
    except ValueError as e:
        p.error(str(e))
    if (a.sample or a.video) and not shutil.which("ffmpeg"):
        sys.exit("captions.py needs ffmpeg and ffprobe on PATH (brew install ffmpeg)")
    w, h = map(int, a.size.lower().split("x"))
    fps, total = Fraction(a.fps), None
    if a.video:
        v = json.loads(sp.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                               "stream=width,height,r_frame_rate,duration:format=duration", "-of", "json", a.video],
                              capture_output=True).stdout or "{}")
        if not v.get("streams"):
            sys.exit(f"ffprobe could not read a video stream from {a.video}")
        st = v["streams"][0]
        w, h, fps = st["width"], st["height"], Fraction(st["r_frame_rate"])
        total = round(float(st.get("duration") or v["format"]["duration"]) * fps)
    font = load_font(a.font, round(SIZE * w))
    cues = []
    if a.input:
        items, is_words = load(a.input)
        cues = group(items, a.max_words) if is_words else items
    if a.sample:
        src, _, t = a.sample[0].rpartition("@") if "@" in a.sample[0] else (a.sample[0], "", "")
        text = a.text or (max(cues[:10], key=lambda c: len(c["text"]))["text"] if cues else "this is how captions look")
        still = grab(src, float(t) if t else 0, w, h)
        still.alpha_composite(render(text, w, h, font, a.y))
        Path(a.sample[1]).parent.mkdir(parents=True, exist_ok=True)
        still.convert("RGB").save(a.sample[1], quality=92)
        print(f"wrote {a.sample[1]}: \"{text}\" at y={a.y:.3f}, {font.size}px {Path(font.path).name}")
    if not a.out:
        if not a.sample:
            p.error("give -o DIR (overlay) and/or --sample SOURCE[@T] OUT.jpg")
        return
    if not cues:
        p.error("no captions: give a words or cue JSON")
    drawn = build(hide(cues, spans), a.out, (w, h), fps, font, a.y, total)
    f = a.out / "captions.ffconcat"
    print(f"{len(drawn)} captions, {drawn[0]['start']}s to {drawn[-1]['end']}s, at {fps} fps -> {a.out}/cues.json")
    print(f"Lay it over a {w}x{h} {fps} fps video" + ("" if a.video else " (pass --video CUT.mp4 to match its length)") + ":")
    print(f'ffmpeg -i {shlex.quote(a.video or "CUT.mp4")} -safe 0 -f concat -i {shlex.quote(str(f))} -filter_complex "[0:v][1:v]overlay=format=auto[v]" '
          '-map "[v]" -map 0:a? -c:a copy ... OUT.mp4')


if __name__ == "__main__":
    main()
