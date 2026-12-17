# The Mac app

The app shows projects, talks to the agent and plays what it makes. Everything it shows is a file in the [project folder](../projects/README.md).

## Keys

| Key | Does |
| --- | --- |
| Space, ← → | Play, step one frame |
| F | Add this frame to your message |
| I, O | Mark a range |
| @ | Mention a file in your message |
| ⌘. | Stop the agent |
| ⌘D | Compare |
| ⌘N, ⌘O, ⌘T | New project, add footage, new chat |

## How it works

- **One live agent per chat.** `AgentSession` starts Claude Code or Codex in the project folder and keeps it running, so a new thought reaches the work in progress. `ClaudeWire` and `CodexWire` translate each agent's protocol and do nothing else. An idle agent closes after ten minutes and resumes the same conversation later.
- **Files are the state.** Cuts are movies in `versions/`. Chats are JSON in `chats/`. The picked cut is named in `current.txt`. The app watches the folder, so work from any other tool shows up too.
- **Preferences need a yes.** An agent proposes a line in a small block, and the app shows it with buttons. Only the app writes `preferences.md`, after a click or after the person answers in words to a line they were shown. Both agents are blocked from both files in Auto. Anything saved can be undone in the chat, and a change made any other way is shown there.
- **The folder.** A build in `macos/.dist` uses the checkout it came from. An installed app asks where to keep it on the first launch, suggests `Documents/Rail`, writes the answer to `~/Library/Application Support/Rail/folder`, and updates its tools later without touching files you changed. Set `RAIL_HOME` to use another folder.

## Build and test

You need Xcode, Git, FFmpeg and the Python environment from the [main page](../README.md).

```sh
(cd macos && swift test)
.venv/bin/python -B -m unittest discover -s tests
.venv/bin/python -B -m unittest discover -s macos/Tests -p test_studio.py
CONFIGURATION=release macos/scripts/build.sh
```

Tests never contact a model. To run one short conversation with a real agent, use `RAIL_LIVE=claude swift test --filter testLive`, or `codex`.

## Installers

There are two, both for macOS 14 and later: `Rail-Apple-Silicon.pkg` and `Rail-Intel.pkg`. Each has FFmpeg, Git, Python and a speech model inside.

```sh
macos/scripts/package.sh arm64      # or x86_64
macos/scripts/verify_package.sh arm64
```

`build_media.sh` compiles FFmpeg and Git from fixed, checked sources, because Homebrew's copies only run on the macOS version that installed them. You also need the python.org framework for Python 3.12, `pkg-config` and the downloaded small speech model. On an Apple Silicon Mac the Intel version is tried through Rosetta, which is not the same as a real Intel Mac.

Each installer carries a credits page, every license, and the source of the tools whose terms ask for it. Open it from Settings.

Those packages are unsigned and only for local testing. For one other people can install, set `SIGN_IDENTITY` and `INSTALLER_IDENTITY` to your [Developer ID certificates](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/).

```sh
macos/scripts/package.sh arm64 --distribution
macos/scripts/verify_package.sh arm64 --candidate
NOTARY_PROFILE=Rail macos/scripts/notarize.sh arm64 --submit
```

`notarize.sh` uploads the package to Apple for checking, then verifies the result. Store its credentials once with `xcrun notarytool store-credentials Rail`. If it is interrupted, run it again with `--resume`.
