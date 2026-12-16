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

# The app bundle.
APP=.build/WattBar.app
VERSION=$(scripts/bundle-app.sh .build/release/WattBarApp "$APP")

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
