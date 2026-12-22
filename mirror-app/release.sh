#!/bin/bash
# Release build: Developer ID signed (hardened runtime) Pane.app -> build/Pane-<version>.dmg -> notarize -> staple.
#
#   ./release.sh                          build + sign + DMG; notarizes only if NOTARY_PROFILE is set
#   NOTARY_PROFILE=pane ./release.sh      ... and submits to Apple, waits, staples the ticket to the app and the DMG
#
# One-time notarization setup (you type the credentials, nothing here stores or reads them):
#   xcrun notarytool store-credentials pane --apple-id <apple id> --team-id NQR4JSRH2X     # prompts for an app-specific password
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
VERSION="$(sed -nE 's/^version = "([^"]+)".*/\1/p' "$ROOT/pyproject.toml" | head -1)"
IDENT="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | sed -E 's/.*"(.*)".*/\1/')}"
[ -n "$IDENT" ] || { echo "No 'Developer ID Application' identity in the keychain; set SIGN_IDENTITY."; exit 1; }
echo "Signing as: $IDENT"

DIST=1 BUNDLE=1 SIGN_IDENTITY="$IDENT" ./build.sh
APP="build/Pane.app"
DMG="build/Pane-$VERSION.dmg"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/pane-dmg.XXXXXX")"
trap 'rm -r "${STAGE:?}"' EXIT
ditto "$APP" "$STAGE/Pane.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Pane" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$DMG"
codesign --force --sign "$IDENT" --timestamp "$DMG"
echo "DMG: $PWD/$DMG ($(du -h "$DMG" | cut -f1))"

if [ -z "${NOTARY_PROFILE:-}" ]; then
  echo "Not notarized: NOTARY_PROFILE is not set (see the header of this script). Gatekeeper will warn on other Macs until you do."
  spctl --assess --type execute -v "$APP" 2>&1 | head -2 || true
  exit 0
fi
xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler staple "$APP"
spctl --assess --type execute -v "$APP"
echo "Notarized and stapled: $PWD/$DMG"
