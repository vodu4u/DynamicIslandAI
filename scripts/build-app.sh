#!/bin/zsh
# Builds AIIsland.app (release, arm64) with an ad-hoc signature. Works with Command Line Tools only.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
swift build -c "$CONFIG" --arch arm64
BIN="$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)/AIIsland"

APP="build/AI Island.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AIIsland"
[[ -f Resources/AppIcon.icns ]] || swift scripts/make-icon.swift
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>AI Island</string>
    <key>CFBundleDisplayName</key><string>AI Island</string>
    <key>CFBundleIdentifier</key><string>local.aiisland.app</string>
    <key>CFBundleExecutable</key><string>AIIsland</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# A stable local identity keeps the same code identity across rebuilds, so macOS doesn't
# re-ask for keychain access (e.g. WebKit's WebCrypto key) after every build.
IDENTITY="$(security find-identity -p codesigning 2>/dev/null | awk '/"AI Island Local"/ {print $2; exit}')"
if [[ -n "$IDENTITY" ]]; then
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP"
else
    codesign --force --sign - --timestamp=none "$APP"
fi
echo "Built: $APP"
