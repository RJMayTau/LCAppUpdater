#!/bin/sh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/diag-tests"
xcrun clang -fobjc-arc -framework Foundation -framework CoreGraphics -I "$ROOT/Sources" "$ROOT/Sources/LCUpdaterRingPolicy.m" "$ROOT/Tests/LCUpdaterRingPolicyTests.m" -o "$OUT"; "$OUT"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" "$ROOT/Sources/LCUpdaterRangeDownloadPolicy.m" "$ROOT/Tests/LCUpdaterRangeDownloadPolicyTests.m" -o "$OUT"; "$OUT"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" "$ROOT/Sources/LCUpdaterBackgroundDownloadPolicy.m" "$ROOT/Tests/LCUpdaterBackgroundDownloadPolicyTests.m" -o "$OUT"; "$OUT"
