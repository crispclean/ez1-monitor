#!/bin/zsh
# Build EZ1Bar, wrap it in an app bundle and install it to ~/Applications.
set -euo pipefail
cd "${0:A:h}"

swift build -c release

APP=.build/EZ1Bar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/EZ1Bar "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.ez1.bar</string>
  <key>CFBundleName</key><string>EZ1Bar</string>
  <key>CFBundleDisplayName</key><string>EZ1 Solar</string>
  <key>CFBundleExecutable</key><string>EZ1Bar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
codesign --force --sign - "$APP"

pkill -x EZ1Bar 2>/dev/null || true
mkdir -p ~/Applications
rm -rf ~/Applications/EZ1Bar.app
cp -R "$APP" ~/Applications/
open ~/Applications/EZ1Bar.app
echo "Installed ~/Applications/EZ1Bar.app"
