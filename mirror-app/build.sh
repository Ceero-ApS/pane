#!/bin/bash
# Build "Pane.app" next to this script (ad-hoc signed, local use).
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
swift build -c release
APP="build/Pane.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/IPhoneMirror "$APP/Contents/MacOS/IPhoneMirror"
mkdir -p "$APP/Contents/Resources" && cp Resources/skin.css Resources/skin.js Resources/AppIcon.icns Resources/MenuBarIcon.png "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>CFBundleName</key><string>Pane</string>
 <key>CFBundleDisplayName</key><string>Pane</string>
 <key>CFBundleIconFile</key><string>AppIcon</string>
 <key>CFBundleIdentifier</key><string>dk.ceero.iphone-mirror</string>
 <key>CFBundleExecutable</key><string>IPhoneMirror</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleVersion</key><string>1</string>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
 <key>ProjectRoot</key><string>$ROOT</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built: $PWD/$APP"
