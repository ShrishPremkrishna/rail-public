# Recipes

FFmpeg snippets for the things that are easy to get wrong. Each was run on a Mac (Homebrew FFmpeg 9.1, which has no `zscale`, `drawtext`, `subtitles` or `rubberband`) against iPhone footage. Times are seconds; `30` is the frame rate, so change it to yours.

## Is this clip HDR or rotated?

```bash
ffprobe -v error -select_streams v:0 -show_entries stream=width,height,color_transfer:stream_side_data=rotation -of compact take.MOV
```
`color_transfer=arib-std-b67` is iPhone HDR (HLG). Read raw, it looks grey and washed out. `rotation=-90` is normal for a phone: FFmpeg turns the picture upright by itself, so don't add `transpose`. iPhone files also carry a second, spatial audio track (`apple_apac`), so always map `0:a:0`.

## HDR (HLG) to normal SDR video

This chain matched Apple's own SDR export within 2-3 levels of 255. `tools/look.py` and `tools/captions.py` use the same chain.
```bash
LIN="min(maxval\,maxval*1.13*if(lte(val/maxval\,0.5)\,pow(val/maxval\,2)/3\,(exp((val/maxval-0.55991073)/0.17883277)+0.28466892)/12))"
GAM="maxval*pow(val/maxval\,1/2.4)"
HLG="scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r=$LIN:g=$LIN:b=$LIN,colorchannelmixer=rr=1.6605:rg=-0.5876:rb=-0.0728:gr=-0.1246:gg=1.1329:gb=-0.0083:br=-0.0182:bg=-0.1006:bb=1.1187,lutrgb=r=$GAM:g=$GAM:b=$GAM"
SDR="setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709,scale=1440:2560:out_color_matrix=bt709:out_range=tv,format=yuv420p"
ffmpeg -i take.MOV -map 0:v:0 -map 0:a:0 -vf "$HLG,$SDR" -c:v libx264 -crf 12 -c:a copy take-sdr.mp4
```
Trap: `-color_trc bt709` style output flags were ignored here and the file stayed tagged HLG. Set the tags with `setparams` inside the filter. In the cut below, an HDR take's pieces start `[{i}:v:0]{HLG},trim=...` and end `...setsar=1,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709[v{k}]`.

## Cut the takes from their keep-lists, reframing at cuts and ramping speed

Clean each whole take first (`python3 tools/voice.py P/inputs/A.MOV P/work/A-voice.wav`), then propose its keep-list from the audio (`python3 tools/cut.py plan P/inputs/A.MOV --voice P/work/A-voice.wav --words P/transcripts/inputs/A.json -o P/work/A-keep.json`, with `--beat T:0.6` where an effect or photo enters). Edit the JSON by hand: delete ranges for weaker retakes and outros, and for a speed ramp split a range into a few constant-speed pieces (`{"clip": ..., "in": 9.2, "out": 15.4, "speed": 2}`): video `setpts=(PTS-STARTPTS)/S`, voice `atempo=S`, which keeps pitch, never one `setpts` expression.

Picture and voice are cut with the same frame numbers, so A/V sync holds by construction. Cutting the cleaned voice, not the camera audio, keeps the noise floor from jumping at joins. A 10 ms fade at each join stops clicks. The crop comes from the 4K original before scaling, so a 1.10 punch-in loses no sharpness. The crop changes at a cut only if the last change was at least 1 s before: pieces of 4-5 frames each changing the crop flicker.

```python
import json, subprocess
FPS, SR = 30, 48000
takes = [("inputs/A.MOV", "work/A-voice.wav", "work/A-keep.json"),   # in the order the cut plays them
         ("inputs/B.MOV", "work/B-voice.wav", "work/B-keep.json")]
X, Y = .5, .35   # where the 1.10 window sits, 0..1 (.5 = centre): choose so the eyes land about 1/3 down
pieces = [(i, round(r["in"] * FPS), round(r["out"] * FPS), r.get("speed", 1))
          for i, (_, _, keep) in enumerate(takes) for r in json.load(open(keep))]
g, ins, t, last, z = [], "", 0.0, -9.0, 1.10
for k, (i, a, b, s) in enumerate(pieces):
    joined = k and pieces[k - 1][0] == i and pieces[k - 1][2] == a   # continues the previous piece
    nxt = k + 1 < len(pieces) and pieces[k + 1][0] == i and pieces[k + 1][1] == b
    if not joined and t - last >= 1:                                  # reframe at a cut, at most once a second
        z, last = (1.00 if z > 1 else 1.10), t
    g.append(f"[{i}:v:0]trim=start_frame={a}:end_frame={b},setpts=(PTS-STARTPTS)/{s},"
             f"crop=iw/{z}:ih/{z}:(iw-ow)*{X}:(ih-oh)*{Y},scale=1440:2560:flags=lanczos,setsar=1[v{k}]")
    d = (b - a) / FPS / s
    g.append(f"[{len(takes) + i}:a]atrim=start_sample={a * SR // FPS}:end_sample={b * SR // FPS},"
             f"asetpts=PTS-STARTPTS,atempo={s}" + ("" if joined else ",afade=t=in:d=0.01")
             + ("" if nxt else f",afade=t=out:st={d - 0.01:.4f}:d=0.01") + f"[a{k}]")
    ins, t = ins + f"[v{k}][a{k}]", t + d
g.append(f"{ins}concat=n={len(pieces)}:v=1:a=1[cv][ca];[cv]fps={FPS}[v];[ca]asplit[a][voice]")
open("work/cut.txt", "w").write(";\n".join(g))
inputs = [x for c, _, _ in takes for x in ("-i", c)] + [x for _, v, _ in takes for x in ("-i", v)]
subprocess.run(["ffmpeg", "-v", "error", "-y", *inputs, "-/filter_complex", "work/cut.txt",
                "-map", "[v]", "-map", "[a]", "-c:v", "libx264", "-crf", "12", "-preset", "veryfast", "-c:a", "pcm_s16le",
                "work/cut.mov", "-map", "[voice]", "work/cut-voice.wav"], check=True)
```
Run it from `P`. Frame numbers, not seconds, so cuts land on frames (frame `k` is `k/30` s); `cut.py plan` already snaps to the clip's frames. Check the joins with `tools/look.py work/cut.mov work/sheet.jpg --at ...`. Transcribe `cut-voice.wav` for captions: its clock is the cut's. To place a photo, effect or caption hide, find where a source moment lands: `python3 tools/cut.py map work/A-keep.json work/B-keep.json --at "A.MOV@6.4"` (keep files in play order).

## Finish: photo, captions, music ducked under speech, a sound effect, stems, final level, Instagram encode

Three steps: mix the audio into two stems, measure them, then encode the picture with the stems summed, one static gain and a limiter. The final's audio is made from the stems themselves, so `tools/check.py` can tie them to it.
```bash
python3 tools/captions.py cut-words.json --video cut.mov -o caps --hide 2.2:3.4   # no captions while the photo shows
cat > mix.txt <<'EOF'
[0:a]aformat=sample_rates=48000:channel_layouts=stereo,asplit=3[voice][key][fxkey];
[1:a]aformat=sample_rates=48000:channel_layouts=stereo,volume=-16dB[music];
[music][key]sidechaincompress=threshold=0.05:ratio=4:attack=10:release=800[duck];
[2:a]aformat=sample_rates=48000:channel_layouts=stereo,adelay=1500:all=1,volume=-6dB[sfx];
[sfx][fxkey]sidechaincompress=threshold=0.015:ratio=20:attack=2:release=120[sfxd];
[duck][sfxd]amix=inputs=2:normalize=0:duration=first,atrim=0:6[bed]
EOF
ffmpeg -i cut.mov -i music/tracks/TRACK.mp3 -i sfx/EFFECT.ogg -/filter_complex mix.txt \
  -map "[voice]" voice-stem.wav -map "[bed]" bed-stem.wav
I=$(ffmpeg -nostats -i voice-stem.wav -i bed-stem.wav -filter_complex "amix=inputs=2:normalize=0,ebur128" -f null - 2>&1 \
  | awk '$1=="I:"{v=$2} END{print v}')
GAIN=$(python3 -c "print(round(-14 - $I, 2))")   # one static gain to -14 LUFS
cat > finish.txt <<EOF
[2:v:0]scale=1152:1280:force_original_aspect_ratio=decrease[p];
[0:v][p]overlay=(W-w)/2:(H-h)/2:enable='between(t,2.2,3.4)'[vp];
[vp][1:v]overlay=format=auto,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709,format=yuv420p[v];
[3:a][4:a]amix=inputs=2:normalize=0:duration=first,volume=${GAIN}dB,alimiter=limit=-1.5dB:level=0:latency=1[a]
EOF
ffmpeg -i cut.mov -safe 0 -f concat -i caps/captions.ffconcat -i photo.jpg -i voice-stem.wav -i bed-stem.wav \
  -/filter_complex finish.txt \
  -map "[v]" -map "[a]" -c:v libx264 -profile:v high -preset medium -crf 17 -pix_fmt yuv420p -r 30 \
  -c:a aac -b:a 256k -ar 48000 -movflags +faststart final.mp4
```
- **Photo:** centred with no border, from 2.2 to 3.4 s, fitted inside 80% of the width and 50% of the height (1152x1280) with its own aspect. `[2:v:0]` because phone JPEGs carry a thumbnail as a second stream.
- **Captions:** `-safe 0` is required, because the `.ffconcat` sets a frame rate per image. Without it FFmpeg refuses the file, and dropping that option makes the captions one frame late. `--video` makes the caption track exactly as long as the cut. If the caption track runs longer, the output gains extra frames.
- **Music:** `volume=-16dB` sets the bed's level. `sidechaincompress` takes `[music][speech]` in that order and dropped this bed 5-10 dB under speech. `release=800` holds it down through the 250 ms trimmed pauses; at `release=350` it jumped up in each one and failed the masking check. Keep `normalize=0` on every `amix`, because the default quietly halves each input. Replace `atrim=0:6` with the cut's length.
- **Sound effect:** `adelay` is in milliseconds (1500 = 1.5 s on the cut's clock, from `tools/cut.py map`). `all=1` delays both channels. Measured onset: 1.500 s. Land it in a kept beat (`cut.py plan --beat`); the second `sidechaincompress` pushes its tail far under the voice when speech starts again, so a long effect can't cover the next words. A breath in the beat counts as voice in `tools/check.py`'s masking check: on one, a vine boom failed it, so pick a clean pause.
- **Stems:** `voice-stem.wav` and `bed-stem.wav` (music plus effects) are the mix before the final gain. Pass them to `tools/check.py final.mp4 -o check --voice voice-stem.wav --bed bed-stem.wav`. It fails stems that don't add up to the final, so after any change to the mix, write them again and encode from them.
- **Final level:** one static gain to -14 LUFS, then `alimiter` at -1.5 dB. `level=0` stops it turning the mix back up to 0 dB, and `latency=1` keeps it in sync with the picture. On iPhone footage this gave -14.0 LUFS and a true peak under -1 dBTP after the AAC encode.
- **Encode:** 1440x2560, H.264 High, yuv420p, BT.709 tags, CRF 17, AAC 48 kHz, `+faststart` (see `export.md` for the platform numbers). Use `-r` set to the footage's real rate. Confirm with `ffprobe -v error -show_entries stream=codec_name,profile,width,height,pix_fmt,color_transfer,r_frame_rate,sample_rate -of compact final.mp4`.

## A 5-second sample from the real pipeline

Make the stems and `finish.txt` as above, then run the exact encode with `-ss` and `-t` placed after the inputs, so they trim the output:
```bash
ffmpeg -i cut.mov -safe 0 -f concat -i caps/captions.ffconcat -i photo.jpg -i voice-stem.wav -i bed-stem.wav \
  -/filter_complex finish.txt -map "[v]" -map "[a]" -ss 12 -t 5 \
  -c:v libx264 -profile:v high -preset medium -crf 17 -pix_fmt yuv420p -r 30 -c:a aac -b:a 256k -ar 48000 -movflags +faststart sample.mp4
```
Trap: `-ss` before an `-i` shifts only that input, so the captions, photo and effects land at the wrong times. The output-side form decodes from the start and keeps every input on the same clock. It matched the final frame for frame.
