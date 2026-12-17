#!/bin/bash
# Turns the two installers Apple approved into what Homebrew downloads, and writes the Homebrew recipe.
# Uses the approved apps as they are. Publishes nothing. BASE_URL is only for trying it on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
out=.dist/release
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$out"
for name in Apple-Silicon Intel; do
  cp -c ".dist/Rail-$name-candidate.pkg" "$out/Rail-$name.pkg"
  xcrun stapler validate -q "$out/Rail-$name.pkg"
  pkgutil --expand-full "$out/Rail-$name.pkg" "$scratch/$name"
  app="$scratch/$name/Editor.pkg/Payload/Applications/Rail.app"
  # Attaches Apple's approval to the app itself, so the first launch works without the internet.
  xcrun stapler staple -q "$app"
  spctl --assess --type execute "$app"
  found=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
  [[ "${version:=$found}" == "$found" ]] || { echo "The two apps have different versions." >&2; exit 1; }
  ditto -c -k --keepParent "$app" "$out/Rail-$name.zip"
done
sum() { shasum -a 256 "$out/Rail-$1.zip" | awk '{print $1}'; }
default='https://github.com/ShrishPremkrishna/rail/releases/download/v#{version}'
base="${BASE_URL:-$default}"
cat > "$out/rail.rb" <<CASK
cask "rail" do
  arch arm: "Apple-Silicon", intel: "Intel"

  version "$version"
  sha256 arm:   "$(sum Apple-Silicon)",
         intel: "$(sum Intel)"

  url "$base/Rail-#{arch}.zip"
  name "Rail"
  desc "Edit videos by telling Claude Code or Codex what you want"
  homepage "https://github.com/ShrishPremkrishna/rail"

  depends_on macos: :sonoma

  app "Rail.app"
  binary "#{appdir}/Rail.app/Contents/Resources/rail-headless/rail"

  zap trash: [
    "~/Library/Application Support/Rail",
    "~/Library/Caches/io.shrish.rail",
    "~/Library/HTTPStorages/io.shrish.rail",
    "~/Library/Preferences/io.shrish.rail.plist",
    "~/Library/Saved Application State/io.shrish.rail.savedState",
  ]
end
CASK
(cd "$out" && shasum -a 256 *.zip *.pkg)
