#!/bin/bash
# Build and verify locally. Installation is a separate explicit operation.
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="$(cd .. && pwd)"
config="${CONFIGURATION:-debug}"
for file in ../tools/studio.py ../studio.md ../tools/doctor.py Info.plist; do test -s "$file"; done
swift build -c "$config" --product Rail
bin="$(swift build -c "$config" --show-bin-path)/Rail"
mkdir -p .dist
stage="$(mktemp -d "$PWD/.dist/build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/rail.app"
resources="$app/Contents/Resources"
seed="$resources/rail-headless"
mkdir -p "$app/Contents/MacOS" "$seed"
cp "$bin" "$app/Contents/MacOS/rail"
cp Info.plist "$app/Contents/"
cp Resources/rail.icns "$resources/"
git -C "$source_dir" archive HEAD -- .gitignore AGENTS.md CLAUDE.md GEMINI.md LICENSE \
  README.md broll.md defaults.md export.md recipes.md studio.md requirements.txt \
  projects/README.md projects/_example tools music/index.json music/README.md \
  sfx/README.md sfx/LICENSES sfx/index.json 'sfx/*.ogg' sfx/meme/index.json sfx/meme/README.md \
  | tar xf - -C "$seed"
test -s "$seed/tools/studio.py"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp=none --options runtime --sign "$SIGN_IDENTITY" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
if [[ -d .dist/rail.app ]]; then mv .dist/rail.app "$stage/previous.app"; fi
mv "$app" .dist/rail.app
echo "$PWD/.dist/rail.app"
