#!/bin/bash
# build-dump.sh — relink oracle/dump against rive-cpp's own archives.
#
# The shipped oracle/dump has no recorded build recipe, and an earlier note in
# AUTHORED_PARITY.md claimed it could not be rebuilt from the repo. That was wrong.
# The only objects missing from librive.a are:
#
#     rive-cpp/utils/no_op_factory.cpp
#     rive-cpp/src/renderer.cpp
#
# and librive.a is built without RTTI, so the link needs -fno-rtti.
#
# Verified 2026-11-20: the binary this produces is BYTE-IDENTICAL in output to the
# shipped oracle/dump (same md5 over a fixture dump), so it is the same runtime.
#
# Why it matters: with a working link, a probe can be written against rive-cpp that
# prints ground truth — LayoutComponent::layoutX/Y/Width/Height, worldTransform, and
# TransformConstraint::targetTransform — and, with a source patch, a stable drawable
# id per drawPath (which draw ordering needs).
#
# usage: oracle/build-dump.sh [output-path]     default: /tmp/dump-relinked
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-/tmp/dump-relinked}"

c++ -std=c++17 -O0 -fno-rtti \
  -I rive-cpp/include \
  -I rive-cpp \
  -I rive-cpp/renderer/include \
  -I rive-cpp/dependencies/rive-app_yoga_rive_yoga_b40b7659aa14/yoga \
  -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1/src \
  -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1 \
  -I rive-cpp/dependencies/Tehreer_SheenBidi_v2.6/Headers \
  oracle/depdump.cpp \
  rive-cpp/utils/no_op_factory.cpp \
  rive-cpp/src/renderer.cpp \
  rive-cpp/out/debug/librive.a \
  rive-cpp/out/debug/librive_yoga.a \
  rive-cpp/out/debug/librive_harfbuzz.a \
  rive-cpp/out/debug/librive_sheenbidi.a \
  rive-cpp/out/debug/libminiaudio.a \
  rive-cpp/out/debug/libluau_vm.a \
  -framework CoreFoundation -framework CoreText \
  -framework CoreGraphics -framework Foundation \
  -o "$OUT"

echo "built $OUT"
echo "sanity: it should dump identically to oracle/dump, e.g."
echo "  diff <(./oracle/dump FIXTURE 3 0.008335) <($OUT FIXTURE 3 0.008335)"
