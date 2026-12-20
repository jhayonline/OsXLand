#!/bin/bash
# Builds Kino for this Mac, with the FFmpeg and libass libraries it uses inside
# the app. Needs Xcode, and: brew install xcodegen ffmpeg libass
#
# Usage: scripts/build.sh      → build/Kino.app
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
xcodegen generate --quiet
xcodebuild -project Kino.xcodeproj -scheme Kino -configuration Release \
    -derivedDataPath build/data build -quiet
rm -rf build/previous
mkdir -p build/previous
[ ! -d build/Kino.app ] || mv build/Kino.app build/previous/
ditto build/data/Build/Products/Release/Kino.app build/Kino.app
python3 scripts/bundle-libs.py build/Kino.app
for lib in build/Kino.app/Contents/Frameworks/*.dylib; do codesign --force --sign - "$lib" 2>/dev/null; done
codesign --force --sign - build/Kino.app 2>/dev/null
codesign --verify --deep --strict build/Kino.app
echo "Built $ROOT/build/Kino.app ($(du -sh build/Kino.app | cut -f1 | tr -d ' '))"
