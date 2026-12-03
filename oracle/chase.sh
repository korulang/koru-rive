#!/usr/bin/env bash
# Chase the oracle: build the compiler, serialize its render-verb stream to
# SVG, rasterize, and diff against the browser Rive runtime at bind pose.
#
#   oracle/chase.sh [riv] [artboard] [tick]
#     riv       absolute path to the .riv (default: click_event.riv)
#     artboard  artboard name (default: art-2, matches spike3's render tor)
#     tick      number of 1/30s steps (default: 0 = bind pose)
#
# This is the compiler's regression loop: "did it get it right" is no longer a
# verb count, it is a pixel_oracle verdict with named failures (size, alpha,
# ink-mass, ring, registration, anti-aliasing, local-fidelity).
set -euo pipefail

RIV="${1:-/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/click_event.riv}"
AB="${2:-art-2}"
TICK="${3:-0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"
BG="49,49,49"   # 0xFF313131, the reference backdrop for click_event

# 1. build the compiler -> spike3.svg (transform writes it next to the build)
(cd "$ROOT" && ~/src/koru/zig-out/bin/koruc build spike3-gate.kz --build=metal -O ReleaseFast -o /tmp/spike3-chase >/dev/null 2>&1)

# 2. rasterize OUR render (SVG -> PNG), named with a _t<ms> time token
rsvg-convert -w 500 -h 500 -o /tmp/chase_ours_t"${TICK}".png "$ROOT/spike3.svg"

# 3. render the REFERENCE through the real Rive web runtime at the same tick
(cd "$ROOT/oracle" && RIVE_FIXTURE="$RIV" node render_browser.mjs rive_canvas "$TICK" /tmp/chase_ref_t"${TICK}".png 500 "$AB" >/dev/null 2>&1)

# 4. chase
(cd "$ROOT/oracle" && "$PY" pixel_oracle.py --ref /tmp/chase_ref_t"${TICK}".png --ours /tmp/chase_ours_t"${TICK}".png --bg "$BG")
