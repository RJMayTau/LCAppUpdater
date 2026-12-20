#!/bin/sh
# Build LCAppUpdater.dylib for iOS arm64. Requires Xcode and the iPhoneOS SDK.
set -eu

# TEMP-DIAG: surface compiler/test errors as annotations.
if [ -z "${LC_DIAG:-}" ]; then
  LC_DIAG=1; export LC_DIAG
  code=0
  out=$(sh "$0" "$@" 2>&1) || code=$?
  printf '%s\n' "$out"
  printf '%s\n' "$out" | grep -E "error:|FAIL:|test(s) failed|Undefined symbols|ld:  | head -30 | while IFS= read -r l; do echo "::error::$l"; done
  exit $code
fi


ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUT="${1:-$ROOT/dist/LCAppUpdater.dylib}"

if [ ! -d "$SDK" ]; then
  echo "error: iPhoneOS SDK not found. Install Xcode and try again." >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"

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
file "$OUT"
xcrun lipo -info "$OUT"
xcrun otool -L "$OUT"
