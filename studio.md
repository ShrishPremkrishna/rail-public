# Studio: edit by recipe

Recipes are optional. A plain movie in `versions/` works for viewing, comparison and export. For editable layers, use `versions/VERSION.json` and render the recipe with `tools/studio.py`. It reads the original sources for each render.

Run from the RAIL root. `P` below is the absolute project folder (`ROOT/projects/NAME`), `V` a version name like `v1`.

```bash
python3 tools/studio.py init   P V [--clip inputs/A.MOV --clip inputs/B.MOV] [--from v1] [--canvas source|landscape|square|portrait]
python3 tools/studio.py check  P V                         # validate, list layers and caption cues
python3 tools/studio.py render P V --preview               # quick render: P/versions/V.mp4
python3 tools/studio.py render P V --finish [--preset instagram]  # the same cut at full quality, in the same place
python3 tools/studio.py render P V [--preset source|instagram|tiktok|youtube] [--format mp4|mov] [--output /abs/file.mp4]
python3 tools/studio.py edit   P V --trim START END | --untrim | --move LAYER_ID X Y
python3 tools/studio.py edit   P V --layer ID [--cue NUMBER] --text "Replacement line"
python3 tools/studio.py compose P /abs/request.json /abs/P/versions/NEW.json   # pieces of versions, back to back
python3 tools/studio.py sample P --clip inputs/A.MOV --output /abs/still.png [--at 1.2] [--zoom 1.4] [--fx .5] [--fy .35] \
    [--text "title"] [--y 0.5] [--color "#FFFFFF"] [--size 0.058] [--preset instagram]   # one framed frame
```

- The last line printed is always an absolute path: the movie for `render`, the recipe for `init`, `edit` and `compose`, the picture for `sample`. Progress and warnings go to stderr. Exit 2 means the recipe or arguments are wrong (the message says which layer and key); exit 1 means FFmpeg failed.
- `init` creates a new recipe in the first shot’s aspect ratio with the original sound. It preserves full frames, including pauses. Without `--clip` it uses recorded clips in order, then videos added on disk. With no clips or recipes it can start from a finished movie. Choose `--canvas portrait --fit cover` for a vertical crop. Add captions and cleaned voice explicitly when desired. `--from v1` copies another recipe.
- `render` and `edit` make that default recipe first if the version has none.
- Other final renders go to `P/renders/V.mp4` (or `.mov`). Nothing writes into `inputs/` or `transcripts/`, or over any file the recipe reads.
- `--output` may be anywhere and end in `.mp4`, `.m4v` (both MP4) or `.mov`, for previews and finals alike; `--format` picks the container for the default final path. A preview without `--output` is always `P/versions/V.mp4`, next to its recipe. It replaces only its own earlier render, never a movie made another way.
- If `work/`, `renders/`, `versions/` or a default output inside them is a link that leads out of the project, studio refuses (exit 2) rather than write elsewhere.

## Moving between the app and Terminal

Check a timeline with `./rail preview`. When it is right, run `./rail finish` once. It puts the cut in `versions/V.mp4` at full quality, replacing the preview, so the movie they watch is the one they post. No export is needed. Check it with `./rail verify P versions/V.mp4`.

Exporting a finished cut for the same place copies it. For a preview, its receipt, `work/previews/V.mp4.json`, records the recipe that made it, and exporting `versions/V.mp4` renders that recipe at full quality. If the recipe has changed since, the movie itself is exported, so the result is always the cut that was watched. Finals written directly into a project’s `renders/` are registered in `project.json`, even with a custom output name. An export outside that folder stays outside the catalog.

Rail computes the revision from the renderer version, the recipe bytes and the paths, sizes and modification times of its media, voice and caption inputs. It also checks the output size and modification time. After editing the recipe or an input, render the preview again. To keep the earlier cut, copy the recipe to a new name first with `init P NEW --from V`.

For an export that must match a particular preview, pass `--expect-revision ID` using `receipt.revision` from that file. Rail checks the revision before encoding and rechecks inputs before publishing. Use `--no-clobber` to refuse an existing destination. A failed or superseded encode leaves the previously published movie in place.

## Recipe

```json
{
 "schema": 1,
 "trim": [0.5, 41.2],
 "layers": [
  {"id": "hook", "type": "video", "src": "inputs/IMG_1.MOV", "in": 12.4, "start": 0, "end": 2.6, "x": 0.5, "y": 0.5, "voice": "work/IMG_1-voice.wav"},
  {"id": "a",    "type": "video", "src": "inputs/IMG_1.MOV", "in": 0.8,  "start": 2.6, "end": 9.1, "x": 0.5, "y": 0.5, "zoom": 1.1, "fy": 0.35, "voice": "work/IMG_1-voice.wav"},
  {"id": "b",    "type": "video", "src": "inputs/IMG_2.MOV", "in": 3.0,  "start": 9.1, "end": 14, "x": 0.5, "y": 0.5, "speed": 1.5},
  {"id": "photo", "type": "image", "src": "broll/crater.jpg", "start": 5.2, "end": 6.6, "x": 0.5, "y": 0.5},
  {"id": "title", "type": "text", "text": "3 weeks on one move", "start": 0, "end": 2.6, "x": 0.5, "y": 0.2},
  {"id": "captions", "type": "captions", "start": 0, "end": 14, "x": 0.5, "y": 0.5714},
  {"id": "music", "type": "music", "src": "music/tracks/carefree.mp3", "start": 0, "end": 14, "x": 0.5, "y": 0.5, "fade_out": 0.8},
  {"id": "boom",  "type": "sfx", "src": "sfx/thud.ogg", "start": 5.2, "end": 6.0, "x": 0.5, "y": 0.5}
 ]
}
```

**One clock.** `start` and `end` are seconds on the version's timeline. `in` is where a layer starts reading its source. A video layer uses its source from `in` to `in + (end - start) × speed`. Times snap to the output's frames.

**Order is depth.** Layers are drawn bottom to top in list order. Where nothing covers the frame it is black; where no layer has sound it is silent.

**Trim** (`"trim": [start, end]`, optional) cuts the finished timeline to that window without moving any layer: layer times stay on the untrimmed clock. Remove it with `edit --untrim`.

**Position.** Each layer has an `id`, `type`, `start`, `end`, `x` and `y`. The centre coordinates `x` and `y` range from 0 to 1. Sound layers ignore these values. The box dimensions `w` and `h` are fractions of the canvas width and height.

### Choose a canvas

To keep a landscape sequence in its original shape, set `"canvas": "source"` at the top of the recipe. Each shot fits inside the first picture’s display aspect after rotation and pixel aspect correction. For an existing project called `coast`, these commands create an editable version and export it in the same shape as its preview.

```bash
./rail init coast scenic --canvas source --clip inputs/beach.mov --clip inputs/harbor.mp4
./rail preview coast scenic
./rail export coast scenic --preset source --format mov
```

| Recipe canvas | Preview | Final with the source preset |
|---|---|---|
| `source` | First video or image in layer order, fitted within the landscape or portrait bounds below | Same aspect within the corresponding final bounds |
| `landscape` | 1280×720 | 1920×1080 |
| `square` | 720×720 | 1080×1080 |
| `portrait` | 720×1280 | 1080×1920 |

With an explicit canvas, the default final preset is `source`. Videos default to `"fit": "contain"`. The full picture stays visible at the default position and zoom, with black showing wherever no layer fills the canvas. Choose `"fit": "cover"` on a particular shot for a deliberate crop. Use a fixed canvas for a consistent shape when reordering clips. A composed version inherits the first segment’s canvas setting. A `source` canvas follows the first remaining picture in the new version.

An explicit social preset centres the **entire composition**, including titles and captions, on black inside a vertical frame. Instagram uses 1440×2560. TikTok and YouTube Shorts use 1080×1920. For example, `./rail export coast scenic --preset shorts` preserves both sides of the landscape and adds space above and below it.

Recipes without `canvas` keep the original vertical preview, Instagram default export and `cover` video framing. Add a canvas in a new version and review it before choosing the source preset.

### Layer types

| type | keys (default) |
|---|---|
| `video` | `src`, `in` (0), `speed` (1; 0.5–4, pitch kept), `w` `h` (1, 1), `fit` (`cover` fills the box and crops; `contain` fits inside), `zoom` (1; 1–3 punch-in), `fx` `fy` (0.5; where the crop sits, 0..1), `gain` dB (0), `mute` (false), `voice` (cleaned audio on the same clock as `src`, used instead of the camera sound), `transcript` (default `transcripts/<clip name>.json`), `captions` (true: its words feed captions layers) |
| `image` | `src`, `w` `h` (0.8, 0.5), `fit` (`contain`), `zoom`, `fx`, `fy` |
| `text` | `text` (`\n` for a line break), `size` (0.058 = font height / canvas width), `color` (`"#FFFFFF"`) |
| `captions` | `cues` (optional list of `{start, end, text}` on the timeline clock), `size` (0.058), `color`, `max_words` (3), `hide_under_images` (true) |
| `music` | `src`, `in` (0), `gain` dB (−16), `duck` (true), `fade_in`, `fade_out` (0 s), `loop` (false) |
| `sfx` | same as music, `gain` −6 dB |

Optional `label` and `note` (text) are allowed on any layer and `note`, `fps`, `canvas` at the top. Any other key is an error, so typos fail loudly instead of being ignored.

## How to do common edits

- **Cut and reorder.** One video layer per kept range. Reordering is changing `start`/`end` (and list order); reusing a moment is another layer with the same `src` and `in`. Pieces from different clips, projects or versions mix freely.
- **Long video, short excerpt.** Set `in` to the moment and `end - start` to the length; only that part is read, so a 2-hour source costs the same as a short one.
- **Speed ramp.** Split a range into a few constant-speed layers back to back (`speed` 1, 1.25, 1.5), as in RAIL `recipes.md`.
- **Reframe at cuts.** Alternate `zoom` 1.0 / 1.1 between consecutive pieces of a talking shot, at most once a second, with `fy` about 0.35 so the eyes sit in the upper third (`defaults.md`). The crop comes from the original, so a punch-in loses no sharpness.
- **Picture-in-picture / split screen.** A video layer with a smaller box: `"w": 0.4, "h": 0.3, "x": 0.75, "y": 0.2`, above the main track, `mute` if only the main voice should play.
- **Photos.** Image layer; defaults are RAIL's (centred, inside 80% × 50%, no border). Captions hide under photos automatically.
- **Captions.** Drawn and grouped by RAIL's own `tools/captions.py` (Classic style, up to `max_words` per caption, its phrase breaks and timing); studio only maps the words onto the cut and places the line. One `captions` layer. Without `cues` it builds them from the transcripts of the video layers under it, mapping every word through each layer's `in` and `speed`, so captions follow any cut or reorder. Fix a misheard word in the transcript JSON (`segments[].words[].text`), or give exact `cues` instead. A `\n` in a cue sets a line break. Long lines wrap automatically. Move all captions with the layer's `y` (default 4/7 down, RAIL's line). Turn one clip's words off with `"captions": false` on it.
- **Music and effects.** `duck` keeps music 5–10 dB under speech (sidechain on the video layers' sound) and pushes an effect's tail under the voice when speech resumes. Use `loop` for a track shorter than the video and `fade_out` 0.5–1 s at the end. `src` can be in the project or in the RAIL root: `music/…`, `sfx/…`, `library/…`, `projects/OTHER/…`.
- **Reuse earlier work.** `"src": "renders/v1.mp4"` (or another project's `projects/NAME/renders/…`) puts a finished version in as a clip, captions and sound included: set `"captions": false` on it.
- **Combine versions** ("v1's opening, then v2's ending"): write a request and run `compose` (below) rather than copying layers by hand.
- **Place by hand.** `edit --move ID X Y` sets a layer's centre; `edit --trim A B` sets the trim. Both rewrite only those keys.

## Sample a framing or caption

Add `--canvas source`, `--canvas landscape`, `--canvas square` or `--canvas portrait` to sample an explicit canvas before any social padding. Use `--fit cover` to test a crop or `--fit contain` to keep the entire picture.

`sample P --clip SRC --output /abs/FILE.png` draws one real frame of a video or photo at full canvas size (1440×2560, or 1080×1920 with `--preset tiktok|youtube`), cropped exactly as a video layer with the same `--zoom`, `--fx`, `--fy` would be (same crop, HDR chain and scaling as the renderer). `--at` picks the moment (seconds into the clip, default 0). `--text` adds a line in RAIL's caption style at `--y` (default 4/7 down), with `--color` and `--size` as in a text layer. Only `--clip` and `--output` are required. Use it to try a punch-in or a title placement before changing a recipe: it reads no recipe and writes only the `.png`/`.jpg` you name (never into `inputs/`, `transcripts/` or `versions/`), so nothing in the project changes. It takes about a second on 4K iPhone footage.

## Correct one line locally

Use a layer ID from the recipe. To keep a separate copy of the old version, start with `--from`.

```sh
./rail init trip v2 --from v1
./rail edit trip v2 --layer captions --cue 2 --text "We saved the garden."
./rail preview trip v2
```

Cue numbers start at 1 and follow the explicit cue list, including cues outside a trim. Omit `--cue` for a title. Timing, line position and style stay in place. For automatic captions, correct the underlying transcript. A caller with a preview receipt can use `--expect-revision` with any edit to reject a stale preview.

## Compose clips and versions

```json
{"segments": [{"version": "v1", "start": 0, "end": 2}, {"version": "v2", "start": 4}]}
```

`compose P REQUEST.json OUT.json` writes a new recipe that plays each segment back to back, in order. Use a version’s preview clock after trimming, or a raw clip’s source clock. All times are in seconds. A missing `start` means 0. A missing `end` plays through the end of the source. Reuse any clip or version in the project as often as needed. Provide exactly one of `clip` or `version` per segment. Use `title` to add editable text over a shot.

```json
{"segments": [{"clip": "inputs/A.mov", "start": 1, "end": 3, "title": "Connect the cable"}, {"clip": "inputs/B.mov"}]}
```

- Only layers that show or sound inside a segment's window are copied, each cut to the window and moved onto the new clock: video in-points move by the cut times `speed`, music and effects in-points by the cut (a fade-in is dropped when the track now starts mid-way, as the trimmed version played it), explicit caption cues are cut and moved, and captions built from transcripts follow their clips by themselves. Layers keep their own keys and look; an id used twice gets `-2`, `-3`. The result has no trim and a `note` saying where it came from.
- Nothing is rendered: render the new version as usual. It reads the original sources, never earlier previews or renders.
- `OUT.json` must be a new absolute `.json` path (normally `P/versions/NEW.json`); compose never replaces a file, and the versions it reads stay as they were.
- Refused with exit 2 and a reason: anything in the request besides `segments` and each segment's `clip` or `version`, `start`, `end`, `title`; an unknown version; `start` at or past the version's end; `end` before `start` or past the end; non-numbers; an output that exists, is relative or sits in `inputs/` or `transcripts/`.
- A timeline ends with its last layer, so empty time at the very end of the last segment is dropped (a note on stderr says so).

## Media handled for you

- **Phone rotation** is applied automatically (a `rotation=-90` iPhone clip comes out upright); never add a transpose.
- **HDR iPhone footage** (HLG) is tone-mapped to SDR BT.709 with RAIL's tested chain. Rail stops before converting PQ HDR. Make a tone-mapped SDR BT.709 copy in a color-managed editor, import that copy and reference it in the recipe. Keep the original for future edits.
- **Clips without sound** play silently. A silent version gets a silent stereo track. Rail uses the first audio track of each clip and records which tracks participate in the export after trims and mutes. The `audio_intent` field is `voice` for active clip audio or a cleaned voice track, `music` for music or effects alone, and `silent` when no track contributes. This describes the mix routing. It does not establish that anyone is speaking.
- **Mixed frame rates**: the output uses the real rate of the footage that fills most of the timeline, between 30 and 60 (24/25 fps goes out at 30; 120 fps slow-mo at 60). Set `"fps"` at the top to override. Previews cap at 30.

## Preview and final

- **Preview** (`--preview`) uses the recipe canvas at up to 30 fps with a fast encode. Sound is mixed and limited without loudness matching. Each piece is prepared once and cached in `P/work/studio/cache/` (kept under 3 GB), so after the first render, changing text, captions, positions, sound or trim re-renders in seconds. Use it after every change.
- **Finished cut** (`--finish`) **and exports**: RAIL `export.md`. Every piece is re-read from the original at full resolution (lossless intermediates, deleted afterwards), H.264 High yuv420p CRF 17, closed GOP of half the frame rate, BT.709 tags, AAC-LC 256 kb/s 48 kHz stereo, mixed to −14 LUFS with one static gain and a −1.5 dB limiter, `+faststart`. Platform length limits print as warnings. The export record’s `stems` field points to its two WAV files before the final gain. The default `V.mp4` uses `work/studio/V/`. Other project exports use `work/studio/V/exports/FILENAME/`, so checking an older export uses its own mix. For the default MP4, run the following.

```bash
python3 tools/check.py P/renders/V.mp4 -o P/work/check --expect P/work/script.txt \
  --voice P/work/studio/V/voice-stem.wav --bed P/work/studio/V/bed-stem.wav
```

Look at the result before you show it (`tools/look.py P/versions/V.mp4 P/work/V-sheet.jpg`).

## File types

Anything this FFmpeg reads works. Tested:
- **Video:** `.mov`, `.mp4`, `.m4v`, `.webm`, `.mkv`; H.264, HEVC (iPhone, SDR and HLG HDR) and VP9. `init` also lists `.avi`, `.mts` and `.3gp` clips, untested.
- **Photos:** `.jpg` (phone orientation applied), `.png`, `.webp`, `.heic` (an iPhone's tiled HEIC comes out whole).
- **Sound:** `.mp3`, `.wav`, `.m4a`, `.ogg`, plus the sound track of any video.
- **Output:** `.mp4`, `.m4v`, `.mov` (H.264 + AAC in each).

## Stopping a render

SIGTERM, SIGINT (Ctrl-C) or SIGHUP stops a render cleanly: its FFmpeg processes are killed, its half-written output and temporary pieces are deleted, the previous render at that path is left as it was, nothing is printed on stdout, and it exits 128 + the signal (143 for SIGTERM). Each render keeps its temporary files in its own `P/work/studio/tmp-*` folder, held by a lock while it runs. If a render is killed outright (SIGKILL, crash, power loss), the next render of that project deletes those leftovers, never a folder whose render is still running.

## Rules

- Use recipes when you want editable layers in the app. Custom commands and other editors can write movies straight to `versions/`.
- Make a new version (`init P v3 --from v2`) for a change the user may want to compare; edit the current one for small fixes.
- Text, captions and HDR footage use RAIL's `tools/captions.py`, which `studio.py` loads from beside itself (`tools/` in the app), else from `RAIL_SOURCE` (a RAIL folder); `check` prints which file it uses. Text and captions also need Pillow (RAIL's `.venv`, found next to `tools/`). Without it, run `python3 tools/setup.py env` after asking.
