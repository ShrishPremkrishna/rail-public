# Defaults

What a reel looks and sounds like unless the user says otherwise. Tuned for Instagram Reels. Sizes are for a 1440x2560 frame (W = 1440, H = 2560); scale them for other sizes. Items marked **(ask)** are the user's to decide: ask if the prompt doesn't say.

## Story
- **Hook (ask).** The user's. If the prompt has none, ask for their idea. The first spoken word lands within 0.5 s of the start: no title card, logo or slow intro.
- **Ending (ask).** The user's. If they have none, propose the natural safe one: end on the last line that lands, drop casual outros ("but yeah", "anyway"), let the music tail out over 0.5-1 s.
- **B-roll and images (ask).** Ask whether to find them yourself ([broll.md](broll.md)). If yes, cut them in naturally: as a bridge between cuts or alone over a pause, 1-3 s each. Your call where.
- Use the user's wording verbatim for captions, titles and quotes they supply.

## Cuts
- Remove fillers: um, uh, er, ah, hmm; "like", "you know", "I mean", "so" only when they carry no meaning; false starts, stutters, repeated words and weaker retakes (keep the best take).
- Dead space: any pause over 300 ms. Trim it, keeping 100 ms before the next word and 150 ms after the last one, so a removed pause becomes about 250 ms. Never clip the start or end of a word: take cut points from the audio level, not from the recognizer's word times, which end about 0.1 s early and miss breaths (`tools/cut.py plan` does this). Where a sound effect or photo lands, leave a 0.4-0.7 s beat so the sound sits between words, not on them.
- Never cut a line the user said must stay. Agree any cut of real content in the outline first.

## Captions
- Instagram's "Classic" style: white, bold system sans (San Francisco on a Mac, Segoe UI on Windows, DejaVu Sans or similar on Linux). Never a serif.
- Up to 3 words per caption, one line (two only if a single word won't fit). Break at natural phrases. No current-word highlight, no bouncing, no emoji.
- Size: font size 0.058 W (84 px at 1440 wide). Text stays inside the center 84% of the width.
- Legibility: a soft dark shadow and a thin dark edge. No box.
- `tools/captions.py` draws exactly this; use it rather than rebuilding the style.
- Position: the line's center at 4/7 of the height from the top (y about 1463), fixed for the whole video. If it covers a face in a shot, reframe the shot, not the caption.
- Timing: each caption appears on its first word and stays until the next caption, or until 200 ms after its last word when a pause follows.
- Fix recognizer mistakes (names, places, jargon) from context; ask if unsure.
- Hidden while a photo is on screen.

## Picture
- Reframe at every cut: alternate the crop between 1.00 and about 1.10 zoom (stay within 1.08-1.12), the face centered horizontally and the eyes in the upper half. At most one change per second: after a trimmed pause the pieces can be a few frames long, and changing on each one flickers. No animated zooms on talking shots unless asked.
- Photos: centered on the frame over the running footage, fitted inside 80% of W and 50% of H, original aspect, no border, outline, shadow, rounded corners or tilt. Hard cut in and out, at least 1.2 s on screen.
- Look: correct exposure and white balance only if they're off. No grade, no fake sharpening, mild denoise at most.
- On-screen text: none beyond captions unless asked. Reactions are real clips or photos, never emoji or stickers.

## Sound
- Voice cleanup always on (`tools/voice.py`): the voice at -14 LUFS, evened with fixed gain and a gentle compressor (no adaptive leveling), background noise lowered by up to 12 dB.
- Music when available. Choose a licensed local track from `music/index.json` or use a track the user supplies. Skip music if none is available. Under speech, duck it 15-20 dB below the voice (`tools/check.py` warns within 12 dB and fails within 6); in gaps over 1 s it may rise to about 10 dB below. Fade out 0.5-1 s at the end. CC BY tracks need the credit line from `index.json`.
- Sound effects: recognizable meme sounds first (`sfx/meme/` when it has them: Vine boom, bruh, emotional damage), else the CC0 set in `sfx/`. The original recording at its original pitch; trim only silence. 3-6 in a 30-60 s reel, on the hook, punchlines, reveals and photo entrances. Never on top of a word the viewer needs: land it in a gap or right after the punchline word. About 6 dB under the voice (levels in [sfx/README.md](sfx/README.md)), ducked like the music if speech resumes before it ends.
- Effects stay minimal: enough to keep attention, never over the top. More only if asked.
- Final mix: -14 LUFS integrated, true peak at or below -1 dBTP. Reach it with one static gain and a limiter at -1.5 dBTP (the AAC encode overshoots a little), not dynamic loudness leveling (it flattens builds and risers).

## Export
- 1440x2560, H.264, the footage's real frame rate up to 60. Full numbers and posting steps: [export.md](export.md).
- Encode the final from the original files, never from a preview, sample or earlier export.
