#!/bin/bash
# L1 mutation harness — proves oracle/check_light_switch_interaction.py can
# say no. Mutates the emitted __hitTest in spike3/index.kz to always return
# false (pointer never "inside" the hit polygon -> click writes no input ->
# clicked scene must equal control), runs the checker, then restores the
# source via trap. The mutant itself is NEVER committed.
#
#   oracle/run_light_switch_l1_mutant.sh
#
# Expect: checker prints RESULT: FAIL and exits 1 under the mutant.
# Harness exit 0 = mutant applied, checker ran, source restored.
# Harness exit 2 = setup failure (anchor missing, restore failed).
set -uo pipefail
cd "$(dirname "$0")/.."

SRC=spike3/index.kz
ANCHOR='return inside;'
MUTANT='return false;'
CHECKER=oracle/check_light_switch_interaction.py

[ -f "$SRC" ] || { echo "missing $SRC"; exit 2; }
grep -q "$ANCHOR" "$SRC" || { echo "anchor '$ANCHOR' not found in $SRC — emitter moved, re-derive mutant"; exit 2; }
[ "$(grep -c "$ANCHOR" "$SRC")" = "1" ] || { echo "anchor not unique in $SRC"; exit 2; }

restore() {
    if ! git diff --quiet -- "$SRC"; then
        git checkout -- "$SRC" || { echo "RESTORE FAILED — $SRC still mutated"; exit 2; }
    fi
}
trap restore EXIT

# One-token mutant: emitted __hitTest keeps its ray-cast body but its result
# is discarded — every listener's __ins is false, so pointer.down inside the
# polygon never writes s.input_<name>. (An earlier head-insert `return false;`
# variant fails the Zig backend on unreachable code; returning false at the
# tail is the compilable spelling of the same mutation.)
python3 - "$SRC" "$ANCHOR" "$MUTANT" <<'PY'
import sys
p, a, m = sys.argv[1:4]
s = open(p).read()
assert s.count(a) == 1, "anchor count changed"
open(p, "w").write(s.replace(a, m, 1))
PY
[ $? -eq 0 ] || { echo "mutant apply failed"; exit 2; }
git diff --stat -- "$SRC"

echo "=== checker under L1 mutant ==="
python3 "$CHECKER"
rc=$?
echo "=== checker rc=$rc (1 = oracle correctly said FAIL) ==="
exit 0
