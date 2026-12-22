#!/bin/bash
# Build build/Pane.app.
#   ./build.sh                       full build: bundles a Python 3.12 runtime + dependencies, so Pane runs without this
#                                    checkout or uv. Signs with your "Apple Development" identity if the keychain has one
#                                    (a stable identity keeps macOS's Local Network / volume grants across rebuilds), else ad hoc.
#   BUNDLE=0 ./build.sh              dev build: no runtime, the app launches `uv run` in the repo (fast to rebuild).
#   SIGN_IDENTITY="Developer ID Application: ..." DIST=1 ./build.sh
#                                    release signing: hardened runtime + secure timestamp (needed for notarization).
#   ./release.sh                     DIST build -> Pane-<version>.dmg -> notarize + staple (see that script).
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
BUNDLE="${BUNDLE:-1}"
VERSION="$(sed -nE 's/^version = "([^"]+)".*/\1/p' "$ROOT/pyproject.toml" | head -1)"
swift build -c release
APP="build/Pane.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/IPhoneMirror "$APP/Contents/MacOS/IPhoneMirror"
mkdir -p "$APP/Contents/Resources"
cp Resources/skin.css Resources/skin.js Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/splash.html Resources/splash-icon.png "$APP/Contents/Resources/"

# ---- bundled Python runtime -------------------------------------------------------------------------------------------
RT="$APP/Contents/Resources/runtime"
if [ "$BUNDLE" = 1 ]; then
  KEY="$(cat "$ROOT/pyproject.toml" "$ROOT"/src/iphone_mcp/*.py | shasum | cut -c1-12)"
  CACHE="build/runtime-cache/$KEY"
  if [ ! -d "$CACHE/python" ]; then
    echo "Building Python runtime ($KEY)…"
    rm -rf build/runtime-cache && mkdir -p "$CACHE"
    PYBIN="$(uv python find --managed-python 3.12 2>/dev/null || true)"
    [ -n "$PYBIN" ] || { uv python install 3.12 >/dev/null; PYBIN="$(uv python find --managed-python 3.12)"; }
    PYROOT="$(dirname "$(dirname "$(readlink -f "$PYBIN")")")"
    ditto "$PYROOT" "$CACHE/python"
    # Trim what a mirror app never uses.
    rm -rf "$CACHE/python/BUILD" "$CACHE/python/include" "$CACHE/python/share" \
           "$CACHE/python/lib/python3.12/test" "$CACHE/python/lib/python3.12/idlelib" \
           "$CACHE/python/lib/python3.12/tkinter" "$CACHE/python/lib/python3.12/turtledemo" \
           "$CACHE/python/lib/python3.12/ensurepip" "$CACHE/python/lib/python3.12/lib2to3" \
           "$CACHE/python/lib/python3.12/config-3.12-darwin" "$CACHE/python/lib/itcl"* "$CACHE/python/lib/tcl"* "$CACHE/python/lib/tk"* \
           "$CACHE/python/lib/libtcl"* "$CACHE/python/lib/libtk"* "$CACHE/python/lib/Tk"* 2>/dev/null || true
    find "$CACHE/python/bin" -type f ! -name 'python3.12' -delete 2>/dev/null || true
    find "$CACHE/python/bin" -type l -delete 2>/dev/null || true
    rm -f "$CACHE/python/lib/python3.12/EXTERNALLY-MANAGED"
    uv pip install --quiet --python "$CACHE/python/bin/python3.12" --target "$CACHE/site-packages" --no-compile "$ROOT"
    find "$CACHE/site-packages" -type d \( -name tests -o -name test -o -name __pycache__ \) -prune -exec rm -rf {} + 2>/dev/null || true
    # pymobiledevice3 drags in its interactive-shell stack (IPython, jedi, ...); Pane never starts that shell.
    for pkg in jedi parso IPython pexpect ptyprocess matplotlib_inline traitlets stack_data executing asttokens \
               pure_eval decorator; do
      rm -rf "$CACHE/site-packages/$pkg" "$CACHE/site-packages/$pkg"-*.dist-info 2>/dev/null || true
    done
    rm -rf "$CACHE/python/lib/python3.12/site-packages"
    rm -rf "$CACHE/site-packages/bin" "$CACHE"/site-packages/*.dist-info/RECORD
    # Prove the pruned runtime still imports everything Pane uses; a broken prune must fail the build, not ship.
    PYTHONPATH="$CACHE/site-packages" PYTHONDONTWRITEBYTECODE=1 "$CACHE/python/bin/python3.12" -I -c \
      "import sys; sys.path.insert(0, '$CACHE/site-packages'); import iphone_mcp.mirror, iphone_mcp.server, iphone_mcp.engine; print('runtime import check ok')" \
      2>&1 | grep -v -iE "warn" || { echo "runtime import check FAILED"; rm -rf "$CACHE"; exit 1; }
    # The release is public: nothing of the build machine's home folder may ship (sysconfig data, dylib id, bytecode paths).
    install_name_tool -id @rpath/libpython3.12.dylib "$CACHE/python/lib/libpython3.12.dylib" 2>/dev/null || true
    grep -rIl "$HOME" "$CACHE" 2>/dev/null | xargs -I{} sed -i '' "s#$HOME#/Pane#g" {} 2>/dev/null || true
    find "$CACHE" -type d -name __pycache__ -prune -exec rm -rf {} + 2>/dev/null || true
    # Pre-compile: the signed bundle is read-only to us, so Python must never write .pyc files at run time.
    # -s/-p rewrite the recorded source paths so tracebacks (and the pyc files) carry no build-machine path.
    "$CACHE/python/bin/python3.12" -m compileall -q -f -j 0 -s "$CACHE" -p /Pane/runtime "$CACHE/python/lib" "$CACHE/site-packages" >/dev/null || true
    if grep -rla "$HOME" "$CACHE" 2>/dev/null | head -3 | grep -q .; then
      echo "runtime still contains $HOME; refusing to ship"; grep -rla "$HOME" "$CACHE" | head -5; rm -rf "$CACHE"; exit 1
    fi
  fi
  rm -rf "$RT" && mkdir -p "$RT"
  ditto "$CACHE/python" "$RT/python" && ditto "$CACHE/site-packages" "$RT/site-packages"
fi

# ---- Info.plist ---------------------------------------------------------------------------------------------------------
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
 <key>CFBundleShortVersionString</key><string>${VERSION:-1.0.0}</string>
 <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
 <key>NSHumanReadableCopyright</key><string>Copyright 2026 Ceero ApS</string>
 <key>NSLocalNetworkUsageDescription</key><string>Pane finds your iPhone on the local Wi-Fi network so it can mirror it without a cable.</string>
 <key>NSBonjourServices</key><array><string>_remotepairing._tcp</string><string>_remotepairing-manual-pairing._tcp</string><string>_apple-mobdev2._tcp</string><string>_remoted._tcp</string></array>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
 <key>NSHighResolutionCapable</key><true/>
 <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
$([ "$BUNDLE" = 1 ] || echo " <key>ProjectRoot</key><string>$ROOT</string>")
</dict></plist>
PLIST

# ---- signing (inside-out: every Mach-O in the runtime first, then the app) ------------------------------------------------
IDENT="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 "Apple Development" | sed -E 's/.*"(.*)".*/\1/')}"
IDENT="${IDENT:--}"
OPTS=(--force --sign "$IDENT" --entitlements Pane.entitlements)
[ "${DIST:-0}" = 1 ] && OPTS+=(--options runtime --timestamp)
if [ "$BUNDLE" = 1 ]; then
  find "$RT" -type f \( -name '*.so' -o -name '*.dylib' -o -path '*/python/bin/*' \) -print0 \
    | xargs -0 -n 40 -P 4 codesign "${OPTS[@]}" 2>&1 | grep -vE "replacing existing signature" || true
fi
codesign "${OPTS[@]}" "$APP" 2>&1 | grep -vE "replacing existing signature" || true
codesign --verify --deep --strict "$APP" && echo "Signed with: $([ "$IDENT" = "-" ] && echo ad hoc || echo "$IDENT")$([ "${DIST:-0}" = 1 ] && echo " (hardened runtime)")"
[ "$BUNDLE" = 1 ] && echo "Runtime: $(du -sh "$RT" | cut -f1) bundled"
echo "Built: $PWD/$APP"
