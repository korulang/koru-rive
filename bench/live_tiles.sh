#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
exe="${1:-$PWD/echo-tiles}"
[[ "$exe" = /* ]] || exe="$PWD/$exe"
cd "$work"
# Koru has one build selector. Bind Oshun's unchanged macOS parts while
# spike3 selects tiles. Keep all compiler products outside the source tree.
mkdir libs
for part in canvas host; do
    ln -s "$root/../oshun/$part/index.macos.kz" "libs/$part.kz"
done
ln -s "$root/rive" rive
cp "$root/live-tiles.kz" .
printf '{"name":"echo-tiles","version":"0.1.0","paths":{"std":"%s/../koru/koru_std","kr":"%s","libs":"%s/libs","oshun":"%s/../oshun"}}\n' "$root" "$root" "$work" "$root" > koru.json
SPIKE3_RIV="$root/rive-cpp/tests/unit_tests/assets/echo_show_demo.riv" \
SPIKE3_AB=Main_Artboard SPIKE3_NOVMC=1 SPIKE3_FB_W=1024 SPIKE3_FB_H=884 \
koruc build live-tiles.kz --build=tiles -O ReleaseFast -o "$exe"
