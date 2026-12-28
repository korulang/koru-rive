#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case ${2:-echo_show_demo} in
    echo_show_demo) asset=echo_show_demo; board=Main_Artboard; width=1024; height=884; title=Echo ;;
    # The buffer-backed Metal texture requires aligned rows.
    click_event) asset=click_event; board=art-2; width=512; height=512; title="Pointer events" ;;
    *) echo "Usage: $0 [output] [echo_show_demo|click_event]" >&2; exit 2 ;;
esac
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
sed "s/Echo —/$title —/" "$root/live-tiles.kz" > live-tiles.kz
printf '{"name":"echo-tiles","version":"0.1.0","paths":{"std":"%s/../koru/koru_std","kr":"%s","libs":"%s/libs","oshun":"%s/../oshun"}}\n' "$root" "$root" "$work" "$root" > koru.json
SPIKE3_RIV="$root/rive-cpp/tests/unit_tests/assets/$asset.riv" \
SPIKE3_AB="$board" SPIKE3_NOVMC=1 SPIKE3_FB_W="$width" SPIKE3_FB_H="$height" \
koruc build live-tiles.kz --build=tiles -O ReleaseFast -o "$exe"
