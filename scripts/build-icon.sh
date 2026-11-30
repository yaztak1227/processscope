#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MASTER_PNG="$ROOT_DIR/Resources/AppIcon-1024.png"
OUTPUT_ICNS="$ROOT_DIR/Resources/AppIcon.icns"

for tool in sips iconutil; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "required macOS tool is unavailable: $tool" >&2
    exit 1
  fi
done

if [[ ! -f "$MASTER_PNG" ]]; then
  echo "app icon master is missing: $MASTER_PNG" >&2
  exit 1
fi

master_width="$(sips -g pixelWidth "$MASTER_PNG" | awk '/pixelWidth:/ { print $2 }')"
master_height="$(sips -g pixelHeight "$MASTER_PNG" | awk '/pixelHeight:/ { print $2 }')"
if [[ "$master_width" != "1024" || "$master_height" != "1024" ]]; then
  echo "app icon master must be 1024x1024: ${master_width}x${master_height}" >&2
  exit 1
fi

TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/processscope-appicon.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
ICONSET_DIR="$TEMP_DIR/AppIcon.iconset"
TEMP_ICNS="$TEMP_DIR/AppIcon.icns"
mkdir -p "$ICONSET_DIR"

make_icon() {
  local pixels="$1"
  local filename="$2"
  sips --resampleHeightWidth "$pixels" "$pixels" "$MASTER_PNG" \
    --out "$ICONSET_DIR/$filename" >/dev/null
}

make_icon 16 icon_16x16.png
make_icon 32 icon_16x16@2x.png
make_icon 32 icon_32x32.png
make_icon 64 icon_32x32@2x.png
make_icon 128 icon_128x128.png
make_icon 256 icon_128x128@2x.png
make_icon 256 icon_256x256.png
make_icon 512 icon_256x256@2x.png
make_icon 512 icon_512x512.png
make_icon 1024 icon_512x512@2x.png

iconutil --convert icns "$ICONSET_DIR" --output "$TEMP_ICNS"
if [[ ! -s "$TEMP_ICNS" ]]; then
  echo "iconutil did not produce a valid AppIcon.icns" >&2
  exit 1
fi
mv "$TEMP_ICNS" "$OUTPUT_ICNS"
echo "created: $OUTPUT_ICNS"
