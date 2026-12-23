# Round 3 evidence

The full sweep on `6c3d97734d7f0ff7a55de895797f45cc599208d2` rebuilt the
Metal cases and rendered both browser players into an empty capture
directory. All 164 gates ran; 134 compared, 27 flat, 2 missing reference,
1 expected rejection. The pass count rose from 68 to 103 with **35 gates
moving to pass and zero moving off pass** — the first round with no
regressions.

| Measure | Round 2 | Round 3 |
|---|---:|---:|
| Passing manifest gates | 68/164 | 103/164 |
| Passing distinct specifications | 64/147 | ~99/147 |
| Compared gates with zero consensus errors | 39 | 73 |
| Consensus errors in compared frames | 2,529,621 | 1,363,367 |
| Missing references | 2 | 2 |

The closer recorded 0.6280, a gain of 0.2134 — the largest single-round
delta of the campaign (Round 1→2 was +0.0487). `cantTell` held at 0.0122.
Both recorder canaries passed. Budget usage is 3/12. No exclusions were
ratified.

## What changed

Eighteen commits on `arc/realization-and-parity` since Round 2's tree
`11d83f4`, all cherry-picked from bounded worker legs with fresh-build
integration audits. The 35 flips group into six defect families:

- **State-machine/list binding** (~12 gates): transition_index_condition,
  deterministic_mode, artboard_width_test, reset_phase and the cl2/kn_cl2
  family — list index conditions resolved per child instance, first root
  timeline autoplay selection, and single-line text centering.
- **Text layout** (cl1 family ×8 + kn/knm aliases): measured row placement,
  authored radii on resolved layout backgrounds, kern-pair suppression.
  cl1_main 4633→12, cl1_item 63000→43, clfp family 62223→0.
- **Metal fill coverage** (~16 gates): adaptive fill subdivision to device
  curvature plus 1/16px vertex snap — hw family, clip family, ball_test,
  light_switch, rocket, text_effect_opacity_buckets, cl2_item
  203768→13, jellyfish_test 340430→3.
- **Nested animation ordering**: autoplay timeline_time now advances before
  nested remaps read it; scripted-interpolator bind fallback.
- **Path-effect chains** (3 gates): TargetEffect dispatch through groups,
  scripted path callbacks with per-provider snapshots, ordered
  command-chain evaluation, affine RepeaterEffect builtins,
  WavePathEffect contour execution, live fill clips, hidden text culling.
  reuse_path_in_effect 24033→18, group_effect 24756→46,
  scripted_path_effect_clip off-manifest →0/0 vs its 2.57 pair.
- **Draw-target visibility + coverage** (3 gates): browser-2.37 orphan
  visibility, ping-pong hold through owning timeline turn, analytic
  fractional-bounds coverage. draw_target_missing_drawable 1881→33,
  draw_rule_cycle→37, fix_rectangle→7.

## Limits

- 161 gates request tick 1, two request tick 10 and one requests tick 3.
  Passing ticks establish opening poses; subsequent motion, triggers and
  gestures remain unverified by this board.
- `scripted_path_effect_clip` and `legacy_script_hit_test` references were
  captured under browser 2.57.0 because 2.37.0 rejects their bytecode
  versions; the manifest pin is unchanged. scriptclip's 0/0 is measured
  against its hash-verified saved pair, not a manifest-pinned capture.
- `echo_show_demo` improved 208135→103631 but stays red; its remaining
  defects (inner feather realization, nested eye clip keying, shadow text
  offsets) are diagnosed and in progress on `diag/echoshow-fix`.
- Largest remaining reds: collapsing_elements 502328,
  car_widgets_v01 484123, transition_artboard_condition_test 103000,
  bankcard 82186, path_effect_with_feathers 28178.
- Six upstream tests still bind ViewModels the manifest cases omit; no
  bindings, inputs or clocks changed this round.
