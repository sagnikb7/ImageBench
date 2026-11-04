#!/bin/zsh
# Regression test for Scripts/publish-release-dmg.sh using a fake `gh` executable.
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
SCRIPT="$ROOT_DIR/Scripts/publish-release-dmg.sh"
WORK_DIR="$(mktemp -d /tmp/imagebench-publish-test.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$WORK_DIR/bin" "$WORK_DIR/state"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 9.9.9' "$WORK_DIR/Info.plist" >/dev/null
print -r -- $'# Changelog\n\n## Unreleased\n\n- Pending\n\n## 9.9.9 - 2026-01-01\n\nTested release notes.\n\n## 9.9.8 - 2025-12-01\n\nOld notes.' > "$WORK_DIR/CHANGELOG.md"
print 'fake dmg' > "$WORK_DIR/ImageBench-9.9.9-macos-arm64.dmg"

cat > "$WORK_DIR/bin/gh" <<'FAKE_GH'
#!/bin/zsh
print -r -- "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
    "release view")
        [[ -f "$FAKE_GH_STATE/exists" ]]
        ;;
    "release create")
        # Simulate losing a creation race: the release appears, but our create fails.
        if [[ -f "$FAKE_GH_STATE/race" ]]; then
            rm -f "$FAKE_GH_STATE/race"
            touch "$FAKE_GH_STATE/exists"
            exit 1
        fi
        touch "$FAKE_GH_STATE/exists"
        ;;
    "release upload")
        if [[ -f "$FAKE_GH_STATE/upload-flake" ]]; then
            rm -f "$FAKE_GH_STATE/upload-flake"
            exit 1
        fi
        ;;
esac
FAKE_GH
chmod +x "$WORK_DIR/bin/gh"

export PATH="$WORK_DIR/bin:$PATH"
export FAKE_GH_LOG="$WORK_DIR/gh.log"
export FAKE_GH_STATE="$WORK_DIR/state"
export IMAGEBENCH_INFO_PLIST="$WORK_DIR/Info.plist"
export IMAGEBENCH_CHANGELOG="$WORK_DIR/CHANGELOG.md"
export IMAGEBENCH_RETRY_DELAY=0
export GITHUB_SHA="abc123"
DMG="$WORK_DIR/ImageBench-9.9.9-macos-arm64.dmg"

reset() {
    rm -f "$FAKE_GH_LOG" "$FAKE_GH_STATE/exists" "$FAKE_GH_STATE/race" "$FAKE_GH_STATE/upload-flake"
    : > "$FAKE_GH_LOG"
}

# A tag that disagrees with the bundle version must not touch GitHub.
reset
if GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1; then
    print -u2 "Publish unexpectedly accepted a mismatched tag"
    exit 1
fi
grep -q 'does not match bundle version' "$WORK_DIR/out"
[[ ! -s "$FAKE_GH_LOG" ]]

# A missing DMG fails before any release call.
reset
if GITHUB_REF=refs/tags/v9.9.9 GITHUB_REF_NAME=v9.9.9 "$SCRIPT" "$WORK_DIR/missing.dmg" > "$WORK_DIR/out" 2>&1; then
    print -u2 "Publish unexpectedly accepted a missing DMG"
    exit 1
fi
[[ ! -s "$FAKE_GH_LOG" ]]

# First leg creates the release with the changelog section as notes.
reset
GITHUB_REF=refs/tags/v9.9.9 GITHUB_REF_NAME=v9.9.9 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
grep -q '^release create v9.9.9 .*ImageBench-9.9.9-macos-arm64.dmg --target abc123 --title ImageBench 9.9.9 --notes-file ' "$FAKE_GH_LOG"
! grep -q -- '--prerelease' "$FAKE_GH_LOG"

# Second leg uploads into the existing release.
GITHUB_REF=refs/tags/v9.9.9 GITHUB_REF_NAME=v9.9.9 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
grep -q '^release upload v9.9.9 .*ImageBench-9.9.9-macos-arm64.dmg --clobber' "$FAKE_GH_LOG"

# Losing a creation race falls back to uploading into the winner's release.
reset
touch "$FAKE_GH_STATE/race"
GITHUB_REF=refs/tags/v9.9.9 GITHUB_REF_NAME=v9.9.9 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
grep -q '^release upload v9.9.9 ' "$FAKE_GH_LOG"

# A transient upload failure is retried.
reset
touch "$FAKE_GH_STATE/exists" "$FAKE_GH_STATE/upload-flake"
GITHUB_REF=refs/tags/v9.9.9 GITHUB_REF_NAME=v9.9.9 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
[[ "$(grep -c '^release upload' "$FAKE_GH_LOG")" == 2 ]]

# Pre-release tags are published as pre-releases.
reset
GITHUB_REF=refs/tags/v9.9.9-beta.1 GITHUB_REF_NAME=v9.9.9-beta.1 "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
grep -q -- '--prerelease' "$FAKE_GH_LOG"

# Manual dispatch derives the tag from the bundle version.
reset
GITHUB_REF=refs/heads/main GITHUB_REF_NAME=main "$SCRIPT" "$DMG" > "$WORK_DIR/out" 2>&1
grep -q '^release create v9.9.9 ' "$FAKE_GH_LOG"

print 'Publish-release regression passed: tag validation, race fallback, retries, and pre-releases.'
