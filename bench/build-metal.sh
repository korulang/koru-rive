#!/bin/bash
# Usage: bench/build-metal.sh /tmp/rive-metal-bench
# Requires the same release libraries as oracle/build-bench.sh plus gmake and uv.
set -euo pipefail
dest=${1:-/tmp/rive-metal-bench}
case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
cd "$(dirname "$0")/.."
out=$(mktemp -d /tmp/rive-bench.XXXXXX)
trap 'rm -rf "$out"' EXIT
cd rive-cpp/renderer
mkdir -p "$out/generated/shaders"
uv run --no-project --with ply --python 3.13 gmake -s -C src/shaders OUT="$out/generated/shaders" minify "$out/generated/shaders/draw_combinations.metal"
cat >"$out/cc" <<'EOF'
#!/bin/bash
set -e
out=$(dirname "$0")
file=$1
obj="$out/$(basename "$file").o"
c++ -O2 -std=c++17 -fno-rtti -fno-exceptions -fobjc-arc -mmacosx-version-min=11.0 \
  -DWITH_RIVE_TEXT -DWITH_RIVE_LAYOUT -DRIVE_CANVAS -DRELEASE -DNDEBUG -DRIVE_MACOSX -D_RIVE_INTERNAL_ \
  -I../decoders/include -Iinclude -Isrc -Isrc/metal -I../include -I.. -I"$out" -I../dependencies \
  -I../dependencies/rive-app_yoga_rive_yoga_b40b7659aa14 \
  -I../dependencies/rive-app_harfbuzz_rive_13.1.1/src \
  -I../dependencies/Tehreer_SheenBidi_v2.6/Headers -c "$file" -o "$obj"
EOF
chmod +x "$out/cc"
printf "%s\n" src/*.cpp src/ore/*.cpp src/ore/metal/*.mm src/metal/background_shader_compiler.mm | xargs -P4 -n1 "$out/cc"
python3 ../../bench/metal_shaders.py "$out"
"$out/cc" "$out/render_context_metal_impl.mm"
for file in ../../bench/metal.mm ../utils/no_op_factory.cpp ../src/renderer.cpp; do "$out/cc" "$file"; done
c++ -Wl,-dead_strip "$out"/*.o \
  ../out/release/lib{rive,rive_yoga,rive_harfbuzz,rive_sheenbidi,miniaudio,luau_vm}.a \
  -framework Metal -framework QuartzCore -framework Foundation -framework CoreText -framework CoreGraphics -framework CoreFoundation -o "$dest"

