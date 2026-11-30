#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ProcessScope.app"
ICON_MASTER="$ROOT_DIR/Resources/AppIcon-1024.png"
ICON_RESOURCE="$ROOT_DIR/Resources/AppIcon.icns"
ICON_BUILD_SCRIPT="$ROOT_DIR/scripts/build-icon.sh"

cd "$ROOT_DIR"
build_args=(-c release --product ProcessScope)
expected_arch=""
# Build for the host's native Apple Silicon architecture when it is
# available, while retaining the package's macOS 13 deployment target.
if [[ "$(uname -s)" == "Darwin" ]] && { [[ "$(uname -m)" == "arm64" ]] || [[ "$(sysctl -in hw.optional.arm64 2>/dev/null || true)" == "1" ]]; }; then
  build_args+=(--triple arm64-apple-macosx13.0)
  expected_arch="arm64"
elif [[ "$(uname -s)" == "Darwin" ]] && [[ "$(uname -m)" == "x86_64" ]]; then
  expected_arch="x86_64"
fi
swift build "${build_args[@]}"

# SwiftPM may place a triple-specific build in a directory other than
# .build/release. Resolve the exact product path from the same build settings.
BIN_DIR="$(swift build "${build_args[@]}" --show-bin-path)"
RELEASE_BINARY="$BIN_DIR/ProcessScope"

if [[ ! -x "$RELEASE_BINARY" ]]; then
  echo "release binary was not produced: $RELEASE_BINARY" >&2
  exit 1
fi

if [[ -n "$expected_arch" ]] && command -v lipo >/dev/null 2>&1; then
  binary_arches="$(lipo -archs "$RELEASE_BINARY")"
  if [[ " $binary_arches " != *" $expected_arch "* ]]; then
    echo "unexpected architecture for $RELEASE_BINARY: $binary_arches (expected $expected_arch)" >&2
    exit 1
  fi
fi

if [[ ! -f "$ICON_RESOURCE" || "$ICON_MASTER" -nt "$ICON_RESOURCE" || "$ICON_BUILD_SCRIPT" -nt "$ICON_RESOURCE" ]]; then
  "$ICON_BUILD_SCRIPT"
fi
if [[ ! -s "$ICON_RESOURCE" ]]; then
  echo "app icon generation failed: $ICON_RESOURCE" >&2
  exit 1
fi

mkdir -p "$DIST_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
rm -f "$APP_DIR/Contents/MacOS/ProcessScope" "$APP_DIR/Contents/Info.plist" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$RELEASE_BINARY" "$APP_DIR/Contents/MacOS/ProcessScope"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ICON_RESOURCE" "$APP_DIR/Contents/Resources/AppIcon.icns"
chmod 755 "$APP_DIR/Contents/MacOS/ProcessScope"

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_DIR"
  codesign --verify --deep --strict --verbose=1 "$APP_DIR"
  echo "ad-hoc signed and verified: $APP_DIR"
else
  echo "codesign is unavailable; app assembled without a signature: $APP_DIR" >&2
fi

echo "created: $APP_DIR"
