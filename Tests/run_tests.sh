#!/bin/sh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RING_POLICY_OUT="${TMPDIR:-/tmp}/lcappupdater-ring-policy-tests"
xcrun clang -fobjc-arc -framework Foundation -framework CoreGraphics -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterRingPolicy.m" \
  "$ROOT/Tests/LCUpdaterRingPolicyTests.m" \
  -o "$RING_POLICY_OUT"
"$RING_POLICY_OUT"
"$FOLLOW_POLICY_OUT"

RANGE_DOWNLOAD_OUT="${TMPDIR:-/tmp}/lcappupdater-range-download-policy-tests"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterRangeDownloadPolicy.m" \
  "$ROOT/Tests/LCUpdaterRangeDownloadPolicyTests.m" \
  -o "$RANGE_DOWNLOAD_OUT"
"$RANGE_DOWNLOAD_OUT"

BG_OUT="${TMPDIR:-/tmp}/lcappupdater-background-download-tests"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterBackgroundDownloadPolicy.m" \
  "$ROOT/Tests/LCUpdaterBackgroundDownloadPolicyTests.m" -o "$BG_OUT"
"$BG_OUT"

TWEAK_CONFLICT_OUT="${TMPDIR:-/tmp}/lcappupdater-tweak-conflict-policy-tests"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" \
  "$ROOT/Sources/LCUpdaterTweakConflictPolicy.m" \
  "$ROOT/Tests/LCUpdaterTweakConflictPolicyTests.m" \
  -o "$TWEAK_CONFLICT_OUT"
"$TWEAK_CONFLICT_OUT"
