# GAUNTLET — koru-rive full-parity gap-close

**Target (agreed 2026-12-04, Lars + t9w):** full parity with the real Rive
runtime — ours renders what it renders, same pixels within defined tolerance,
same fixture, same animation tick, across the corpus, including data-bound
content. A subset is not the product; the product is the desktop substrate.

## The metric — one scalar per fixture, continuous, no hand labels

Per fixture F, per tick-set T:

```
dist(F) = w1 * frame-diff-frac      # px differing beyond edge-phase tolerance, fraction of frame
        + w2 * ref-gap              # fraction of reference ink with no render within 4px
        + w3 * ink-mass-ratio-err   # |1 - ours_ink/ref_ink| clamped
        + w4 * bbox-err             # ink bbox disagreement, normalized to frame
        + w5 * motion-ratio-err     # |1 - ours_motion/ref_motion| over tick series (animated fixtures)
```

- weights v1: all 1.0 until measured otherwise. Tuning requires evidence.
- **compile/render failure = dist 1.0** (max). A fixture that doesn't build
  ranks worst, never silently absent.
- pixel machinery: oracle/pixel_oracle.py (already structural: size, alpha,
  backdrop, ink-bbox, ring, ink-mass, ref-gap, registration, frame-diff, AA).
- oracle renders: oracle/render_browser.mjs rive_canvas <tick> (pinned 2.37.0,
  deterministic rAF). NEVER render_ref.mjs (node-canvas outlier, do-not-use).
- ours: koruc build bench-gate.kz / bench-frames.kz per fixture (SPIKE3_RIV,
  SPIKE3_AB, SPIKE3_FB_W/H), BMP out.

## Tolerance (written down, not fudged per-fixture)

Zero-tolerance: geometry, draw order, opacity, clipping, animation state,
data binding, sizes, alpha.
Tolerance-eligible: anti-aliasing coverage and font rasterization may differ
between rasterizers without being wrong — handled inside pixel_oracle's
edge-phase/AA terms, NOT by relaxing dist thresholds per fixture.
Parity = dist(F) < 0.02 sustained across the fixture's tick series.
Any tolerance change is a committed diff to this file with evidence.

## Rungs (capability-ordered; fleet works the first non-zero rung)

1. hw (hello_world) — static text sanity. Currently near-zero.
2. trim_path_linear, gradients, clip fixtures — static vector correctness.
3. click_event, kn_* SM input fixtures — single-artboard SM evaluation.
4. Data-bound fixtures (cbd, vm_based, databind_viewmodel) — VM/binding decode.
5. car_widgets — composite: images, text, data binding.
6. echo_show_demo — nested artboards, nested SMs, full animation propagation.
7. hunter_x_demo, zombie_skins — bones, skinning, deformation.
8. Full corpus sweep — every fixture in oracle/gates.json green.

## The loop (one round)

1. Scoreboard run: all fixtures scored, numbers recorded with commit hash.
2. Pick first non-zero rung. Largest dist term names the mechanism.
3. Commission fix lane(s). Every commission carries the numeric proof bar.
4. Merge gate: lane merges iff target fixture dist drops AND no green
   fixture regresses >0.5% absolute. Receipts without numbers don't merge.
5. Regenerate campaign board: every tile carries dist + delta since last
   round. Board regenerates on every merge.

## Operating rules

- No hand labels. PASS/LIMIT/NOTE in gates.json is legacy; dist numbers replace.
- No lane idle past receipt — owner re-drives same turn.
- wt/draw-order is specification-mining material, NOT a merge candidate
  (diverged lineage, 74 commits, different compiler generation).
- Every scoreboard row pinned to git rev of koru-rive + koruc build id.
- Owner: t9w (rive-owner). Foreman: t8z. Baton in prose is the continuity layer.

## v1 scope honesty

v1 measures static tick=1 correctness + frame-series motion ratio for the
fixtures that already render. It does not yet measure: input/interaction
correctness (listeners firing), layout/yoga edge cases, or blend modes.
Those join the metric when a fixture reaches them — never silently assumed.
