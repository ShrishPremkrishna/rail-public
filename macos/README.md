# rail

Native macOS reel studio around RAIL. The app, a terminal, and a coding agent all work with the same project files. The app and the command line share one editing folder.

## Make a reel

1. Drop MOV, MP4 or M4V clips on Projects, name the project and create it. You can also import a self-contained RAIL folder with its project.json. Import copies the project and leaves its original alone.
2. Describe the cut. Choose Quick cut to assemble footage locally at no model cost. To have the agent skip creative questions, include “just make it”.
3. Switch versions from the menu above the video. Ask for “the first two seconds of v1, then the last part of v2” to combine editable cuts in this project. Each segment uses the displayed time after trimming and keeps its source layers. Compare opens independent windows and can show another project. Click or drag on a paused picture or select a timeline range to add a reference to the current chat. Press Space to play after focusing the viewer. I and O set range endpoints.
4. Drag a layer handle to move a title, photo or caption. Trim keeps the selected time range. The return arrow exchanges the current recipe with the previous one. Older rendered videos can become new source layers, but text baked into a movie cannot be moved separately.
5. Export writes a uniquely named file into the project's renders folder, with a link back to its version in project.json. Instagram uses 1440×2560. TikTok and Shorts use 1080×1920. Both MOV and MP4 use H.264 and AAC. Keep required music credits with the post.

## Agent environment

Open the repository root in Terminal or a coding agent. Start with AGENTS.md and studio.md. Use .venv/bin/python tools/doctor.py to check dependencies offline. The app in `macos/.dist/` uses this checkout directly. For a relocated app, set `RAIL_HOME` to your checkout. Otherwise it opens or initializes `~/rail-headless` from bundled tools, the project template and CC0 effects. For this standalone copy, `RAIL_SOURCE` can point to an existing checkout to reuse its Python environment and speech model.

Each project has project.json, brief.md, clips/, broll/, transcripts/, versions/, work/previews/ and renders/. One JSON recipe describes a version on the untrimmed clock. tools/studio.py supports init, check, edit and render. See [the recipe guide](../studio.md). Outside Git checkouts the app can upgrade the three app-supplied files using a checksum receipt, preserving local edits. Preferences and conversations live in .rail/. API credentials live in macOS Keychain.

The model order is in Settings. Sign in from Settings using the installed Claude Code or Codex CLI. The app checks the executable shown under its provider details. A sign-in held by another app may be separate. Local OpenAI-compatible endpoints must use loopback. Remote APIs are explicit opt-ins. Enabling an external provider allows it to receive prompts, project metadata, references, and requested inspection results. CLI agents have read-only tools. They may request local contact sheets, speech timings, voice cleanup, suggested cut ranges, technical checks of exports, or imports of sounds already in the project. Ask for caption or zoom options to get real previews. Use the arrows and Choose to attach the one you prefer. HTTP models have no file tools. Final recipe validation, compositing and export happen locally. No agent runs between turns.

Chat tabs branch independently. Draft text and references persist across project switches and restarts. During renders you can switch projects or prepare a message. Model calls and project writes run one at a time. The app offers a handoff before its rolling conversation budget fills. A short summary is visible and the next call includes the detailed handoff and recent turns. Earlier messages remain on disk.

## Local development

Requires macOS 14+, Swift 6, FFmpeg and ffprobe (tested on 9.1), plus the headless Python environment. There are no Swift package downloads. From this directory use these commands.

    swift test
    ../.venv/bin/python -B -m unittest Tests/test_studio.py
    CONFIGURATION=release scripts/build.sh

The build snapshots the shared tools and templates from the repository’s latest commit. It produces .dist/rail.app, ad hoc signed unless SIGN_IDENTITY is specified. The script never installs, notarizes, uploads or publishes. To start an isolated QA workspace without touching production projects, run the following.

    qa="$(mktemp -d)"
    open -n .dist/rail.app --env RAIL_HOME="$qa/rail-headless"

Use explicit model runs only for live QA. The automated tests use synthetic clips and local processes, with no plan or API calls.

## Scope

Use MP4/MOV/M4V in the native viewer. The headless renderer accepts additional formats. Exports are vertical. The renderer supports cuts and overlays, not transition effects. HLG phone video is converted to SDR. PQ conversion is not supported. Lossless temporary segments need extra disk space during full renders. Test the final file with the RAIL checks in studio.md before posting.
