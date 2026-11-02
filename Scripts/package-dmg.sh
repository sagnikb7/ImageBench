#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
APP_DIR="${1:-$ROOT_DIR/dist/ImageBench.app}"
OUTPUT_PATH="${2:-}"
ARCH_NAME="${3:-$(uname -m)}"

if [[ ! -d "$APP_DIR/Contents/MacOS" || ! -f "$APP_DIR/Contents/Info.plist" ]]; then
    print -u2 "Valid app bundle not found: $APP_DIR"
    exit 1
fi

for tool in codesign ditto hdiutil; do
    xcrun --find "$tool" >/dev/null 2>&1 || command -v "$tool" >/dev/null 2>&1 || {
        print -u2 "Required DMG packaging tool is unavailable: $tool"
        exit 1
    }
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"
if [[ -z "$VERSION" ]]; then
    print -u2 "CFBundleShortVersionString is missing in $APP_DIR/Contents/Info.plist"
    exit 1
fi

if [[ -z "$OUTPUT_PATH" ]]; then
    OUTPUT_PATH="${APP_DIR:h}/ImageBench-${VERSION}-macos-${ARCH_NAME}.dmg"
elif [[ -d "$OUTPUT_PATH" ]]; then
    OUTPUT_PATH="${OUTPUT_PATH%/}/ImageBench-${VERSION}-macos-${ARCH_NAME}.dmg"
fi

codesign --verify --deep --strict "$APP_DIR"

OUTPUT_DIR="${OUTPUT_PATH:h}"
mkdir -p "$OUTPUT_DIR"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/imagebench-dmg.XXXXXX")"
STAGE_DIR="$WORK_DIR/stage"
TEMP_DMG="$WORK_DIR/${OUTPUT_PATH:t}"

cleanup() {
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

mkdir -p "$STAGE_DIR"
ditto "$APP_DIR" "$STAGE_DIR/ImageBench.app"
ln -s /Applications "$STAGE_DIR/Applications"

print "Creating DMG: $OUTPUT_PATH"
attempt=1
max_attempts=3
while true; do
    rm -f "$TEMP_DMG"
    if hdiutil create \
        -volname "ImageBench ${VERSION}" \
        -srcfolder "$STAGE_DIR" \
        -fs HFS+ \
        -ov \
        -format UDZO \
        "$TEMP_DMG"; then
        break
    fi
    if (( attempt >= max_attempts )); then
        print -u2 "Failed to create DMG after $max_attempts attempts."
        exit 1
    fi
    print "Retrying hdiutil create (attempt $((attempt + 1)) of $max_attempts)…"
    sleep 2
    ((attempt++))
done

hdiutil verify "$TEMP_DMG"
mv -f "$TEMP_DMG" "$OUTPUT_PATH"
print "Created $OUTPUT_PATH"
