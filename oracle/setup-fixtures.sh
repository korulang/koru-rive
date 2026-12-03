#!/usr/bin/env bash
# Fetch the rive-cpp test fixtures used by bench/bench.py and oracle/chase.sh.
#
# rive-cpp/ is a separate upstream repo (rive-app/rive-cpp) and is NOT tracked
# in this repository. Without it a fresh clone compiles nothing: every fixture
# path in the bench manifest points under rive-cpp/tests/unit_tests/assets/.
#
# Pinned to the commit the current bench baseline was measured against.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/rive-cpp"
PIN=d0786775ce9c028df0451513a3a9233806379693

if [ -f "$DEST/tests/unit_tests/assets/click_event.riv" ]; then
  echo "rive-cpp fixtures already present ($(ls "$DEST"/tests/unit_tests/assets/*.riv 2>/dev/null | wc -l | tr -d ' ') .riv files)"
  exit 0
fi

echo "cloning rive-app/rive-cpp (shallow) into $DEST ..."
git clone --depth 1 https://github.com/rive-app/rive-cpp.git "$DEST"
echo "checking out pinned fixture commit $PIN ..."
git -C "$DEST" fetch --depth 1 origin "$PIN" || true
git -C "$DEST" checkout "$PIN"

echo "done: $(ls "$DEST"/tests/unit_tests/assets/*.riv 2>/dev/null | wc -l | tr -d ' ') .riv fixtures"
