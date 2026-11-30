#!/bin/sh
# Builds assets/AppIcon.icns from assets/icon/icon.png (1024x1024) with sips + iconutil.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
src="$here/assets/icon/icon.png"
out="$here/assets/AppIcon.icns"
set_dir="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$set_dir" "$here/assets"

for size in 16 32 128 256 512; do
  double=$((size * 2))
  sips -z "$size" "$size" "$src" --out "$set_dir/icon_${size}x${size}.png" >/dev/null
  sips -z "$double" "$double" "$src" --out "$set_dir/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$set_dir" -o "$out"
rm -rf "$(dirname "$set_dir")"
echo "wrote $out"
