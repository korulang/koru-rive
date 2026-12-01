# gap_attribution.md — v3

2026-11-23 · rebuilt from `oracle/CORPUS_SWEEP.txt` + fleet-commissioned
landings. **v2 was not locatable on disk** (searched koru-rive main +
worktrees, omni, mdfind) — this document is reconstructed from sources, not
edited from v2. If v2 surfaces elsewhere, diff against this before trusting
the totals below.

## Base census (CORPUS_SWEEP.txt, this tree)

391 fixtures: **67 PASS / 27 PARTIAL / 297 FAIL**

## Tag changes folded into v3

| fixture | v2 tag (per commission) | v3 tag | basis |
|---|---|---|---|
| `bidirectional_binding_source` | geometry-decode (fail) | **PASS — removed from fail set** | wrap-gate `1d30f1e` |
| 12 ex-crashers (names in crashfix_verify.md v2 — not on disk here) | crash family | **sm-vm-eval/playback** w/ real signatures | crashfix_verify v2 verdicts |
| crash family (le32 `4de955c`, vmownership `3278160`) | open | **CLOSED** | fixes landed |
| `car_widgets_v01` F3 | underdraw/slow-emit | **text-glyph decode (glyf on-curve)** — joins text-emit family w/ crash locus | re-attribution |
| `car_widgets_v01` overall | unmeasurable | **0/30 measurable** — slow-emit arc unblocked at underdraw frontier | stays FAIL, retagged |
| `solo_index_test` | animation-playback | **bind-vm-instance-value** (TRANSFORM via VM) | g_activeAnims falsifier |
| `solos_collapse_tests` | animation-playback | **mount-enumeration/decode** (COUNT) | g_activeAnims falsifier |
| `solo_test` | animation-playback | **Timeline-1-keyframe-eval-or-mount** — PENDING split | needs keyframe-vs-mount probe |

## Corrected totals

- PASS: **68** (+1 `bidirectional_binding_source`)
- PARTIAL: **27** (unchanged — ex-crasher verdicts were FAIL-class per
  crashfix_verify; if any were PARTIAL, adjust by their count)
- FAIL: **296** (−1)
- Families: `crash` **closed** · `animation-playback` **dead** (0 SM inputs,
  1 defined anim — runtime truth degenerate) · `bind-vm-instance-value` +1 ·
  `mount-enumeration/decode` +1 · `text-glyph decode` +1 (car_widgets F3) ·
  `sm-vm-eval/playback` +12 (ex-crashers) · `solo_test` held unclassified-1.

## Open items

1. `solo_test` keyframe-vs-mount split — one discriminating probe closes it.
2. The 12 ex-crasher fixture NAMES live in `crashfix_verify.md v2`, which is
   not in this tree — names must be backfilled from that doc before v3 is
   audit-complete.
3. `gap_attribution.md v2` itself — locate or confirm superseded by this file.
