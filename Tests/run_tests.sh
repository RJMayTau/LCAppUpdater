#!/bin/sh
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MACHO_OUT="${TMPDIR:-/tmp}/lcappupdater-macho-tests"
RELEASE_OUT="${TMPDIR:-/tmp}/lcappupdater-release-tests"
ARCHIVE_OUT="${TMPDIR:-/tmp}/lcappupdater-archive-tests"
DISPLAY_OUT="${TMPDIR:-/tmp}/lcappupdater-display-tests"
STATE_OUT="${TMPDIR:-/tmp}/lcappupdater-tweak-state-tests"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterMachO.m" \
  "$ROOT/Tests/LCUpdaterMachOTests.m" \
  -o "$MACHO_OUT"

"$MACHO_OUT"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterReleaseSelection.m" \
  "$ROOT/Tests/LCUpdaterReleaseSelectionTests.m" \
  -o "$RELEASE_OUT"

"$RELEASE_OUT"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterArchivePolicy.m" \
  "$ROOT/Tests/LCUpdaterArchivePolicyTests.m" \
  -o "$ARCHIVE_OUT"

"$ARCHIVE_OUT"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterDisplayPolicy.m" \
  "$ROOT/Tests/LCUpdaterDisplayPolicyTests.m" \
  -o "$DISPLAY_OUT"

"$DISPLAY_OUT"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterTweakState.m" \
  "$ROOT/Tests/LCUpdaterTweakStateTests.m" \
  -o "$STATE_OUT"

"$STATE_OUT"

BROWSE_OUT="${TMPDIR:-/tmp}/lcappupdater-browse-policy-tests"

xcrun clang \
  -fobjc-arc \
  -framework Foundation \
  -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterBrowsePolicy.m" \
  "$ROOT/Tests/LCUpdaterBrowsePolicyTests.m" \
  -o "$BROWSE_OUT"

"$BROWSE_OUT"
