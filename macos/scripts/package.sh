#!/bin/bash
# Build a test installer or a signed candidate. Never install or upload anything.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "usage: scripts/package.sh arm64|x86_64 [--distribution]" >&2; exit 2; }
sign=()
arch="${1:-}"
case "$arch" in
  arm64) name=Rail-Apple-Silicon ;;
  x86_64) name=Rail-Intel ;;
  *) usage ;;
esac
shift
case "$#:$*" in
  0:)
    unset SIGN_IDENTITY
    output="$name.pkg"
    echo "Local test installer only. This package is unsigned." ;;
  1:--distribution)
    if [[ "${SIGN_IDENTITY:-}" != "Developer ID Application: "* ||
          "${INSTALLER_IDENTITY:-}" != "Developer ID Installer: "* ]]; then
      echo "Set SIGN_IDENTITY and INSTALLER_IDENTITY to the full Developer ID certificate names." >&2
      exit 2
    fi
    sign=(--sign "$INSTALLER_IDENTITY" --timestamp)
    output="$name-candidate.pkg" ;;
  *) usage ;;
esac
ARCH="$arch" CONFIGURATION=release STANDALONE=1 scripts/build.sh
stage="$(mktemp -d "$PWD/.dist/pkg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/root/Applications" "$stage/root/usr/local/bin"
ditto .dist/Rail.app "$stage/root/Applications/Rail.app"
cp ../rail "$stage/root/usr/local/bin/rail"
info=.dist/Rail.app/Contents/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw -o - "$info")
minimum=$(plutil -extract LSMinimumSystemVersion raw -o - "$info")
pkgbuild --analyze --root "$stage/root" "$stage/components.plist"
plutil -replace 0.BundleIsRelocatable -bool false "$stage/components.plist"
pkgbuild --component-plist "$stage/components.plist" --root "$stage/root" --install-location / \
    --identifier io.rail.editor --version "$version" --ownership recommended "$stage/Editor.pkg"
plutil -create xml1 "$stage/requirements.plist"
plutil -insert arch -json "[\"$arch\"]" "$stage/requirements.plist"
plutil -insert os -json "[\"$minimum\"]" "$stage/requirements.plist"
productbuild --synthesize --product "$stage/requirements.plist" --package "$stage/Editor.pkg" "$stage/Distribution"
productbuild --distribution "$stage/Distribution" --package-path "$stage" \
    ${sign[@]+"${sign[@]}"} "$stage/$output"
if [[ "$output" == *-candidate.pkg ]]; then
  pkgutil --check-signature "$stage/$output"
  echo "Signed candidate. Notarization and release verification still required."
fi
mv "$stage/$output" ".dist/$output"
echo "$PWD/.dist/$output"
