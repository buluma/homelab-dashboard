#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
icon_dir="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$icon_dir"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" Assets/AppIcon.png --out "$icon_dir/icon_${size}x${size}.png" >/dev/null
    retina_size=$((size * 2))
    sips -z "$retina_size" "$retina_size" Assets/AppIcon.png --out "$icon_dir/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$icon_dir" --output Assets/AppIcon.icns
echo "Built: Assets/AppIcon.icns"
