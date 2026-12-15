#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
: "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple team ID}"
: "${OSXLAND_SIGN_ID:?Set OSXLAND_SIGN_ID to your Developer ID Application identity}"
BUILD_DIR="$ROOT/build/debug-canonical.noindex"
SPARKLE_FRAMEWORK=${1:-"$ROOT/build/audit-harness/Sparkle.xcframework"}
SPARKLE_FRAMEWORK=$(cd "$SPARKLE_FRAMEWORK" && pwd)
GIT_REVISION=$(git -C "$ROOT" rev-parse --short=12 HEAD)
CONTENT_HASH=$(
    find "$ROOT/OsXLand" -type f -print0 \
        | sort -z \
        | xargs -0 shasum -a 256
    shasum -a 256 "$ROOT/OsXLand/Info.plist" "$ROOT/project.yml"
)
CONTENT_HASH=$(printf '%s' "$CONTENT_HASH" | shasum -a 256 | cut -c1-12)
SOURCE_REVISION="$GIT_REVISION+$CONTENT_HASH"
APP="$BUILD_DIR/Build/Products/Debug/OsXLand Debug.app"
SPEC="$BUILD_DIR/project.yml"
PROJECT_DIR="$BUILD_DIR"

test -d "$SPARKLE_FRAMEWORK"
mkdir -p "$BUILD_DIR" "$PROJECT_DIR"
cp "$ROOT/project.yml" "$SPEC"
perl -0pi -e 's/packages:\n  Sparkle:\n    url: https:\/\/github\.com\/sparkle-project\/Sparkle\n    from: "2\.6\.0"\n\n//' "$SPEC"
SPARKLE_FRAMEWORK="$SPARKLE_FRAMEWORK" perl -0pi -e 's/- package: Sparkle/- framework: $ENV{SPARKLE_FRAMEWORK}/g' "$SPEC"
ROOT="$ROOT" perl -0pi -e 's{(?<=: )OsXLand/}{$ENV{ROOT}/OsXLand/}g; s{(?m)^(\s+- )(OsXLand|OsXLandPractice)$}{$1$ENV{ROOT}/$2}g; s{(?m)^(\s+- )OsXLandTests$}{$1$ENV{ROOT}/OsXLandTests}g' "$SPEC"
if rg -q 'packages:|package: Sparkle' "$SPEC"; then
    echo "ERROR: unresolved Sparkle package dependency in generated spec" >&2
    exit 1
fi
test "$(rg -c --fixed-strings "framework: $SPARKLE_FRAMEWORK" "$SPEC")" = 1
xcodegen generate --spec "$SPEC" --project "$PROJECT_DIR"
xcodebuild \
    -project "$PROJECT_DIR/OsXLand.xcodeproj" \
    -scheme "OsXLand Debug" \
    -configuration Debug \
    -derivedDataPath "$BUILD_DIR" \
    -destination 'generic/platform=macOS' \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO \
    OSXLAND_SOURCE_REVISION="$SOURCE_REVISION" \
    CODE_SIGN_IDENTITY="$OSXLAND_SIGN_ID" \
    CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
    clean build

test -d "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
SIGNATURE=$(codesign -dvv "$APP" 2>&1)
printf '%s\n' "$SIGNATURE" | rg -qxF "TeamIdentifier=$DEVELOPMENT_TEAM"
printf '%s\n' "$SIGNATURE" | rg -qxF "Authority=$OSXLAND_SIGN_ID"
test "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" = 'com.jhayonline.OsXLand.debug'
test "$(plutil -extract CFBundleName raw "$APP/Contents/Info.plist")" = 'OsXLand Debug'
test "$(plutil -extract OsXLandSourceRevision raw "$APP/Contents/Info.plist")" = "$SOURCE_REVISION"
while IFS= read -r -d '' binary; do
    if file "$binary" | rg -q 'Mach-O'; then
        lipo "$binary" -verify_arch arm64 x86_64
    fi
done < <(find "$APP" -type f -print0)
shasum -a 256 "$APP/Contents/MacOS/OsXLand Debug"
echo "$APP"
