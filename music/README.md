# Background music

The public repository contains the catalog only. Use a licensed local copy at the listed path or supply your own music. Pick what fits the tone, start it under the hook, and duck it under speech (see `recipes.md`). Put the track's credit line in the delivery note.

Search `index.json` with `jq` (`mood`, `energy` low/medium/high, `bpm`, `duration` in seconds, `suits`):

```bash
jq -r '.assets[] | select(.mood | test("humorous"; "i")) | "\(.file)\t\(.energy)\t\(.suits)"' music/index.json
jq -r '.assets[] | select(.energy == "low" and .duration >= 90) | "\(.file)\t\(.bpm) bpm\t\(.mood)"' music/index.json
jq -r '.assets[] | select(.title == "Carefree") | .attribution' music/index.json
```

- **Optional `tracks/`**: 39 tracks by Kevin MacLeod (incompetech.com), the most reused free music on YouTube and in short-form comedy. CC BY 4.0: free in monetized videos, edits allowed, **credit required** in the description or caption.
- **Catalog only** (`links` in `index.json`): 18 popular creator tracks (NCS, Bensound, YouTube Audio Library, LAKEY INSPIRED, Purrple Cat). Their terms allow using them in videos but not redistributing the file, so they aren't committed. Download from the source link when an edit needs one and keep it in the project folder, not in git.
- Never add commercial songs or YouTube rips here.

## Credit line

Put this in the post description, caption or end credits, with the title filled in:

```
"Title" Kevin MacLeod (incompetech.com)
Licensed under Creative Commons: By Attribution 4.0
https://creativecommons.org/licenses/by/4.0/
```

Each track's exact line is its `attribution` field in `index.json`. MacLeod's tracks are registered in YouTube Content ID. A claim is released once the credit is in the description.

## Tracks

| Track | Mood | Energy | BPM | Length | Suits |
|---|---|---|---|---|---|
| Sneaky Snitch | Bouncy, Dark, Humorous, Mysterious | medium | 87 | 2:16 | sneaky / caught-in-the-act comedy, pranks, 'plan going wrong' bits |
| Monkeys Spinning Monkeys | Bouncy, Bright, Humorous, Uplifting | high | 144 | 2:05 | silly chaos, pets, kids, fails, absurd montages |
| Fluffing a Duck | Bouncy, Bright, Humorous | medium | 122 | 1:07 | goofy fails, awkward moments, cartoonish comedy |
| Investigations | Humorous, Mysterious | medium | 94 | 1:33 | detective / 'let's find out' reveals, product teardowns, mystery hooks |
| Local Forecast - Elevator | Bouncy, Bright, Grooving | medium | 82 | 3:09 | waiting, awkward silence, deadpan, tutorials |
| Wallpaper | Bouncy, Bright, Calming, Uplifting | low | 92 | 3:40 | upbeat vlogs, day-in-the-life, explainers |
| Scheming Weasel (faster version) | Dark, Humorous, Eerie, Bouncy | high | 168 | 1:29 | mischief, sneaking snacks, pranks |
| Carefree | Bouncy, Bright, Calming, Uplifting | low | 96 | 3:25 | feel-good vlogs, travel, cooking, wholesome moments |
| Pixel Peeker Polka - faster | Bouncy, Bright, Humorous | high | 144 | 3:21 | fast silly montages, speedruns, chaotic comedy |
| Spazzmatica Polka | Bouncy, Bright, Humorous | high | 140 | 1:36 | frantic comedy, sped-up chaos, meme edits |
| Cipher | Bright, Grooving, Uplifting | high | 150 | 3:51 | tech, coding, gaming, energetic tutorials |
| Hitman | Action, Dark, Driving, Epic, Intense | high | 76 | 3:20 | dramatic tension, 'it's about to go down', action trailers |
| Amazing Plan | Bouncy, Dark | medium | 129 | 1:26 | villain-plan / scheming comedy, heist bits |
| Meatball Parade | Humorous, Bright, Bouncy | high | 150 | 3:24 | zany comedy, food, circus-like chaos |
| Volatile Reaction | Action, Aggressive, Dark, Intense | high | 155 | 2:45 | intense action, sports highlights, hype |
| Easy Lemon | Bright, Calming, Relaxed | low | 82 | 2:06 | calm explainers, tutorials, product demos |
| Itty Bitty 8 Bit | Bouncy, Bright | medium | 108 | 3:13 | retro gaming, nerdy tech, pixel-art edits |
| Pixelland | Bouncy, Humorous | high | 230 | 3:53 | retro gaming, fast 8-bit energy |
| Cold Funk | Calming, Grooving, Relaxed | low | 112 | 4:48 | chill grooves, cooking, montage b-roll |
| Life of Riley | Bright, Relaxed, Uplifting | low | 102 | 3:55 | relaxed vlogs, travel, lifestyle |
| Merry Go | Bouncy, Bright, Humorous | medium | 132 | 2:00 | playful kids/pets, whimsical moments |
| Run Amok | Action, Bouncy, Bright, Humorous | high | 148 | 1:47 | chase scenes, chaotic sports or pets |
| Dreamy Flashback | Bouncy, Bright, Mystical | medium | 110 | 2:06 | flashbacks, 'back in my day', dreamy memories |
| Sneaky Adventure | Humorous, Mysterious | medium | 107 | 1:13 | tiptoeing, sneaky comedy, quick bits |
| Funkorama | Grooving, Uplifting | medium | 101 | 3:21 | funky montages, dance, cooking |
| Jaunty Gumption | Bouncy, Bright, Humorous, Uplifting | high | 146 | 1:58 | upbeat quirky explainers, kids, DIY |
| Breaktime | Bouncy, Humorous | medium | 84 | 2:06 | silent-film style comedy, slapstick |
| Lobby Time | Calming, Grooving, Relaxed | medium | 128 | 3:13 | waiting, hold music, deadpan |
| Move Forward | Bouncy, Bright, Humorous, Uplifting | medium | 111 | 1:09 | quick upbeat transitions, short intros |
| Five Armies | Action, Aggressive, Dark, Driving, Epic, Intense | high | 238 | 2:35 | epic battles, sports hype, dramatic trailers |
| Bossa Antigua | Bright, Grooving, Relaxed | low | 70 | 4:43 | cafe, cooking, relaxed lifestyle |
| Gymnopedie No. 1 | Calming, Relaxed, Uplifting | low | 77 | 3:07 | melancholy, reflective, emotional or ironic-sad edits |
| Canon in D Major | Relaxed, Somber, Uplifting | low | 80 | 5:55 | weddings, sentimental, emotional montages |
| Hustle | Bouncy, Bright, Driving | medium | 120 | 2:00 | productivity, workouts, getting-things-done |
| Marty Gots a Plan | Humorous, Bouncy, Mysterious | high | 140 | 2:48 | scheming comedy, mischief |
| Kool Kats | Grooving, Mysterious | medium | 113 | 3:20 | cool reveals, retro swagger, noir comedy |
| Thatched Villagers | Bouncy, Bright | medium | 95 | 4:05 | medieval / fantasy, gaming, cozy rural |
| Inspired | Bright, Relaxed, Calming, Uplifting | low | 120 | 4:46 | motivational, inspiring, achievement montages |
| Heartwarming | Bouncy, Bright, Uplifting | medium | 82 | 1:11 | wholesome moments, kind acts, cute endings |

## Catalog only

| Track | Artist | Mood | Energy | Suits | License | Source |
|---|---|---|---|---|---|---|
| On & On (feat. Daniel Levi) | Cartoon, Jéja | Floating, uplifting | medium | nostalgic montages, travel, gaming highlights | NCS usage policy (free for independent creators with credit; no standalone redistribution) | [link](https://ncs.io/OnAndOn) |
| Heroes Tonight (feat. Johnning) | Janji | Epic, melodic house | high | hype edits, sports, gaming montages | NCS usage policy (see above) | [link](https://ncs.io/HeroesTonight) |
| Invincible | DEAF KEV | Melodic dubstep | high | gaming, extreme sports | NCS usage policy | [link](https://ncs.io/Invincible) |
| Sky High | Elektronomia | Electro house, bright | high | upbeat montages, travel | NCS usage policy | [link](https://ncs.io/SkyHigh) |
| Mortals (feat. Laura Brehm) | Warriyo | Trap, dramatic | high | dramatic edits, transformations | NCS usage policy | [link](https://ncs.io/Mortals) |
| My Heart | Different Heaven, EH!DE | Dubstep, emotional | high | gaming, emotional hype | NCS usage policy | [link](https://ncs.io/MyHeart) |
| Royalty | Egzod, Maestro Chives, Neoni | Trap, mysterious | high | edits, glow-ups, sports (viral on Reels/Shorts) | NCS usage policy | [link](https://ncs.io/Royalty) |
| Cradles | Sub Urban | Mysterious, dark pop | medium | eerie/odd reveals, meme edits | NCS usage policy | [link](https://ncs.io/Cradles) |
| Dreamer | Alan Walker | Dreamy house | medium | travel, nostalgic montages | NCS usage policy | [link](https://ncs.io/Dreamer) |
| Blank | Disfigure | Dubstep | high | gaming, intros | NCS usage policy | [link](https://ncs.io/Blank) |
| Ukulele | Benjamin Tissot (Bensound) | Happy, light | medium | feel-good vlogs, kids, cooking | Bensound free license (credit + per-use license code; no redistribution of the file) | [link](https://www.bensound.com/royalty-free-music/track/ukulele) |
| Cute | Benjamin Tissot (Bensound) | Soft, mellow | low | pets, babies, calm wholesome clips | Bensound free license (see above) | [link](https://www.bensound.com/royalty-free-music/track/cute) |
| Better Days | LAKEY INSPIRED | Chill lofi hip hop | low | study, vlogs, chill b-roll | Artist's free-with-credit terms on SoundCloud; not cleared for redistributing the file | [link](https://soundcloud.com/lakeyinspired/better-days) |
| Blue Skies | Silent Partner | Bright, cheerful | medium | vlogs, tutorials | YouTube Audio Library terms (use in your videos; standalone distribution forbidden) | [link](https://www.youtube.com/audiolibrary) |
| We Are One | Vexento | Uplifting electronic | high | gaming, montages | YouTube Audio Library terms (see above) | [link](https://www.youtube.com/audiolibrary) |
| Adventures | A Himitsu | Bright, adventurous | high | travel, intros | YouTube Audio Library terms (see above) | [link](https://www.youtube.com/audiolibrary) |
| Good For You | THBD | Upbeat pop | high | vlogs, lifestyle | YouTube Audio Library terms (see above) | [link](https://www.youtube.com/audiolibrary) |
| Purrple Cat lofi catalog (e.g. Bookworm, Time to Think) | Purrple Cat | Cozy lofi | low | study, cozy, night vlogs, aesthetic edits | CC BY 4.0 (Self Releases); artist asks that originals not be re-uploaded, so kept as a link | [link](https://purrplecat.com/) |
