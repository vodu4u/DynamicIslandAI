#!/bin/zsh
# Packages a universal, ad-hoc-signed release: dist/AI-Island-macOS.zip (+ .sha256).
# The file name stays the same across versions so ".../releases/latest/download/AI-Island-macOS.zip" always works.
#   ./scripts/release.sh            # version from the VERSION file
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(cat VERSION)"
UNIVERSAL=1 SIGN=adhoc VERSION="$VERSION" ./scripts/build-app.sh

mkdir -p dist
ZIP="dist/AI-Island-macOS.zip"
rm -f "$ZIP"
# ditto keeps the bundle's extended attributes and code signature intact.
ditto -c -k --sequesterRsrc --keepParent "build/AI Island.app" "$ZIP"
(cd dist && shasum -a 256 "$(basename "$ZIP")") | tee "$ZIP.sha256" # bare name: `shasum -c` works next to the download
echo "Release archive: $ZIP (version $VERSION)"
