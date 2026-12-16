# Meme sounds (local only)

`index.json` is the catalog (committed). The audio is not: these are user uploads from myinstants.com, and many are clips of copyrighted shows, songs and games. Fine for private drafts. Don't use them in videos you post or monetize unless you have the rights to that sound.

## Install

Show the user the rights note above and ask. Only if they say yes:

```bash
python3 tools/setup.py meme-sfx --accept-rights
```

It downloads each catalog `url` into this folder, one at a time, then trims edge silence, sets −16 LUFS with true peak −1.5 dB, and strips tags (needs ffmpeg). It skips files already here and the 18 clips marked `vulgar` (add `--include-vulgar` only if the user asks), and lists any failures at the end. `python3 tools/setup.py` shows whether it is installed.

If you already have the processed clips in a folder (another clone's `sfx/meme/`, a backup), add `--from DIR`: files with matching names are copied and only the rest are downloaded.

## Add sounds from a YouTube compilation the user supplies

1. Ask first: say what you'll download (audio only) and its size.
2. Fetch the audio only, at the best quality offered, into `/tmp/rail-meme-intake/`.
3. Split on silence: `ffmpeg -i comp.m4a -af silencedetect=noise=-40dB:d=0.4 -f null -` gives the gaps; cut each clip between them with `-ss`/`-to` and `-c:a libmp3lame -b:a 128k`. Skip clips under 0.2 s and drop the compilation's title cards and voice-overs.
4. Listen or transcribe to name each clip (`vine-boom.mp3`, lowercase, hyphens). Keep the original recording at its original pitch; skip duplicates of sounds already in `index.json`.
5. Process each clip like the pack does (edge trim, −16 LUFS, −1.5 dBTP, no tags): `python3 -c "import sys; sys.path.insert(0, 'tools'); import setup; setup.process('raw.mp3', 'sfx/meme/vine-boom.mp3')"`.
6. Add one row per clip to `index.json`: `id`, `file`, `title`, `use` (one line: the moment it fits), `when` (tags from: shock, fail, reveal, impact, awkward-silence, confused, laugh, victory, sad, suspense, chaos-music, transition, notification, cartoon-walk, scream, cute, sleep, fart, ending, flashbang, speech-meme), `duration`, `bed` (over 10 s), `vulgar`, `page` (the compilation URL with the clip's timestamp), `url: null`, `rights: "From a YouTube compilation; rights unknown"`.
7. Run `.venv/bin/python -m unittest tests/test_assets.py`.

Clips added this way have no download `url`, so the pack can't refetch them on another machine; it lists them for copying by hand.
