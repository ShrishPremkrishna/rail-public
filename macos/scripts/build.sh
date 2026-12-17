#!/bin/bash
# Build and verify locally. Installation is a separate explicit operation.
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="$(cd .. && pwd)"
config="${CONFIGURATION:-debug}"
arch="${ARCH:-$(uname -m)}"
for file in ../tools/studio.py ../studio.md ../tools/doctor.py Info.plist; do test -s "$file"; done
swift build -c "$config" --arch "$arch" --product Rail
bin="$(swift build -c "$config" --arch "$arch" --show-bin-path)/Rail"
mkdir -p .dist
stage="$(mktemp -d "$PWD/.dist/build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Rail.app"
resources="$app/Contents/Resources"
seed="$resources/rail-headless"
mkdir -p "$app/Contents/MacOS" "$seed"
cp "$bin" "$app/Contents/MacOS/rail"
cp Info.plist "$app/Contents/"
cp Resources/rail.icns "$resources/"
# Bundle the same runtime the app was compiled against, including local edits.
# Only committed example metadata and media assets enter the distributable.
(
  cd "$source_dir"
  tar cf - rail .gitignore AGENTS.md CLAUDE.md LICENSE README.md broll.md defaults.md \
    export.md recipes.md studio.md requirements.txt projects/README.md macos/README.md \
    tools/{captions,check,cut,doctor,history,layout,listen,look,portable,project,provenance,rail,render_store,setup,studio,voice,words}.py
) | tar xf - -C "$seed"
git -C "$source_dir" archive HEAD -- music/index.json \
  sfx/LICENSES sfx/index.json 'sfx/*.ogg' sfx/meme/index.json sfx/meme/README.md \
  | tar xf - -C "$seed"
cp ../music/README.md "$seed/music/"
cp ../sfx/README.md "$seed/sfx/"
if [[ "${STANDALONE:-0}" == 1 ]]; then
  scripts/build_media.sh "$arch"
  python=../.venv/bin/python
  if [[ "$arch" == x86_64 ]]; then
    # The same packages for Intel. onnxruntime 1.23.2 is the last one made for it.
    python=.build/intel/bin/python
    if [[ ! -x "$python" ]]; then
      arch -x86_64 "$(../.venv/bin/python -c 'import sys; print(sys.base_prefix)')/bin/python3" -m venv .build/intel
      arch -x86_64 .build/intel/bin/python -m pip -q install -r ../requirements.txt onnxruntime==1.23.2 packaging
    fi
  fi
  arch "-$arch" "$python" -B scripts/pack_runtime.py "$resources/runtime"
fi
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --deep --strict "$app"
if [[ -d .dist/Rail.app ]]; then mv .dist/Rail.app "$stage/previous.app"; fi
mv "$app" .dist/Rail.app
echo "$PWD/.dist/Rail.app"
