# RAIL: Reels AI Lab

Edit from a [native Mac app](macos/README.md) or a coding agent. Both use the same `projects/` folder, [editable versions](studio.md) and local rendering tools. For the app, set up the Python environment below, run `macos/scripts/build.sh` from a Git checkout, then open `macos/.dist/rail.app`.

RAIL turns a coding agent into a video editor for Instagram Reels and other short vertical video. It gives the agent a process to follow with you, sensible defaults, sound effects, music, export settings and a few small tools for transcripts, voice cleanup, captions and checks. The agent does the editing; RAIL keeps it from guessing.

## Start

1. Clone or download this folder.
2. Open it in an agent that can read files, run commands and view images, such as Claude Code, Codex or Gemini CLI. If it doesn't pick up the instructions on its own, say "Read AGENTS.md".
3. Tell it where your footage is and what you want (see below).

## First run: choose what to download

On first use the agent runs `python3 tools/setup.py`, tells you what's missing and asks once which packs to download. Nothing downloads without your yes.

- **env:** the Python packages the tools need (Pillow, faster-whisper, numpy).
- **speech:** a local speech model, about 460 MB, for word timings and checking every word is still audible.
- **meme-sfx:** a few hundred viral meme sounds, about 40 MB. These are clips people uploaded to myinstants, many from copyrighted shows, songs and games. Fine for private drafts; don't post or monetize a video with one unless you have the rights to that sound. Without them, the agent uses the free CC0 effects in `sfx/`.

## How to prompt for a great video

The agent can cut, caption and mix on its own. What it can't know is what you want the viewer to feel. The more of these you decide, the better the first cut:

- **Hook:** the first second. What line or moment stops the scroll?
- **Ending:** the last line or shot, and what the viewer is left with.
- **Captions:** keep the default, or say how they should look and read (exact wording counts: give it verbatim).
- **Photos:** what each one means and when it shows.
- **B-roll:** should the agent find extra footage and images itself, or use only yours?
- **Tone and sound effects:** funny, sincere, dry; meme sounds or none.
- **Music:** a track you have rights to use, or skip music.
- **Must stay / must go:** lines that can't be cut, or anything to drop.
- **Where it posts:** Instagram by default; say if it's TikTok, YouTube Shorts or elsewhere.

Template:

```
Make a reel from <folder or files>.
It's about <what happens, in one line>. A stranger should remember <the takeaway>.
Hook: <your opening line or moment, or "suggest one">.
Ending: <your last line or moment, or "suggest one">.
Captions: <default, or your style>. Photos: <what they mean, when they show>.
B-roll: <find it yourself / only my footage>.
Tone: <funny / sincere / ...>. Sound effects: <meme sounds / few / none>. Music: <mood or track, or "you pick">.
Keep: <lines that must stay>. Cut: <anything to drop>.
Posting to: <Instagram / TikTok / YouTube Shorts>.
```

Example:

```
Make a reel from ~/Movies/climbing (six clips of me on one route, and two photos).
It's about finally sending a route after three weeks of falling off the same move. A stranger
should remember that the fix was one small change of foot.
Hook: open on the fall at the crux, then "three weeks on this one move."
Ending: end on the top-out and my "finally."
Captions: default. Photos: the first is the route the first day, the second is my notebook; no captions over them.
B-roll: find a couple of short climbing-gym shots for the middle.
Tone: dry and funny. Sound effects: meme sounds on the falls, nothing else. Music: you pick.
Keep: the line where I explain the foot change. Cut: the "but yeah" at the end.
Posting to: Instagram.
```

## What happens next

The agent watches and transcribes your footage, tells you what it thinks the video is, and asks a few numbered questions with its recommended answers (reply like "1 yes, 2 b"). Before building it shows you a caption still on your own footage, a 5-second sample of the real edit, and an outline of the whole video. It builds the full video only after you say go, checks it (including that every kept word is still audible), and gives you the file, the credits and how to post it.

Want to skip the questions? Say "one-shot it" or "just make it". It will use the defaults and its own judgment, and tell you what it assumed.

## If you say nothing

The full list with numbers is in [defaults.md](defaults.md). In short:

- Captions in Instagram's Classic style: white bold sans, a few words at a time, a bit below the middle of the screen, hidden while a photo shows.
- Fillers (um, uh) and dead pauses cut, with a small buffer so cuts don't feel abrupt.
- The framing shifts a little at every cut.
- Photos centered, no border. No extra on-screen text.
- Voice cleaned up, background music when available, a few recognizable meme sound effects.
- Exported at 1440x2560, the highest quality Instagram takes.

## Notes

- Needs Python 3.10+ and FFmpeg. Everything else is an optional pack you choose on first run.
- Nothing leaves your computer because of RAIL: it doesn't upload or post anything. Your agent's provider may see the frames and text the agent reads; check its privacy terms.
- Your originals are never changed. Each video gets its own folder in `projects/` with copies of your clips (free clones on a Mac, full copies elsewhere), B-roll, transcripts and exports ([layout](projects/README.md)); Git ignores them.
- Past videos stay searchable, so you can reuse them: "use the crater shot from my museum reel". The agent finds it and asks before pulling it in.
- The public music catalog includes credits and source links only. Supply your own licensed tracks and include any required credit.
- License: [MIT](LICENSE) for the code and writing. Media keeps its own license (see `sfx/` and `music/`).
