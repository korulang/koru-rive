# C1 mutation proof — click_event input-gate discrimination

Worktree `/Users/larsde/src/koru-rive-click-c1-swarm`, branch
`wt/click-c1-mutant-proof`, base `29c406e`. Mutant applied, measured,
restored — never committed.

## Mutant

`rive/index.kz:4622` in `ensureSmInputs` — the RIVE_INPUTS schedule parser
used by corpusdump drivers (`cd_click_event.k` → `kr/rive:corpusdump`):

    const val = std.mem.eql(u8, valStr, "true") or std.mem.eql(u8, valStr, "1");
    →  const val = std.mem.eql(u8, valStr, "false") or std.mem.eql(u8, valStr, "1");

`toGreen:true@0` now parses `val=false` (inverted bool: "false"→true,
"true"→false). The art-2 to-green transition never fires; art-1 has no
such input and must stay green — a scoped discrimination, not a blanket
red.

Correction to the lane report: the bool-parse site for the
input_gates/corpusdump path is `rive/index.kz:4622`, not the
`spike3/index.kz` RIVE_INPUTS prologue (~4668) cited there — that prologue
serves the spike3/`__advanceSm` path (scoreboard `build_frames` /
SPIKE3_INPUTS). Same mutation class, different emitter.

## Evidence

HEAD baseline (regen, fresh driver build from unmutated source):

    click_event [art-1]: 30/30
    click_event [art-2]: 30/30            rc=0

Under C1 (mutant live, `ensure_ops(regen=True)` rebuilds
`/tmp/inputops_click_event` against mutated `rive/index.kz`):

    click_event [art-1]: 30/30
    click_event [art-2]: 0/30 ['0','1','2','3']

The input-fired golden comparison collapses exactly on the artboard the
injected input drives; the untouched artboard stays stream-equal. Full
`oracle/input_gates.py` would count this as `1 FAIL` → exit 1
(`check.sh` invariant #4). Source restored via
`git checkout rive/index.kz`; tree clean.

## Repeatable harness

`oracle/run_click_event_c1_mutant.sh` — verifies the line-4622 anchor and
its uniqueness, sed-mutates, runs the manifest-filtered
`ensure_ops`+`compare_fixture` for click_event only with `regen=True`,
restores via `trap … EXIT`. Refuses if the anchor drifts.

## What this proves / doesn't

Proves: the input-coverage court discriminates a dead bool-input parse on
a green gate, scoped to the affected artboard. Doesn't prove: the
scoreboard raster row for click_event (no inputs injected there — already
red at 0.4078), the spike3-path C2 variant, or chase.sh/pixel_oracle
mutant C3 — all remain designed-not-run.
