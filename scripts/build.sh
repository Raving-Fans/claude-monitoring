#!/bin/bash
# Baut Claude Monitoring.app nach build/. Braucht nur die Xcode Command Line Tools.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build"
APP="$OUT/Claude Monitoring.app"
BIN="$APP/Contents/MacOS/SessionDeck"
RES="$APP/Contents/Resources"
VERSION="${1:-1.0.0}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES"

echo "Kompiliere Swift ..."
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  -framework AppKit -framework WebKit -framework Carbon -framework UserNotifications \
  "$ROOT"/Sources/*.swift -o "$BIN"

echo "Kopiere Oberflaeche ..."
cp -R "$ROOT/ui" "$RES/ui"

# App-Icon aus dem Original-Logo
if command -v iconutil >/dev/null 2>&1; then
  ICONSET="$OUT/AppIcon.iconset"; rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  for s in 16 32 64 128 256 512; do
    sips -z $s $s "$ROOT/ui/img/logo.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s*2)); sips -z $d $d "$ROOT/ui/img/logo.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns" && rm -rf "$ICONSET"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Claude Monitoring</string>
  <key>CFBundleDisplayName</key><string>Claude Monitoring</string>
  <key>CFBundleIdentifier</key><string>de.raving-fans.session-deck</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>SessionDeck</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>CMPromo</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Claude Monitoring wechselt zu dem Terminal-Fenster, in dem deine Claude-Code-Session laeuft.</string>
  <key>NSHumanReadableCopyright</key><string>Raving Fans</string>
</dict></plist>
PLIST

echo "Signiere (ad hoc) ..."
codesign --force --sign - --identifier de.raving-fans.session-deck "$APP" >/dev/null
echo "Fertig: $APP"
