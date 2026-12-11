# L1 mutation proof — light_switch click oracle discrimination

Worktree `/Users/larsde/src/koru-rive-click-mutant-swarm`, branch
`wt/light-switch-mutant-proof`, base `e3ab019` (includes
`oracle/check_light_switch_interaction.py`). Executed 2026-…; mutant applied,
measured, restored — never committed.

## Mutant

`spike3/index.kz` emits `fn __hitTest` once when a fixture has pointer
listeners. L1 discards its result: the emitted tail `return inside;`
becomes `return false;`. Every listener's `__ins` is false, so
`pointer.down` inside the hit polygon never writes `s.input_<name>` — the
click path is dead while rendering, SM, and probing stay intact.

Note: the naive spelling (`return false;` inserted before the ray-cast
body) fails the Zig backend — `error: unreachable code` ×4. The tail
`return false;` is the compilable form of the same mutation.

## Evidence

Baseline (HEAD, checker worktree `wt/oracle-click-checker` @1b04471,
identical checker content):

    ORACLE clicked  final_anim=0 final_input=0 final_state=0 initial_input=1 initial_state=1
    ORACLE control  final_anim=1 final_input=1 final_state=1 initial_input=1 initial_state=1
    PASS: control stable, click toggled state/input/anim        rc=0

Under L1 (this worktree, mutant live, checker rebuilt via source-hash
cache miss):

    ORACLE clicked  final_anim=1 final_input=1 final_state=1 initial_input=1 initial_state=1
    ORACLE control  final_anim=1 final_input=1 final_state=1 initial_input=1 initial_state=1
    FAIL: click had no effect: clicked final state/input 1.0/1.0 == control 1.0/1.0
    FAIL: click changed state/input but not anim: clicked=1.0 control=1.0
    RESULT: FAIL (2)                                            rc=1

The clicked scene received pointer.move/down/up at (150.4, 258.2) inside
the polygon and still ended identical to control — the oracle said no,
naming both dead signals (state/input and anim).

Source restored via `git checkout spike3/index.kz` immediately after the
run; `git status` clean except untracked `spike3.svg` build byproduct.

## Repeatable harness

`oracle/run_light_switch_l1_mutant.sh` applies the mutant (unique-anchor
checked), runs the checker, and restores via `trap … EXIT`. Exit 0 =
protocol completed; read the checker's rc in its output (1 = oracle
correctly failed). Re-run any time the emitter moves — if the anchor
count drifts the script refuses rather than mutating the wrong site.

## What this proves / doesn't

Proves: the adjudicator discriminates a dead click path on a green fixture
— the missing "can it say no" from the mutation report is now demonstrated
end-to-end (emitter mutant → rebuild → FAIL verdict).
Doesn't prove: discrimination on the scoreboard raster court for
light_switch (that row never injects pointer events — unchanged finding),
or mutants L2/L3/C1–C3/W1–W2 from `/tmp/rive-swarm-oracle-mutations.report.md`,
which remain designed-not-run.
