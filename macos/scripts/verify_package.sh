#!/bin/bash
# Exercise our own built package without installing it or touching an existing workspace.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "usage: scripts/verify_package.sh arm64|x86_64 [--candidate|--public]" >&2; exit 2; }
expected="${1:-}"
case "$expected" in
  arm64) package=.dist/Rail-Apple-Silicon ;;
  x86_64) package=.dist/Rail-Intel ;;
  *) usage ;;
esac
shift
case "$#:$*" in
  0:) package="$package.pkg" ;;
  1:--candidate|1:--public) package="$package-candidate.pkg" ;;
  *) usage ;;
esac
test -s "$package" || { echo "Missing $package" >&2; exit 1; }
if [[ "$#" == 1 ]]; then
  signature=$(pkgutil --check-signature "$package") || { echo "$signature" >&2; exit 1; }
  echo "$signature"
fi
if [[ "${1:-}" == --public ]]; then
  xcrun stapler validate "$package"
  spctl --assess --type install --verbose=2 "$package"
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
pkgutil --expand-full "$package" "$scratch/expanded"
distribution="$scratch/expanded/Distribution"
root="$scratch/expanded/Editor.pkg/Payload"
app="$root/Applications/Rail.app"
codesign --verify --deep --strict "$app"
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - "$app/Contents/Info.plist")
arch=$(xmllint --xpath 'string(//options/@hostArchitectures)' "$distribution")
required=$(xmllint --xpath 'string(//os-version/@min)' "$distribution")
[[ "$required" == "$minimum" && "$arch" == "$expected" && "$(lipo -archs "$app/Contents/MacOS/rail")" == "$expected" ]] || {
  echo "The app and installer disagree on system requirements." >&2; exit 1;
}
echo "Installer requires macOS $required or later on $arch."
[[ "$required" == 14.0 ]] || { echo "Something in the app needs more than macOS 14." >&2; exit 1; }
# The terms of the bundled tools ask for their source and license to come with them.
licenses="$app/Contents/Resources/runtime/licenses"
for file in credits.html speech/whisper.txt ffmpeg/COPYING.GPLv3 x264/COPYING git/COPYING lame/COPYING dav1d/COPYING python/LICENSE.txt \
    source/{ffmpeg-9.1.tar.xz,x264-b35605a.tar.bz2,lame-4.0.tar.gz,dav1d-1.5.5.tar.xz,git-2.56.1.tar.xz,build_media.sh}; do
  test -s "$licenses/$file" || { echo "Missing license file $file" >&2; exit 1; }
done
if [[ "$#" == 1 ]]; then
  codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
  team=$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')
  [[ "$team" =~ ^[A-Z0-9]{10}$ ]] && [[ "$signature" == *"Developer ID Installer: "*"($team)"* ]] || {
    echo "The app and Developer ID Installer must belong to the same team." >&2; exit 1;
  }
fi

# Use only the extracted launcher and its own tools, including when the path contains spaces.
export HOME="$scratch/test user"
export CFFIXED_USER_HOME="$HOME" # The app asks macOS for the home folder, which reads this.
export RAIL_APP="$app/Contents/MacOS/rail"
export PATH="$root/usr/local/bin:/usr/bin:/bin"
unset RAIL_HOME RAIL_SOURCE RAIL_PROJECTS PYTHONHOME PYTHONPATH VIRTUAL_ENV
mkdir -p "$HOME"
cd "$scratch"
test "$(command -v rail)" = "$root/usr/local/bin/rail"
rail doctor
work="$HOME/Documents/Rail"
project="$work/projects/example"
test -x "$work/rail"
# Simulate an older workspace with a missing tool and a customized guide.
mv "$work/tools/doctor.py" "$scratch/doctor.py"
printf 'Local instructions\n' > "$work/defaults.md"
rail doctor 2>&1 | tee upgrade.txt
grep -Fq "defaults.md" upgrade.txt
cmp "$scratch/doctor.py" "$work/tools/doctor.py"
grep -Fxq "Local instructions" "$work/defaults.md"
"$work/.runtime/bin/ffmpeg" -v error -nostdin -f lavfi -i color=blue:s=240x320:r=30:d=2 \
  -f lavfi -i sine=frequency=500:duration=2 -af "volume='if(between(t,0.2,0.8),1,0)':eval=frame" \
  -c:v libx264 -c:a aac "my shot.mp4"
rail new example --files "$PWD/my shot.mp4"
rail words "$project/inputs/my shot.mp4" "$project/transcripts/inputs/my shot.json"
rail init example v1
rail edit example v1 --trim 0 1
rail preview example v1
rail catalog example --file "inputs/my shot.mp4" > catalog.json
rail inventory example --json > inventory.json
rail collect example "$scratch/shared" --share
cmp "my shot.mp4" "$scratch/shared/inputs/my shot.mp4"
test -f "$scratch/shared/versions/v1.json"
test ! -e "$scratch/shared/chats"
rail note example 'Save the opening'
rail history example --version v1 > history.txt
rail history example --restore "$(awk 'END {print $1}' history.txt)" v1 v2
rail validate example v2
rail export example v1 --preset shorts --format mov
rail verify example example-v1-youtube.mov --no-words
cmp "my shot.mp4" "$project/inputs/my shot.mp4"
# An external editor needs neither a manifest nor a Rail recipe.
plain="$work/projects/ordinary"
mkdir -p "$plain/inputs" "$plain/versions"
cp "my shot.mp4" "$plain/inputs/take.mp4"
cp "my shot.mp4" "$plain/versions/Opening A.mp4"
rail catalog ordinary > plain.json
grep -Fq 'inputs/take.mp4' plain.json
test ! -e "$plain/project.json"
# The original is an exact copy. A different container is a finished encode.
cmp "my shot.mp4" "$(rail export ordinary "versions/Opening A.mp4" --preset source)"
output=$(rail export ordinary "versions/Opening A.mp4" --preset source --format mov)
rail verify ordinary "$(basename "$output")" --no-words
test "$(ls -1 "$plain/versions" | wc -l | tr -d ' ')" = 1
cmp "my shot.mp4" "$plain/versions/Opening A.mp4"
echo "Verified the extracted payload. Installation and upgrade on a clean Mac remain separate tests."
