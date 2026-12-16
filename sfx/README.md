# Sound effects

Two sets. Meme sounds are the default; the CC0 set is the fallback and suits subtle beats.

- **`meme/`**: 323 recognizable meme and reaction clips (vine boom, bruh, emotional damage...), each at −16 LUFS with silence trimmed. The audio is local only, installed by `python3 tools/setup.py meme-sfx --accept-rights` after the user agrees to the rights note (see [meme/README.md](meme/README.md)). Catalog: `meme/index.json`.
- **This folder**: 27 Kenney effects (pops, swooshes, dings, hits), CC0: free for anything, no credit needed. Catalog: `index.json`; licenses in `LICENSES/`.

**If `meme/` has no audio** (a fresh clone): offer the meme-sfx pack to the user, with its rights note, before building the sound design. Don't silently skip meme sounds. Use the CC0 set if they say no.

## The moment → the sound

| Moment | Meme (`meme/`) | CC0 |
|---|---|---|
| Reveal, punchline, hard cut | `vine-boom`, `instagram-thud`, `taco-bell-bong` | `punch-heavy`, `thud` |
| Fail, letdown | `bruh-sound-effect`, `roblox-oof`, `windows-error-sound`, `price-is-right-losing-horn`, `gta-v-wasted` | `wrong-buzz`, `error-blip` |
| Confusion | `huh-cat-meme`, `asian-meme-huh` | `question-hmm` |
| Shock | `emotional-damage-meme`, `dun-dun-dunnnnnnnn`, `fbi-open-up` | `glass-shatter` |
| Hit, bonk | `bonk-meme`, `doge-bonk`, `metal-pipe-clang-short` | `punch-medium`, `metal-clang`, `bell-bonk` |
| Awkward pause | `awkward-silence-crickets-chirping-meme`, `awkward-moment` | `tin-clunk` |
| Win, hype | `mlg-air-horn`, `dj-air-horn`, `lets-go-meme`, `owen-wilson-wow` | `ding-success` |
| Sad, mock pity | `sad-violin`, `meme-violin-sad-violin` | |
| Time skip | `a-few-moments-later-spongebob` | `swoosh-expand` |
| Ending | `directed-by-robert-b-weide`; beds: `to-be-continued-jojo`, `curb-your-enthusiasm-theme` | `bell-ring-long` |
| Text or sticker pops in, UI tap | | `pop-soft`, `pop-pluck`, `click` |

There is no vinyl record scratch in either set; `dj-stop` (meme) or `scratch-stop` (CC0) come closest. Spoken catchphrases are tagged `speech-meme`; many are non-English, so pick them by title.

## Rules

- **Land it on the frame of the event**: the reveal, the impact, the cut. Check the frame with `tools/look.py --at`.
- **Never on top of a word.** Put it in a gap between words, or the word gets buried (a benchmark edit lost a phrase under an explosion). `tools/check.py` flags masking.
- **3–6 per 30–60 s reel.** Each one should land a beat; drop any that delays the payoff.
- **Stingers under 10 s.** Clips with `"bed": true` (over 10 s) are songs and music beds, not hits; use one only on purpose and duck it like music.
- **Level:** aim for about −20 LUFS per stinger (the voice sits at −14), so `volume=-4dB` on a meme clip (all are −16 LUFS) and `volume=(−20 − lufs)dB` on a CC0 one. Then run `tools/check.py`, which flags a sound that covers speech.
- Use the original recording at its original pitch; no pitch-shifted or "bass boosted" versions unless asked.
- Skip clips marked `"vulgar": true` unless the user asks for them (they aren't installed by default).

## Search

```bash
# meme stingers for a moment tag (shock, fail, reveal, impact, confused, laugh, victory, sad, suspense, transition...)
jq -r '.sounds[] | select((.vulgar or .bed) | not) | select(.when | index("fail")) | "\(.file)\t\(.duration)s\t\(.use)"' sfx/meme/index.json
# any word in title, use or tags
jq -r --arg q 'boom' '.sounds[] | select(.vulgar | not) | select("\(.title) \(.use) \(.when | join(" "))" | test($q; "i")) | "\(.file)\t\(.title)"' sfx/meme/index.json
# CC0 by tag
jq -r '.sounds[] | select(.when | index("transition")) | "\(.file)\t\(.lufs) LUFS\t\(.use)"' sfx/index.json
```

Credit: none needed for the CC0 set (optional: "Sound effects by Kenney (www.kenney.nl), CC0").
