#!/bin/bash
# build-bench.sh — build oracle/bench against rive-cpp's RELEASE archives.
#
# Same link recipe as build-depdump.sh (the only objects missing from
# librive.a are utils/no_op_factory.cpp and src/renderer.cpp, and the
# archive is built without RTTI so the link needs -fno-rtti) but with
# -O2 and out/release so the measured runtime is the optimized build —
# the debug archive is -O0 and would misreport every per-frame number.
#
# Requires out/release/*.a — produced by:
#   premake5 gmake2 --config=release --out=out/release \
#     --with_rive_text --with_rive_layout --with_rive_canvas
#   make -C out/release -j$(sysctl -n hw.ncpu)
# (or build/build_rive.sh release from rive-cpp/)
#
# usage: oracle/build-bench.sh [output-path] [archive-dir]
#   default output: /tmp/bench-released   default archives: rive-cpp/out/release
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-/tmp/bench-released}"
ARCH="${2:-rive-cpp/out/release}"

c++ -std=c++17 -O2 -fno-rtti \
  -I rive-cpp/include \
  -I rive-cpp \
  -I rive-cpp/renderer/include \
  -I rive-cpp/dependencies/rive-app_yoga_rive_yoga_b40b7659aa14/yoga \
  -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1/src \
  -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1 \
  -I rive-cpp/dependencies/Tehreer_SheenBidi_v2.6/Headers \
  oracle/bench.cpp \
  rive-cpp/utils/no_op_factory.cpp \
  rive-cpp/src/renderer.cpp \
  "$ARCH/librive.a" \
  "$ARCH/librive_yoga.a" \
  "$ARCH/librive_harfbuzz.a" \
  "$ARCH/librive_sheenbidi.a" \
  "$ARCH/libminiaudio.a" \
  "$ARCH/libluau_vm.a" \
  -framework CoreFoundation -framework CoreText \
  -framework CoreGraphics -framework Foundation \
  -o "$OUT"

echo "built $OUT  (archives: $ARCH)"
