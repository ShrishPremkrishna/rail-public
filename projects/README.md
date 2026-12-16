# Projects

One folder per video. Real projects stay on this computer (Git ignores them); `_example/` shows the layout with an invented manifest.

```
projects/<name>/
  project.json    the manifest: what this video is and every piece of media in it
  brief.md        the north star: the user's answers, approved outline and samples
  clips/          the user's footage, copied in (originals are never edited)
  broll/          photos and B-roll, supplied or found
  transcripts/    one tools/words.py JSON per clip, named after the clip
  samples/        caption.jpg, sample.mp4, outline.md
  work/           intermediates: cleaned voice, stems, caption overlay, script.txt, check output
  renders/        exports: <name>-v1.mp4, -v2, ...
```

## Commands

- `python3 tools/project.py new NAME [--summary TEXT]` makes the folder. Names are lowercase, digits, `-`, `_`.
- `python3 tools/project.py add NAME FILE... [--about TEXT] [--tags a,b]` copies clips in (a free clone on a Mac) and records them with duration, size, fps, resolution and shot date. Add `--broll --source URL --license L --credit C` for photos and B-roll.
- `python3 tools/project.py find WORDS... [--json]` searches every project's summary, media notes, tags and transcripts. Transcript hits give the clip and time range, so a clip or a spoken line from an earlier video can be reused.

## project.json

- `name`, `created`, `platform` (instagram, tiktok, youtube), `status` (planning, sampling, building, delivered), `summary` (one line)
- `clips[]`: `file`, `original` (where it was copied from), `duration`, `size`, `fps`, `width`, `height`, `shot` (when known), `about` (one line: what is in it and who), `tags`, `transcript`
- `broll[]`: `file`, `kind` (photo or video), `duration` (video), `about`, `tags`, `source` (URL or "user"), `license`, `credit`
- `music`: `track`, `credit` (the credit line)
- `sfx[]`: paths of the effects used
- `renders[]`: `file`, `date`, `note`

`add` fills the file facts. Write `about` and `tags` so a later search finds the shot ("crater", "laughing", "top-out"), and keep `status`, `music`, `sfx` and `renders` current by editing the JSON.
