#!/bin/bash
# W1/W2 mutation harness — layer_writes scoreboard discrimination.
# W1: emitted `s.sm_anim[li] = __sm_anims[...]` -> `= -1` (anims frozen).
# W2: emitted `s.sm_state[li] = __sm_t_to[i]` -> `= __sm_t_from[i]`
#     (transitions fire but state never advances).
# Runs `scoreboard.py --only layer_writes` under each mutant, restores via
# trap. Mutants are NEVER committed. Requires oracle/node_modules (symlink
# to a populated checkout's node_modules if absent) and uv for numpy/PIL.
#
#   oracle/run_layer_writes_w12_mutant.sh [w1|w2|both]
#
# Expect: HEAD dist=0.0 sem=0.0; W1 sem~0.67 dist~0.011 (semantic catch,
# under green threshold); W2 dist~0.35 sem~0.67 (full red).
set -uo pipefail
cd "$(dirname "$0")/.."

SRC=spike3/index.kz
LINE=4677
PY="uv run --with numpy --with pillow python"
WHICH="${1:-both}"

[ -f "$SRC" ] || { echo "missing $SRC"; exit 2; }
sed -n "${LINE}p" "$SRC" | grep -q '__sm_t_to\[i\]' \
    || { echo "line $LINE anchor drifted — re-derive mutant site"; exit 2; }

restore() { git checkout -- "$SRC" oracle/scoreboard.json 2>/dev/null; }
trap restore EXIT

run_gate() {
    $PY oracle/scoreboard.py --only layer_writes >/dev/null 2>&1
    python3 -c "import json; g=[x for x in json.load(open('oracle/scoreboard.json'))['gates'] if x['gate']=='layer_writes'][0]; print('dist',g['dist'],'sem',g.get('semantic_dist'),'status',g['status'])"
}

mutate() { # $1 = sed expression
    git checkout -- "$SRC" oracle/scoreboard.json 2>/dev/null
    sed -i '' "${LINE}s/$1/" "$SRC"
    git diff --stat -- "$SRC"
}

[ "$WHICH" = "w1" ] || [ "$WHICH" = "both" ] && {
    echo "=== W1: sm_anim frozen ==="
    mutate 's\.sm_anim\[li\] = __sm_anims\[@intCast(s\.sm_state\[li\])\]/s.sm_anim[li] = -1/'
    run_gate
}
[ "$WHICH" = "w2" ] || [ "$WHICH" = "both" ] && {
    echo "=== W2: transition writes from-state ==="
    mutate 's\.sm_state\[li\] = __sm_t_to\[i\]/s.sm_state[li] = __sm_t_from[i]/'
    run_gate
}
exit 0
