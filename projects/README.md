# Projects

One folder per video. The source repository ignores real projects. The app and `rail new` make the same folder:

```
projects/<name>/
  project.json    the title, plus facts about imported files
  inputs/         everything the person brought: footage, photos, sounds, scripts, logos
  versions/       finished cuts (MP4 or MOV), and editable recipes (JSON) if you use them
```

The rest appears when something needs it:

```
  current.txt     the cut the person picked, as a path inside the project
  chats/          conversations with the agent
  transcripts/    what is said in each clip, from `rail words`
  notes.md        what the agent learned about the footage
  decisions.md    choices recorded with `rail note`
  work/           intermediates: drafts, cleaned voice, captions, checks
  renders/        exports
  .history.git/   earlier recipes, notes and manifests, kept by `rail save` and `rail edit`
```

Older projects may keep footage in `clips/`, `broll/` and `audio/`, and exports in `exports/`. Rail still reads them.

## Commands

- `rail new "Museum trip" --files FILE_OR_FOLDER...` starts a project. Any title works.
- `rail add NAME FILE_OR_FOLDER... [--about TEXT] [--tags a,b]` copies more in (free on a Mac disk) and records duration, size, frame rate, resolution and shot date. For found material add `--broll --source URL --license L --credit C`.
- `rail find WORDS... [--json]` searches every project's summary, media notes, tags and transcripts, so a spoken line from an earlier video can be reused.

## project.json

- `name`, `displayName` (the title), `summary` (optional, one line)
- `clips[]`: `id`, `file`, `original` (where it was copied from), `duration`, `size`, `fps`, `width`, `height`, `shot`, `about`, `tags`, `transcript`
- `broll[]`: photos and found video: `id`, `file`, `kind`, `duration`, `about`, `tags`, `source`, `license`, `credit`
- `audio[]`: `id`, `file`, `duration`, `license`, `credit`
- `renders[]`: exports, with their date and settings

`add` and `export` fill these in. Write `about` and `tags` so a later search finds the shot ("crater", "laughing").

Imported files never share a name, so transcripts can't collide. A failed batch leaves the previous manifest and footage in place. To check a specific cut, put its expected script in `work/studio/VERSION/script.txt` or pass `rail verify PROJECT FILE --expect SCRIPT`. The shared `work/script.txt` fallback applies only to a single cut.

## Move a project or make a copy for someone else

Both copy commands create a new folder. Nothing is uploaded.

```sh
./rail inventory demo
./rail relink demo music/tracks/bed.wav "$HOME/Movies/Recovered/bed.wav"
./rail collect demo ~/Movies/demo-backup
./rail collect demo ~/Movies/demo-share --share --dry-run
./rail collect demo ~/Movies/demo-share --share
```

- **Inventory** lists local and shared files, including sources outside this project used by a cut. It looks at all versions. Backups also check previous recipes in Rail history. A transcript path reserved on import is optional until the file exists or a recipe names it explicitly. Studio checks all explicit references before probing or encoding a cut.
- **Relink** takes a missing path from inventory and an existing replacement of the same file type. It copies the replacement into this project only. It never overwrites an input or changes another project's media. Pick the matching take and check the preview and captions afterward. Rail cannot identify an unseen original from a filename alone.
- **Back up** preserves project chats (including closed tabs), decisions, brief, editable versions, exports and reachable Rail checkpoints. Restoring checkpoints needs Git. Treat this copy as private. A shared music track or another project's clip is placed at the same relative path inside the copy. This keeps older recipes working after the drive is disconnected.
- **Share** keeps editable versions, clips, B-roll, exports, transcript timings and words, credits and referenced inputs. It excludes project notes, conversations, Git history, original import locations, recipe notes, speech receipts and export receipts. References to another project use a neutral folder name. A share still includes the original media, including unused takes, filenames and embedded metadata. Check rights, location data, captions and visible content before giving anyone the folder.
- Both modes exclude workspace settings, private drafts, credentials stored by Rail, unreferenced preview caches and unrelated project files. They reject linked inputs and flag likely credentials in included text. No automated check can identify every secret in free text or media. Review the inventory for custom work outside the standard project layout. System fonts stay on the machine. Review text placement on the destination Mac.

Use `--json` for a machine-readable list and pass its `plan` value to `collect --expect-plan ID` to refuse a changed inventory. Rail stages a copy before publishing it. Matching source media within the copy can share storage through hard links when the destination supports them. As with all Rail projects, keep those files read-only and replace a file instead of editing it in place.

On the other Mac, place the whole folder under `projects/`, including hidden history. Rebuild a preview with the original drive disconnected and verify the cut before deleting any backup.
