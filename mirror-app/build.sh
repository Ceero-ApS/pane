#!/bin/bash
# Build "Pane.app" next to this script.
#   ./build.sh                  signs with your "Apple Development" identity if the keychain has one (stable identity =>
#                               macOS keeps Pane's Local Network / removable-volume grants across rebuilds), else ad hoc.
#   SIGN_IDENTITY="Developer ID Application: ..." DIST=1 ./build.sh   hardened runtime, for notarization (see README).
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
swift build -c release
APP="build/Pane.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/IPhoneMirror "$APP/Contents/MacOS/IPhoneMirror"
mkdir -p "$APP/Contents/Resources" && cp Resources/skin.css Resources/skin.js Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/splash.html Resources/splash-icon.png "$APP/Contents/Resources/"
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
 <key>CFBundleShortVersionString</key><string>1.0.0</string>
 <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
 <key>NSHumanReadableCopyright</key><string>Copyright 2026 Ceero ApS</string>
 <key>NSLocalNetworkUsageDescription</key><string>Pane finds your iPhone on the local Wi-Fi network so it can mirror it without a cable.</string>
 <key>NSBonjourServices</key><array><string>_remotepairing._tcp</string><string>_remotepairing-manual-pairing._tcp</string><string>_apple-mobdev2._tcp</string><string>_remoted._tcp</string></array>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
 <key>ProjectRoot</key><string>$ROOT</string>
</dict></plist>
PLIST
IDENT="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/.*"(.*)".*/\1/')}"
IDENT="${IDENT:--}"
OPTS=(--force --sign "$IDENT")
[ "${DIST:-0}" = 1 ] && OPTS+=(--options runtime --timestamp)
codesign "${OPTS[@]}" "$APP" 2>&1 | grep -v "replacing existing signature" || true
codesign --verify --strict "$APP" && echo "Signed with: $([ "$IDENT" = "-" ] && echo ad hoc || echo "$IDENT")"
echo "Built: $PWD/$APP"
