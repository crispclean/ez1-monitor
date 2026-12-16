#!/bin/zsh
# Package the built menu bar app as WattBar.app.
#   scripts/bundle-app.sh BINARY OUTPUT.app
# Used by install.sh and the Homebrew formula. Run from the project folder.
set -euo pipefail
BINARY=$1
APP=$2

# The version, from Sources/WattCore/Version.swift; the build number counts commits
# (1 outside a git checkout, as in Homebrew's source tarball).
VERSION=$(sed -n 's/.*wattBarVersion = "\(.*\)"/\1/p' Sources/WattCore/Version.swift)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/WattBar"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"   # made by scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.wattbar.app</string>
  <key>CFBundleName</key><string>WattBar</string>
  <key>CFBundleDisplayName</key><string>WattBar</string>
  <key>CFBundleExecutable</key><string>WattBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"
echo "$VERSION"
