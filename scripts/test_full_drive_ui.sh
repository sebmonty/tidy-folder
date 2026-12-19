#!/bin/bash
# Run from a GUI login session with Accessibility granted to the calling terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
release="build/0.5.5/Tidy Folder.app"
test -f "$release/Contents/Info.plist" || { echo "Package the release first." >&2; exit 1; }
scratch="$(mktemp -d "${TMPDIR:-/tmp}/tidy-fixture-ui.XXXXXXXX")"
bundle="$scratch/Tidy Folder Fixture QA.app"
exe="$bundle/Contents/MacOS/TidyFolder"
pid=""
cleanup() {
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT
swift build --scratch-path .build-ui-check -Xswiftc -D -Xswiftc FIXTURE_QA
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$release/Contents/Resources/TidyFolder.icns" "$bundle/Contents/Resources/"
cp ".build-ui-check/debug/TidyFolder" "$exe"
cp "$release/Contents/Info.plist" "$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.tidy-folder.fixture-qa "$bundle/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string "Tidy Folder Fixture QA" "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
export TIDY_FIXTURE_TRASH_PREVIEW=partial TIDY_FIXTURE_TRASH_RESULT=denied
mkdir -p "$scratch/home"
TIDY_FIXTURE_SUPPORT="$scratch/home" "$exe" &
pid=$!
TIDY_FIXTURE_QA_EXECUTABLE="$exe" swift scripts/full_drive_smoke.swift "$pid"
