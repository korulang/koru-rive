#!/bin/bash
# C1 mutation harness — proves the click_event input gate can say no.
# Mutates the RIVE_INPUTS bool parse in rive/index.kz
# (ensureSmInputs: `"true"` -> `"false"`), so `toGreen:true@0` schedules
# val=false and the art-2 transition never fires. Runs the narrowest exact
# gate (manifest-filtered input_gates ensure_ops+compare_fixture for
# click_event only, regen=True so the driver rebuilds against the mutant),
# then restores via trap. The mutant is NEVER committed.
#
#   oracle/run_click_event_c1_mutant.sh
#
# Expect under mutant: `click_event [art-2]: 0/30 [...]` while [art-1] stays
# 30/30. Harness exit 0 = protocol completed; read the gate line for verdict.
set -uo pipefail
cd "$(dirname "$0")/.."

SRC=rive/index.kz
LINE=4622
CHECK_GOLDEN=oracle/goldens/inputs/click_event.txt

[ -f "$SRC" ] || { echo "missing $SRC"; exit 2; }
sed -n "${LINE}p" "$SRC" | grep -q 'valStr, "true"' \
    || { echo "line $LINE anchor drifted — re-derive mutant site"; exit 2; }
[ "$(grep -c 'valStr, "true"' "$SRC")" = "1" ] \
    || { echo "anchor 'valStr, \"true\"' not unique in $SRC"; exit 2; }
[ -f "$CHECK_GOLDEN" ] || { echo "missing golden $CHECK_GOLDEN"; exit 2; }

restore() { git checkout -- "$SRC" 2>/dev/null; }
trap restore EXIT

sed -i '' "${LINE}s/\"true\"/\"false\"/" "$SRC"
git diff --stat -- "$SRC"

echo "=== click_event input gate under C1 mutant (regen) ==="
python3 - <<'PY'
import sys, json
sys.path.insert(0, 'oracle')
import input_gates as ig, tier1_compare as tc
entries = [e for e in json.load(open(ig.MANIFEST)) if e['fixture'] == 'click_event']
fails = 0
for e in entries:
    op = ig.ensure_ops(e, regen=True)
    if op is None:
        print(f"{e['fixture']}: ops gen FAIL"); fails += 1; continue
    res = tc.compare_fixture(e['fixture'], gdir=ig.GDIR, odir=ig.ODIR)
    for gname, ver, diffs in res:
        ok = ver and '/' in str(ver) and ver.split('/')[0] == ver.split('/')[1] and int(ver.split('/')[1]) > 0
        if not ok: fails += 1
        print(f"{e['fixture']} [{gname}]: {ver} {diffs if diffs else ''}  {'ok' if ok else 'FAIL'}")
print('INPUT GATES (click_event only):', 'ALL HOLD' if fails == 0 else f'{fails} FAIL')
PY
rc=$?
echo "=== gate rc=$rc ==="
exit 0
