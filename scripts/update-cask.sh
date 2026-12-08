#!/usr/bin/env bash
# Update the Homebrew cask in evadnoob/homebrew-tap to a published release.
# Usage: scripts/update-cask.sh <version>     (for example: scripts/update-cask.sh 1.0.0)
# The sha256 comes from the release's .sha256 file, checked against the downloaded zip.
set -euo pipefail

VERSION="${1:?usage: scripts/update-cask.sh <version>}"
VERSION="${VERSION#v}"
REPOSITORY="evadnoob/mic-input-level-manubar"
TAP="evadnoob/homebrew-tap"
ZIP="MicLevel-${VERSION}.zip"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

gh release download "v${VERSION}" --repo "$REPOSITORY" --pattern "$ZIP" --pattern "$ZIP.sha256" --dir "$WORK"
EXPECTED="$(awk '{print $1}' "$WORK/$ZIP.sha256")"
ACTUAL="$(shasum -a 256 "$WORK/$ZIP" | awk '{print $1}')"
if [[ "$EXPECTED" != "$ACTUAL" ]]; then
    echo "sha256 mismatch for $ZIP: release file says $EXPECTED, download is $ACTUAL" >&2
    exit 1
fi

gh repo clone "$TAP" "$WORK/tap" -- --quiet
CASK="$WORK/tap/Casks/miclevel.rb"
sed -i '' -E \
    -e "s/^  version \".*\"/  version \"${VERSION}\"/" \
    -e "s/^  sha256 \".*\"/  sha256 \"${ACTUAL}\"/" \
    "$CASK"

cd "$WORK/tap"
if git diff --quiet; then
    echo "Cask is already at ${VERSION}"
    exit 0
fi
git diff
git -c user.name="David Boon" -c user.email="david.boon@gmail.com" \
    commit --quiet --all --message "feat: Update miclevel to ${VERSION}"
git push --quiet
echo "Updated ${TAP} Casks/miclevel.rb to ${VERSION}"
