#!/bin/bash
# MacMarkDown - Release DMG Packager
# Usage: ./scripts/package.sh [debug|release] [--skip-build]
# Output: dist/MacMarkDown-v<version>.dmg
#
# Distribution policy: published macOS builds are always .dmg disk images,
# never .zip archives. The disk image contains MacMarkDown.app and an
# Applications symlink for drag-and-drop installation.
#
# By default this builds the selected configuration (release) with build.sh,
# then packages the resulting app. Pass --skip-build to package an existing
# build under .derived/Build/Products/.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$PROJECT_DIR/.derived"
DIST_DIR="$PROJECT_DIR/dist"
CONFIGURATION="release"
SKIP_BUILD=false

for arg in "$@"; do
    case "$arg" in
        debug|release)
            CONFIGURATION="$arg"
            ;;
        --skip-build)
            SKIP_BUILD=true
            ;;
        *)
            echo "Usage: $0 [debug|release] [--skip-build]" >&2
            exit 2
            ;;
    esac
done

if [ "$CONFIGURATION" = "release" ]; then
    OFFICIAL_CONFIG="Release"
else
    OFFICIAL_CONFIG="Debug"
fi

echo "============================================"
echo "  MacMarkDown - DMG Packager"
echo "  Configuration: $OFFICIAL_CONFIG"
echo "============================================"

if [ "$SKIP_BUILD" = false ]; then
    "$PROJECT_DIR/scripts/build.sh" "$CONFIGURATION"
fi

APP="$DERIVED_DATA/Build/Products/$OFFICIAL_CONFIG/MacMarkDown.app"
if [ ! -d "$APP" ]; then
    echo "ERROR: app bundle not found at $APP" >&2
    echo "Build it first with ./scripts/build.sh $CONFIGURATION" >&2
    exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD_NUMBER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
OUTPUT="$DIST_DIR/MacMarkDown-v${VERSION}.dmg"

STAGING="$DERIVED_DATA/dmg-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING" "$DIST_DIR"
trap 'rm -rf "$STAGING"' EXIT

echo ""
echo "[1/2] Staging MacMarkDown.app (version $VERSION, build $BUILD_NUMBER)..."
ditto "$APP" "$STAGING/MacMarkDown.app"
ln -s /Applications "$STAGING/Applications"

echo "[2/2] Creating and verifying DMG..."
rm -f "$OUTPUT"
PACKAGE_LOG="$DERIVED_DATA/package.log"
if ! diskutil image create from \
    --volumeName "MacMarkDown ${VERSION}" \
    --format UDZO \
    "$STAGING" \
    "$OUTPUT" > "$PACKAGE_LOG" 2>&1; then
    cat "$PACKAGE_LOG"
    echo "ERROR: failed to create DMG at $OUTPUT" >&2
    exit 1
fi
if ! hdiutil verify "$OUTPUT" >> "$PACKAGE_LOG" 2>&1; then
    cat "$PACKAGE_LOG"
    echo "ERROR: DMG verification failed for $OUTPUT" >&2
    exit 1
fi

echo ""
echo "DMG: $OUTPUT"
echo "Size: $(du -h "$OUTPUT" | awk '{print $1}')"
shasum -a 256 "$OUTPUT"
echo "============================================"
echo "  DMG PACKAGING COMPLETE"
echo "============================================"
