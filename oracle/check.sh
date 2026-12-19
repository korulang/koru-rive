#!/bin/bash
# check.sh — the invariants a change must not break. Run before you commit.
#
#   ./oracle/check.sh            # fast: op-identical files + gates
#   ./oracle/check.sh --full     # also every demo artboard's current verdict
#
# Exit 0 only if every invariant holds. Anything else means the change is not ready,
# regardless of how good the number it was meant to improve looks.
set -uo pipefail
cd "$(dirname "$0")/.."

PY=/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3
PARITY="python3 oracle/authored_parity.py"
FAIL=0
note() { printf '%-44s %s\n' "$1" "$2"; }
bad()  { note "$1" "FAIL"; FAIL=1; }

# 1. joystick is the reference-shaped file: any stream change must leave it identical.
out=$($PARITY rive-cpp/tests/unit_tests/assets/joystick_databound_keyframe_test.riv 2>&1 | tail -1)
case "$out" in *op-identical*) note "joystick op-identical" "ok";; *) bad "joystick op-identical ($out)";; esac

# 2. component_list_1 is op-identical against rive's REAL render (goldens).
out=$($PARITY --golden rive-cpp/tests/unit_tests/assets/component_list_1.riv 2>&1 | head -1)
case "$out" in *op-identical*) note "component_list_1 golden op-identical" "ok";; *) bad "component_list_1 golden ($out)";; esac

# 3. Gates: 33 gates, no FAIL; a KNOWN (LIMIT/NOTE) is expected.
gates=$($PY oracle/run_gates.py 2>&1)
if echo "$gates" | grep -qE "^33 gates: .* 0 FAIL"; then note "gate suite (0 FAIL)" "ok"; else bad "gate suite"; echo "$gates" | tail -4; fi
if echo "$gates" | grep -q "leaf self-test: PASS"; then note "leaf self-test" "ok"; else bad "leaf self-test"; fi

# 4. Input coverage: input-fired goldens (oracle/goldens/inputs/) vs our
#    input-fired ops. --regen rebuilds drivers so ops reflect current index.kz.
ig=$($PY oracle/input_gates.py --regen 2>&1 | tail -1)
case "$ig" in *"ALL HOLD"*) note "input gates (SM inputs)" "ok";; *) bad "input gates ($ig)"; echo "$ig" | tail -4;; esac

# 5. wasm oracle drift gate: default re-renders one deterministic reference;
#    --full re-renders the whole manifest. WASM_ORACLE_BRIDGE overrides the
#    reference dir for forced-failure drills.
if [ "${1:-}" = "--full" ]; then
  if [ -n "${WASM_ORACLE_BRIDGE:-}" ]; then wo=$($PY oracle/webgl_bridge/check.py --bridge "$WASM_ORACLE_BRIDGE" 2>&1 | tail -1); else wo=$($PY oracle/webgl_bridge/check.py 2>&1 | tail -1); fi
else
  if [ -n "${WASM_ORACLE_BRIDGE:-}" ]; then wo=$($PY oracle/webgl_bridge/check.py --bridge "$WASM_ORACLE_BRIDGE" --fixture gradients --backend canvas 2>&1 | tail -1); else wo=$($PY oracle/webgl_bridge/check.py --fixture gradients --backend canvas 2>&1 | tail -1); fi
fi
case "$wo" in *"PASS"*) note "wasm oracle drift" "ok";; *) bad "wasm oracle drift"; echo "$wo";; esac

# 6. A motion magnitude alone can miss a one-tick slip.
if playback=$(./compare --check-playback 2>&1); then
  note "quantize_test, off_road_car, zombie_skins, joel_v3, ik_anim_test and oneshotblend playback (10 paired ticks)" "ok"
else
  bad "quantize_test, off_road_car, zombie_skins, joel_v3, ik_anim_test and oneshotblend playback"
  printf '%s\n' "$playback"
fi

# Animated skin, IK, masks and trigger transitions against Canvas2D.
if knight=$(./compare --check-knight 2>&1); then
  note "death_knight playback (31 idle and 120 control ticks)" "ok"
else
  bad "death_knight playback"
  printf '%s\n' "$knight"
fi

# 7. Optional: the full scoreboard, for comparing against parity_baseline.json.
if [ "${1:-}" = "--full" ]; then
  echo
  echo "== all-artboards verdicts (compare with oracle/parity_baseline.json) =="
  for f in data_viz_demo car_widgets_v01; do
    echo "-- $f"
    $PARITY --all-artboards "rive-cpp/tests/unit_tests/assets/$f.riv" 2>&1 | sed -n '2,12p'
  done
fi

echo
if [ $FAIL -eq 0 ]; then echo "ALL INVARIANTS HOLD"; else echo "INVARIANTS BROKEN"; fi
exit $FAIL
