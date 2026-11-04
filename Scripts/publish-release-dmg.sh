#!/bin/zsh
# Attach one architecture DMG to the GitHub Release for the current tag (or the
# Info.plist version for manual runs). Each CI architecture leg calls this on its
# own, so a slow or failed leg never blocks another leg's installer from shipping.
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
DMG_PATH="${1:-}"
INFO_PLIST="${IMAGEBENCH_INFO_PLIST:-$ROOT_DIR/Packaging/Info.plist}"
CHANGELOG="${IMAGEBENCH_CHANGELOG:-$ROOT_DIR/CHANGELOG.md}"
RETRY_DELAY="${IMAGEBENCH_RETRY_DELAY:-10}"
MAX_ATTEMPTS=4

if [[ -z "$DMG_PATH" || ! -s "$DMG_PATH" ]]; then
    print -u2 "DMG asset is missing or empty: ${DMG_PATH:-<none>}"
    exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
if [[ -z "$VERSION" ]]; then
    print -u2 "CFBundleShortVersionString is missing in $INFO_PLIST"
    exit 1
fi

if [[ "${DMG_PATH:t}" != "ImageBench-${VERSION}-macos-"*.dmg ]]; then
    print -u2 "DMG ${DMG_PATH:t} does not match bundle version ${VERSION}."
    exit 1
fi

if [[ "${GITHUB_REF:-}" == refs/tags/v* ]]; then
    TAG="${GITHUB_REF_NAME:?GITHUB_REF_NAME is required for tag builds}"
    if [[ "$TAG" != "v${VERSION}" && "$TAG" != "v${VERSION}-"* ]]; then
        print -u2 "Tag ${TAG} does not match bundle version ${VERSION} in $INFO_PLIST."
        exit 1
    fi
else
    TAG="v${VERSION}"
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/imagebench-publish.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
NOTES_FILE="$WORK_DIR/release-notes.md"

awk -v ver="$VERSION" '
    $0 ~ "^## " ver "([[:space:]]|$|-)" { in_section = 1; next }
    in_section && /^## / { exit }
    in_section { print }
' "$CHANGELOG" > "$NOTES_FILE"

create_args=(
    "$TAG"
    "$DMG_PATH"
    --target "${GITHUB_SHA:-HEAD}"
    --title "ImageBench ${VERSION}"
)
if [[ "$TAG" == *-* ]]; then
    create_args+=(--prerelease)
fi
if grep -q '[^[:space:]]' "$NOTES_FILE"; then
    create_args+=(--notes-file "$NOTES_FILE")
else
    create_args+=(--generate-notes)
fi

# Both architecture legs may reach this point at once. Whichever creates the
# release first wins; the other falls back to uploading into it on the next attempt.
for (( attempt = 1; attempt <= MAX_ATTEMPTS; attempt++ )); do
    if gh release view "$TAG" >/dev/null 2>&1; then
        if gh release upload "$TAG" "$DMG_PATH" --clobber; then
            print "Attached ${DMG_PATH:t} to existing release $TAG."
            exit 0
        fi
    elif gh release create "${create_args[@]}"; then
        print "Created release $TAG with ${DMG_PATH:t}."
        exit 0
    fi
    if (( attempt < MAX_ATTEMPTS )); then
        print "Release publish attempt ${attempt} of ${MAX_ATTEMPTS} failed; retrying in ${RETRY_DELAY}s."
        sleep "$RETRY_DELAY"
    fi
done

print -u2 "Failed to publish ${DMG_PATH:t} to release $TAG after ${MAX_ATTEMPTS} attempts."
exit 1
