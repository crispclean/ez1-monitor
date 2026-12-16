#!/bin/zsh
# Build and install WattBar: the `wattbar` command, its background logger and the
# menu bar app. Run it again after pulling changes.
set -euo pipefail
cd "${0:A:h}"

swift build -c release --product wattbar
swift build -c release --product WattBarApp

# The command, in ~/.local/bin (put that on your PATH).
mkdir -p ~/.local/bin
cp .build/release/wattbar ~/.local/bin/wattbar
codesign --force --sign - ~/.local/bin/wattbar 2>/dev/null

# The version, from Sources/WattCore/Version.swift; the build number counts commits.
VERSION=$(sed -n 's/.*wattBarVersion = "\(.*\)"/\1/p' Sources/WattCore/Version.swift)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)

# The app bundle.
APP=.build/WattBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WattBarApp "$APP/Contents/MacOS/WattBar"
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

# Replace the app from when this project was ez1-monitor.
pkill -x EZ1Bar 2>/dev/null || true
rm -rf ~/Applications/EZ1Bar.app
[[ -L ~/.local/bin/ez1 ]] && rm ~/.local/bin/ez1

pkill -x WattBar 2>/dev/null || true
mkdir -p ~/Applications
rm -rf ~/Applications/WattBar.app
cp -R "$APP" ~/Applications/

# (Re)start the logger with the new binary, once devices are configured.
if ~/.local/bin/wattbar devices >/dev/null 2>&1; then
  ~/.local/bin/wattbar service install
else
  echo "Add your devices, then start the logger:"
  echo "  wattbar devices add apsystems-ez1 <ip>"
  echo "  wattbar service install"
fi

open ~/Applications/WattBar.app
echo "Installed WattBar $VERSION: ~/.local/bin/wattbar and ~/Applications/WattBar.app"
