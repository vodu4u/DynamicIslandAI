#!/bin/zsh
# Builds "build/AI Island.app". Works with the Command Line Tools only (no Xcode).
#
#   ./scripts/build-app.sh                 # this Mac's architecture, signed with a local identity if present
#   UNIVERSAL=1 ./scripts/build-app.sh     # Apple Silicon + Intel in one binary
#   SIGN=adhoc ./scripts/build-app.sh      # ad-hoc signature (used for public releases)
#   VERSION=1.2.0 ./scripts/build-app.sh   # version shown in Finder / About
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-$(cat VERSION 2>/dev/null || echo 0.0.0)}"
BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP="build/AI Island.app"

# Swift 6.4's build system doesn't tell the linker which SDK it is, and the app then says it was made for macOS 15:
# macOS would run it with the old looks and behaviour.
SDK="$(xcrun --show-sdk-path)"
LINK=(-Xlinker -syslibroot -Xlinker "$SDK" -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$SDK")

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    # SwiftPM's multi-arch build needs Xcode's build system, so build each slice and merge them.
    for arch in arm64 x86_64; do swift build -c release --arch "$arch" "${LINK[@]}"; done
    BIN="$(mktemp -d)/AIIsland"
    lipo -create \
        "$(swift build -c release --arch arm64 --show-bin-path)/AIIsland" \
        "$(swift build -c release --arch x86_64 --show-bin-path)/AIIsland" \
        -output "$BIN"
else
    swift build -c release "${LINK[@]}"
    BIN="$(swift build -c release --show-bin-path)/AIIsland"
fi

MADE_FOR="$(vtool -show-build "$BIN" | awk '$1 == "sdk" {print $2; exit}')"
[[ "$MADE_FOR" == "$(xcrun --show-sdk-version)" ]] || { echo "error: the binary says SDK $MADE_FOR, not $(xcrun --show-sdk-version)" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AIIsland"
[[ -f Resources/AppIcon.icns ]] || swift scripts/make-icon.swift
strip -x "$APP/Contents/MacOS/AIIsland" # local symbols: a third of the binary, unused at run time
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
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
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

# Local builds: a stable local identity ("AI Island Local") if one exists; releases: ad-hoc.
IDENTITY=""
if [[ "${SIGN:-local}" != "adhoc" ]]; then
    IDENTITY="$(security find-identity -p codesigning 2>/dev/null | awk '/"AI Island Local"/ {print $2; exit}')"
fi
codesign --force --sign "${IDENTITY:--}" --timestamp=none "$APP"
echo "Built: $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/AIIsland"))"
