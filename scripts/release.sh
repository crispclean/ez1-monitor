#!/bin/zsh
# Build, sign and publish a release of WattBar.app (with the `wattbar` command inside)
# as a GitHub release, then point the Homebrew cask at it.
#
#   scripts/release.sh            # version from Sources/WattCore/Version.swift
#
# First: bump the version, add its CHANGELOG section, commit, tag vX.Y.Z and push.
# Signing: ad hoc by default. With SIGN_IDENTITY="Developer ID Application: …" and
# NOTARY_PROFILE (see `xcrun notarytool store-credentials`), the app is also notarized.
# TAP points at a checkout of crispclean/homebrew-wattbar (default ../homebrew-wattbar).
set -euo pipefail
cd "${0:A:h}/.."

VERSION=$(sed -n 's/.*wattBarVersion = "\(.*\)"/\1/p' Sources/WattCore/Version.swift)
TAG="v$VERSION"
TAP=${TAP:-../homebrew-wattbar}
git rev-parse "$TAG" >/dev/null 2>&1 || { echo "Tag $TAG missing: commit, tag and push first."; exit 1; }

# Universal: Apple silicon and Intel.
swift build -c release --arch arm64 --arch x86_64 --product wattbar
swift build -c release --arch arm64 --arch x86_64 --product WattBarApp
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)

OUT=.build/release-$VERSION
rm -rf "$OUT" && mkdir -p "$OUT"
scripts/bundle-app.sh "$BIN/WattBarApp" "$OUT/WattBar.app" "$BIN/wattbar" >/dev/null
ZIP="$OUT/WattBar-$VERSION.zip"
ditto -c -k --keepParent "$OUT/WattBar.app" "$ZIP"

if [[ -n ${NOTARY_PROFILE:-} ]]; then
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUT/WattBar.app"
  rm "$ZIP" && ditto -c -k --keepParent "$OUT/WattBar.app" "$ZIP"
fi
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)

# Release notes: this version's CHANGELOG section.
NOTES=$(awk -v v="$VERSION" '/^## /{p = index($0, "## " v " ") == 1; next} p' CHANGELOG.md)
gh release create "$TAG" "$ZIP" --title "WattBar $VERSION" --notes "$NOTES"

# The cask: new version and checksum.
CASK="$TAP/Casks/wattbar.rb"
sed -i '' -e "s/^  version \".*\"/  version \"$VERSION\"/" -e "s/^  sha256 \".*\"/  sha256 \"$SHA\"/" "$CASK"
git -C "$TAP" commit -qam "WattBar $VERSION" && git -C "$TAP" push -q
echo "Released WattBar $VERSION ($SHA) and updated the cask."
