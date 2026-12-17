#!/bin/bash
# Submit only the signed installer to Apple. No installation or publication.
set -euo pipefail
cd "$(dirname "$0")/.."
usage() { echo "usage: NOTARY_PROFILE=NAME scripts/notarize.sh arm64|x86_64 --submit|--resume" >&2; exit 2; }
arch="${1:-}"
case "$arch" in
  arm64) package=.dist/Rail-Apple-Silicon-candidate.pkg ;;
  x86_64) package=.dist/Rail-Intel-candidate.pkg ;;
  *) usage ;;
esac
shift
case "$#:$*" in
  1:--submit|1:--resume) ;;
  *) usage ;;
esac
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool Keychain profile name}"
test -s "$package" || { echo "Build a signed candidate with scripts/package.sh $arch --distribution." >&2; exit 1; }
digest() { shasum -a 256 "$package" | awk '{print $1}'; }
hash=$(digest)
receipt=".dist/notary-$hash.plist"
auth=(--keychain-profile "$NOTARY_PROFILE")
if [[ "$1" == --submit ]]; then
  if [[ -e "$receipt" ]]; then
    echo "This package already has a submission. Use --resume." >&2
    exit 1
  fi
  scripts/verify_package.sh "$arch" --candidate
  [[ $(digest) == "$hash" ]] || { echo "Candidate changed during verification." >&2; exit 1; }
  tmp=$(mktemp .dist/submission.XXXXXX)
  trap 'rm -f "$tmp"' EXIT
  xcrun notarytool submit "$package" "${auth[@]}" --no-wait --output-format plist > "$tmp"
  mv "$tmp" "$receipt"
fi
test -s "$receipt" || { echo "No saved submission for this exact candidate." >&2; exit 1; }
id=$(plutil -extract id raw -o - "$receipt")
echo "Apple submission $id. If interrupted, use --resume with this candidate."
# wait can fail on timeout or rejection. Only staple after an explicit Accepted result.
if ! result=$(xcrun notarytool wait "$id" "${auth[@]}" --timeout 30m --output-format plist) ||
   [[ $(plutil -extract status raw -o - - <<< "$result") != Accepted ]]; then
  xcrun notarytool log "$id" "${auth[@]}" ".dist/notary-$id.json" || true
  echo "Acceptance unconfirmed. Check the submission status and any log in .dist." >&2
  exit 1
fi
[[ $(digest) == "$hash" ]] || { echo "Candidate changed during notarization." >&2; exit 1; }
xcrun stapler staple "$package"
scripts/verify_package.sh "$arch" --public
shasum -a 256 "$package"
