#!/bin/sh
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/diag-tests"
xcrun clang -fobjc-arc -framework Foundation -I "$ROOT/Sources" "$ROOT/Sources/LCUpdaterTweakConflictPolicy.m" "$ROOT/Tests/LCUpdaterTweakConflictPolicyTests.m" -o "$OUT"
"$OUT"
