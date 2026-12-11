# W1/W2 mutation proof — layer_writes scoreboard discrimination

Worktree `/Users/larsde/src/koru-rive-layerwrites-mutant-swarm`, branch
`wt/layerwrites-mutant-proof`, base `f79efc5`. Mutants applied, measured,
restored — never committed.

Env note: `oracle/scoreboard.py` needs numpy/PIL (`uv run --with numpy
--with pillow`) and `render_browser.mjs` needs `oracle/node_modules`
(symlinked to `/Users/larsde/src/koru-rive/oracle/node_modules`, which has
playwright-core+pngjs). Without it the ref render dies
`ERR_MODULE_NOT_FOUND` → `oracle-fail`, not a score.

## Mutants (both inside the single emitted-string line spike3/index.kz:4677)

- **W1** — `s.sm_anim[li] = __sm_anims[@intCast(s.sm_state[li])]` →
  `s.sm_anim[li] = -1`. States transition; anim assignment frozen.
- **W2** — `s.sm_state[li] = __sm_t_to[i]` → `s.sm_state[li] =
  __sm_t_from[i]`. Transitions fire (side-effects run) but state never
  advances.

## Evidence — `scoreboard.py --only layer_writes` (Blend/Machine, 200x200, tick 1)

| run | dist | semantic_dist | status | top misses |
|---|---|---|---|---|
| HEAD | 0.0 | 0.0 | scored | — |
| W1 | 0.01086 | 0.66667 | scored | layer0 ours='' ref='Slide' ×9; layer1 ours='' ref='Drift' ×9 |
| W2 | 0.35344 | 0.66667 | scored | same |

Reading: W1 is caught **semantically** (anim-name agreement collapses,
`semantic_top_misses` populates) but dist 0.01086 stays under
`GREEN_DIST=0.02` — the composite score is raster-dominated, so a
semantic-only break does NOT flip parity credit. W2 moves raster terms too
(dist 0.353) — decisive red. Honest scope: the scoreboard says no on W2;
on W1 it reports the divergence in `semantic_dist`/`semantic_top_misses`
without crossing the green threshold — a named-limit worth recording
(same class as gates.json's `dcpo` LIMIT / `mesh` NOTE precedent).

Source + scoreboard.json restored after each run; tree clean except
untracked `spike3.svg`/`oracle/node_modules` symlink.

## Repeatable harness

`oracle/run_layer_writes_w12_mutant.sh [w1|w2|both]` — anchor-checks line
4677, applies each mutant via sed, runs the focused gate, restores via
`trap … EXIT`. Refuses if anchors drift.
