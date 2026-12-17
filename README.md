# Rail

Drop in your footage, say what you want, and let an agent edit the video. Rail is the place where you watch what it makes and keep adding your thoughts.

Rail runs **Claude Code** or **Codex**, the agents already on your Mac, with your own accounts. It has no models, accounts or keys of its own.

## Install

> The first download isn't up yet, so these commands don't work today.

You need a Mac with macOS 14 or later and [Claude Code](https://claude.com/claude-code) or [Codex](https://developers.openai.com/codex/cli). With [Homebrew](https://brew.sh):

```sh
brew tap shrishpremkrishna/rail https://github.com/ShrishPremkrishna/rail
brew install --cask shrishpremkrishna/rail/rail
```

Then open **Rail** from Applications. It shows where it will keep your projects, and you can change that. It also helps you sign in to your agent. Everything else it needs is inside the app.

`brew upgrade --cask rail` gets the newest version. `brew uninstall --cask rail` removes the app and leaves your projects where they are.

## The app

1. **Drop your footage** anywhere in the window. Videos, photos, music or whole folders.
2. **Say what you want** the way you'd tell an editor. Keep adding thoughts while the agent works. It folds them in.
3. **Watch the cuts** as they finish. Compare two side by side. Pick the one you like.
4. **Point at things.** Click the picture, or drag across the filmstrip, and your next message knows exactly which moment you mean.
5. **Export** the original, or a version for Instagram, TikTok or YouTube Shorts.

Several projects can work at the same time. See [the app guide](macos/README.md).

## It remembers what you like, with your okay

Ask for a font, a kind of music or a pace, and the agent asks whether to remember it for all your projects or just this one. Nothing is saved until you say yes, and you always see the exact line. When a preference shapes a cut, the agent says so.

They live in two plain files, both called `preferences.md`: one in the Rail folder and one inside a project. Open **Preferences** at the top of the window to read, change or delete any line.

## Without the app

A project is a folder, so the same agent can edit it from a terminal. It reads the same page the app gives it, [AGENTS.md](AGENTS.md).

```sh
cd ~/Documents/Rail    # or the folder you chose
./rail new "Museum trip" --files ~/Desktop/museum/*
claude        # or codex
```

Then say which project you mean and what you want. Save finished movies in `projects/NAME/versions/` and the app shows them the next time it's open, or right away if it already is.

Rail's optional helpers run from a terminal too.

```sh
./rail --help
```

They look at frames, listen, transcribe speech on your Mac, search footage, clean voices, render [editable timelines](studio.md) and export. From a source checkout, install FFmpeg and Git, then run `python3 tools/setup.py env speech` once.

## What the agent may do

- **Ask first** asks before the agent changes a file or runs a command that could.
- **Auto** lets it work freely inside the open project and asks before anything outside it. Claude Code and Codex enforce this with their own sandboxes.
- **Full access** never asks. The agent can change any file you can and use the internet.

Your footage stays in the project folder on your Mac. The agent you choose sends what it reads to its maker: your messages, transcripts, and the frames it looks at. Copies in `projects/` include chats, so check a folder before sharing it.

## More

[Project folders](projects/README.md) · [editing recipes](recipes.md) · [export](export.md) · [music credits](music/README.md) · [sound effects](sfx/README.md) · [license](LICENSE)
