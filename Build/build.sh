#!/bin/sh
# Build LCAppUpdater.dylib for iOS arm64. Requires Xcode and the iPhoneOS SDK.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCAppUpdater.dylib}"

if [ ! -d "$SDK" ]; then
  echo "error: iPhoneOS SDK not found. Install Xcode and try again." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"

# TEMP CI DIAGNOSTIC (revert)
echo "::warning::LC_DIAG_MARKER build.sh reached"
if [ -z "${LC_CI_DIAG:-}" ]; then
  status=0
  LC_CI_DIAG=1 sh "$0" "$@" > /tmp/dylib_build.log 2>&1 || status=$?
  if [ "$status" -ne 0 ]; then
    grep -E "error:|warning: .*\[-W" /tmp/dylib_build.log | head -n 40 | while IFS= read -r line; do echo "::error::$line"; done
    tail -n 20 /tmp/dylib_build.log | while IFS= read -r line; do echo "::error::$line"; done
  fi
  exit "$status"
fi
# shellcheck disable=SC2046
xcrun clang \
  -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=15.0 \
  -fobjc-arc \
  -O2 \
  -dynamiclib \
  -framework Foundation \
  -framework UIKit \
  -framework QuartzCore \
  -framework CoreGraphics \
  -framework UniformTypeIdentifiers \
  -framework UserNotifications \
  -framework Security \
  -lz \
  -install_name '@rpath/LCAppUpdater.dylib' \
  "$ROOT"/Sources/*.m \
  -o "$OUT"

echo "Built $OUT"
echo "::warning::LC_DIAG_FILE $(file "$OUT")"
echo "::warning::LC_DIAG_LIPO $(xcrun lipo -info "$OUT" 2>&1)"
echo "::warning::LC_DIAG_SIZE $(wc -c < "$OUT")"
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
