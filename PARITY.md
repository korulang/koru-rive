# Ambition

Match native `rive-cpp` output — the oracle — across the fixture
corpus, and keep going until the residuals are gone. This is a forcing
function, not a product milestone: Rive and Omni are downstream
consumers, not the point. The point is the method — measured claims,
named residuals, oracle-verified fixes — and the machinery it builds
(`boundStaticProp`, SM playing-state eval, nested-artboard expansion,
keyframe scoping) is general-purpose capability that transfers to
every future fixture and every future surface. "Recognizably" or
"declared envelope" is the failure mode: a gap that isn't closed is
a gap that isn't named, and unnamed gaps are where wrong answers
hide.

# Where we are (measured)

Native `rive-cpp` output is the oracle. `oracle/tier1_compare.py`
demands byte-identical op-event sequences on all 30 frames of every
artboard — the strictest bar that exists.

## Corpus map — binary `5a502f8` (VM-condition eval + layer stateToId)

**Caveat:** this dump predates HEAD `7ad7e47` — t53 landed
`3e85b1e` (nested-anim playback), `19fa298` (NestedBool inputs),
`8949049` (stray-cluster fail-close bound), `7ad7e47` (trigger
conditions + NestedTrigger) plus 17 uncommitted lines after the
binary was built. A HEAD-state re-dump is in flight; the numbers
below are the `5a502f8` baseline the delta measures against.

- 406/433 fixtures compared; **184 artboard-streams equal**,
  5858/26314 frames equal (22.2%).

## Delta row — binary `cc6a39f` (t53's five-commit port chain)

| binary | ab-streams equal | full-pass fixtures | frames equal |
|---|---|---|---|
| `5a502f8` | 184 | 58 | 5858/26314 |
| `cc6a39f` | **188** | **60** | **5975/26194** |

Delta +4 streams, +2 full-pass (`component_stateful_vm_instance`,
`state_machine_triggers`), +117 frames, 0 regressions — the
nested-anim + input-feed + trigger ports landed measurable parity.

## Post-unification row — binary `2f8dc76`

| binary | ab-streams equal | full-pass fixtures | frames equal |
|---|---|---|---|
| `5a502f8` | 184 | 58 | 5858/26314 |
| `cc6a39f` | 188 | 60 | 5975/26194 |
| `2f8dc76` | **221** | **74** | **6901/26314** |

+33 streams / +14 full-pass / +943 frames vs cc6a39f — the
op-swap fix (`6bf77cd`), clip coverage (`896c65f`), clip
suppression (`7f468d0`/`a313764`), kf scoping (`2f224df`),
rows-pass clip (`1bed9fe`), and post-advance eval (`2a54058`)
chain compounding. Caveat: dump predates `021350e`+`e6e4f01`
(SM-transition ownership, isPaused on mounts).


## Delta row — binary `61a298c` (vmeval SM/VM-eval chain)

| binary | ab-streams equal | full-pass fixtures | frames equal |
|---|---|---|---|
| `2f8dc76` | 221 | 74 | 6901/26314 |
| `61a298c` | **333** | **129** | **10172/26314** |

+112 streams / +55 full-pass / +3271 frames vs `2f8dc76` — the
482 comparator-pairing rewrite, unbound-VM fail-closed, and
autoplay-off chain (`61a298c`) closing component_based_conditions,
viewmodel_based_condition, custom_property_enum and the VM-condition
cluster. Caveat: intervening sibling-worker commits (selfmask,
clipenum) also landed in this window — delta is cumulative, not
solely vmeval. Regression cert: 66 mechanism-using all-zero fixtures
byte-compared old-vs-new binary, all were already failing — zero
regressions. 116 partial mechanism fixtures not old-diffed (named
residual).

## Underdraw census — `2f8dc76` (k=8 ours vs drawPath golden)

**TRUNCATED at 300s (15 — instrument artifact, NOT eval):**
1200s re-dump verdicts — car_widgets COMPLETE (120 fr): **-1162
real** (34860 vs 36022, not -16.8k); hunter_x still truncates but
per-frame reality is **overdraw** (543 vs 316 fr0), not underdraw;
layoutstest **unmeasurable** — 1200s corpus dump → 18 lines,
900s single-frame probe on `TestScroll` (its only draw-bearing
artboard, golden 2151 fr0 draws) produced zero output →
**eval-cost divergence**: a frame doesn't eval in 15min
(layout eval pathology, mechanism class `rive-eval-cost-layouts`).
1200s re-dump outcomes (files wiped by sibling sweep — rates
from `/tmp/redump_trunc.log`):
- **hunter_x exits underdraw: +82 net overdraw at fr0** (per-artboard
  probe, all 11 abs) — FUI_nested +56, Light Effect +11, button_DB
  +7, rest ±3; the -52k was truncation+stale-state, NOT underdraw
- **db_health_tracker exits underdraw: +26 net overdraw at fr0**
  (per-artboard probe, all 11 abs) — Artboard +14, Module Sleep +9,
  rest ±2; the -40k was the same artifact class
- The per-frame-rate "underdraw" narrative is dead for both —
  where frames land, we're within ~2% of golden; where they don't,
  it's `rive-eval-cost`, not missing content
- **layoutstest** unmeasurable — eval-cost (see above)
- **car_widgets** -1162 → **AT PARITY, harness artifact**: fr0
  exact on all 4 artboards (612/68/413/69) AND all 30 frames
  static-exact; golden's total carries an extra draw pass per
  artboard in the `--- static t=0 ---` **preamble** (612+68+413+69
  = exactly 1162) — ref's dump emits a static-pose pass before
  frame 0 that ours doesn't. Not a render gap: corpus-compare must
  exclude or emit the preamble (same artifact may sit under other
  complete-dump deltas)
- **Remaining (echo_show, superbowl, joel_signed, zombie_skins,
  joel_v3, death_knight, rewards_demo, bidirectional_binding_source,
  bullet_man, bindable_focus_tree_swap): eval-cost class** — the
  1200s cap kills these fixtures mid-dump; honest verdict is
  `rive-eval-cost` unmeasurable-at-corpus-grain, numbers pending
  eval-speed work, not truncation artifacts.

**Real underdraw (complete dumps):**
- `data_binding_test` -2260 → **PORTED at fr0**: concentrated in
  `artboard-5` (ours 72 vs golden 142, other 4 abs exact). Stream
  diff proved the missing 70 were all `ff040404` style=0 strokes —
  type-24 paints parented as **children of the row's
  ForegroundLayoutDrawable (513)**, while the FLD paint scan only
  looked at siblings. Fix: FLD pass now enumerates paint children
  too and emits per-paint (style/thick/join/cap from the stroke) →
  **ab=381 now 142/142 k8 exact**. `rive-databound-second-paint`
  → fixed at frame-0 grain; **full-frame at `d36ee22`: 2700→4800
  vs golden 4960** (-160 remains). FLD-regression check: sampled
  `data_bind_test_cmdq` (+389 vs golden — all style=1, zero
  stroke-children emitted → pre-existing overdraw, NOT the fix),
  `component_list_1` -19, `collapsing_elements` +3598 (matches
  pre-existing census number). No stroke-overdraw regressions —
  fix fires only where type-24 children sit under FLDs.
- `text_feather_falloff` -2011 (120 vs 2131) — **feather expansion
  not emitted**: golden fr0 carries 87 draws including verb=518
  and verb=926 mega-contours (per-glyph falloff layers) vs ours
  ~4/frame (base glyph only) → `rive-feather-ops` — the feather
  effect's concentric contour expansion is a named feature gap,
  not a count discrepancy
- `text_style_global_sharing` -496 → **PORTED**: `styleId` resolves
  through `TextStyleGlobal`(1101) — `artboardId`(493) names the
  artboard owning the real type-137 style; the 1101's own
  `ViewModelInstance`(437)→`ViewModelInstanceNumber`(442) carries
  the live `fontSize`(575). Main fr0 **0→11 vs golden 13**; 2
  residual draws (styleId slots not file-unique — first-match
  scan misresolves duplicates across artboards)
- `text_input_tray` -456 → **AT PARITY**: artboard-scoped styleId
  resolution (slots are per-artboard — every artboard repeats
  8/15/41 on its 137s; 'Steps' matched artboard-147's style →
  fontSize=0 → drop) + `TextStyle`(573) fontSize fallback +
  `TextInputCursor`(571)/`TextInputText`(572) emit as empty-path
  draws. All 4 artboards fr0-exact (8/8/8/12); full dump 1080 vs
  golden 1116 — delta **−36 = the preamble static-pose pass**
  (same artifact class as car_widgets); residual: caret alpha
  `ff` vs `80` (blink-state source TBD)
- `global_variables_test` -310, `global_viewmodels_test` -221

**Real overdraw (complete dumps):**
game_menu_ad_police_files +6748, collapsing_elements +3598,
virtualized_row_hover_exit +3597, component_list_virtualized +1774,
data_viz_demo +1547, hit_test_test +1367 — mounted/list expansion
we emit where ref gates.

- **58 fixtures fully pass** (every artboard, all 30 frames): static
  design, simple bindings, script-driven, and trigger/color/enum
  comparator content matches byte-for-byte — animascript_input_keyboard,
  bidirectional_precedence, bindable_artboard_child,
  component_list_row_click, component_list_virtualized_{ltr,rtl}_row,
  custom_property_{enum,trigger}, data_bind_artboard_input,
  data_binding_test_2, data_converter_interpolator_reset,
  databind_{artboard,external_artboard_child,external_artboard_main},
  early_exit_reversal, focusable_element, formula_random,
  frozen_pose_rows, hosted_audio_file, image_listener_targets,
  interpolation_zero_duration, keyboard_event_to_script,
  legacy_script_hit_test, library_data_enum_test,
  library_view_model_test, library_vmtest_1_host,
  library_with_text_and_image, list_to_path, listener_input_values,
  luau_shader_signed, quiet_nested_list_text, rapid_pointer_events,
  rebind_with_nested_viewmodel, recursive_lists,
  reset_shared_viewmodel_instance_test, scope_probe,
  script_affects_has_changed, script_artboard_test,
  script_color_data_test, script_inputs_test_1,
  script_paths_{opacity_,}test, scripted_{boolean,color,enum,graph,
  property_image,transition_condition}, scripting_linear_animation,
  scripting_root_viewmodel, shared_viewmodel_instance, smi_test,
  solo_nested_artboard_leaf, stateful_bindable_host, text_input_event,
  text_style_global_list_item, viewmodel_image_reset,
  viewmodel_runtime_file.
- 31 fixtures produce 0 compared frames — **classified below** (no
  crashes/timeouts; all are comparator-coverage verdicts).
- **Failing cluster:** state machines + ViewModels + nested artboards
  + animation blending — db_health_tracker, data_viz_demo, ball_test,
  component_list_*, joystick — the runtime-semantics layer.

## The 31 zero-compared fixtures — verdicts

`0/0` means the golden contributed no comparable draw/clip events
(tier1 drops standalone `save`/`transform`/`restore`). Split:

- **VACUOUS (8)** — golden frames contain only transforms AND ours
  emits empty frames; nothing to compare, consistent: rotation_constraint_wrap,
  scripted_interpolator_converter_inputs,
  scripted_interpolator_transition_converter, scripted_string,
  viewmodel_deep_chain, viewmodel_fan_out, viewmodel_instance_chain,
  viewmodel_self_reference.
- **CONSISTENT-EMPTY (7)** — golden drawless; ours emits
  transform-only ops, zero `k=8` draws — same verdict: collapsed_nested_databind,
  component_list_rtl_host, component_list_rtl_row, list_item_parent_trigger,
  nested_artboard_cycle, script_input_artboard_cycle,
  scripted_interpolator_layout_inherit.
- **OVERDRAW (1, real divergence)** — **paintless_trim**: golden
  drawless (0 drawPath) but ours emits 30 `k=8` draws — we draw
  where native draws nothing. New residual `rive-paintless-draw`
  (below).
- **STATIC-GOLDEN uncompared (15)** — goldens carry a
  `--- static t=0 ---` section with real `drawPath` events and no
  `--- frame` sections; ours dumps real frames. tier1's frame-join
  never reaches the static body → invisible to the map. Verdicts
  require a static-side compare (ours frame-0 vs golden static):
  circle_clips (11 golden draws), dependency_test (3),
  distance_constraint (3), draw_rule_cycle (5),
  draw_target_missing_drawable (5), drawable_custom_properties (7),
  fix_rectangle (4), juice (20), long_name (2), off_road_car (106),
  tape (1), text_style_keyed_font (1), trim_path_linear (3),
  two_bone_ik (3), walle (1).

| fixture | status | numbers |
|---|---|---|
| car_widgets_v01 | floor | 579/612 signature-aligned, draws 612/612, clips 17 vs 25 golden — `5a502f8` Angle layer now resolves `animId=7` (was -1) |
| hunter_x_demo | divergent | ours 543 draws / 34 clips / ~6575 pts vs ref 316 / 130 / ~3175 — SM conds resolve; gap is nested-anim (ported `3e85b1e`, unmeasured in this dump) |
| text suite (ti125/ti131) | near | 2603 verbs vs golden 2569 — residuals named |
| component_stateful_vm_instance | op-identical | ✓ |
| data_bind_artboard_input | op-identical | ✓ (full-pass) |
| animated_clipping | divergent (pre-existing) | order-rotated 4 draws — predates SM gate |
| nested_artboard_opacity | divergent (pre-existing) | alpha 0x54 vs 0xff — predates SM gate |
| component_stateful_vm_instance_2 | divergent (pre-existing) | order + identity 1/4 — predates SM gate |

# Named residuals (the gap map)

These are bounded, falsifiable, and recur across fixtures — they are
the closing plan, not a bug list:

1. **`rive-sm-vm-condition-eval`** — **CLOSED for numeric comparators**
   at `5a502f8`: 482 clusters `[482(op), 473, 447(586+588), 479, 484(652)]`
   evaluate `left OP right` via `findVmInstance`/`vmScalarOf`/
   `boundStaticProp` honoring `hasKeyframedScoped`, with ord-0
   auto-bind when the bound scope doesn't address the requested VM.
   Verified: G_Meter Angle `0==0` fires → `animId=7`; Level `-20` vs
   thresholds correctly fails. Remaining edges (fail-closed, not
   guessed): color/string/bool/artboard comparator types, explicit
   multi-instance ord selection beyond auto-bind.

2. **`rive-sm-multi-layer`** — IMPLEMENTED + VERIFIED (`g_smAnimList`
   collects one winner per `StateMachineLayer` base → `g_activeAnims`;
   topmost layer wins shared props). Nested-mount VM auto-bind landed:
   `artboardIsMountTarget` gates `findVmInstanceLocal` so mounted
   artboards resolve their viewModelId instance (ref
   `completeViewModelInstances`); non-mounted viewModelId artboards keep
   unbound fail-closed. smprobe-verified: car_widgets TIRE=4 simultaneous
   winners, G_Meter=2, COMPASS=1 (was all empty). Full op-stream equality
   for car_widgets still needs the slow emit path (22k objects).
   **`rive-bone-constraint-eval`** — RESOLVED: TranslationConstraint(87)/
   ScaleConstraint(88) eval landed in `constrainedWorld` (shared
   TransformComponentConstraintY keys 172-195, ref constraint.cpp
   semantics). Verified firing on coin bone13 (y 45.398→45.148 = the
   documented −0.25). **`rive-skin-path-contours`** — RESOLVED for the
   contour gap: the "missing quad" was inner-Feather(533)
   `rebuildInnerPath` (feather.cpp:85) — `addRect(bounds.pad(str*1.5))` +
   `addPathBackwards(path,innerOffset)` — not a dropped path or
   multi-contour split. `buildFeatherInnerPath` landed; all 4 evenOdd
   fills now emit quad+reversed-circle byte-exact vs golden. **`coin`
   FULL PARITY 30/30** — the residual "7-vs-6 verb" was an ORACLE bug,
   not emit: `tier1_compare.our_events` read `int(o[5])` (first digit
   only) so `OP k=10` clippop mis-parsed as `k=1` moveTo → phantom
   verb, and `clippop` emitted an event golden lacks. Fixed `opk()`
   full-int parse + clippop→pend-reset. Coin was emit-correct all
   along once innerPath landed.

3. **`rive-nested-artboard-nested-anim`** — ported at `3e85b1e` (t53):
   NestedStateMachine(95)/NestedSimpleAnimation(96) children drive
   mounted artboard anims; `19fa298`/`8949049`/`7ad7e47` added
   NestedBool/NestedTrigger inputs + trigger conditions +
   stray-cluster fail-close bound. Delta pending the HEAD re-dump —
   hunter_x was 543/34 vs 316/130 at `5a502f8`.

4. **`oshun-canvas-clip-atlas`** — rasterizer (not eval) residual:
   `~/src/oshun/canvas/index.macos.kz` clip masks rasterize
   union-bounds at device size into a 2048²→4096² path atlas.
   Bounds-overflow half **fixed at `ea5678d`** (viewport-clamped);
   accumulated-fill half open — shelf grows only at `beginFrame`,
   mid-frame overflow still panics. Blocks ours-pixels on
   clip-heavy fixtures (car_widgets, hunter_x), invisible to the
   op-stream map.

5. **Text residuals** — ~1 glyph on ti125/ti131, unimplemented
   `TextFollowPathModifier`, per-character cluster-splitting
   approximation, reduced UAX#14 opportunities.

6. **Clip coverage** — car_widgets 17 pushes vs 25 golden clipPaths
   (badge visibility condition now evaluates; 17→25 unlock pending
   `rive-sm-multi-layer` and/or later frames). hunter_x 34 vs 130 —
   nested-content family, delta pending HEAD re-dump.

7. **Pre-existing divergences** — animated_clipping order,
   nested_artboard_opacity alpha, component_stateful_vm_instance_2
   identity — attributed to baseline `4147db1`, unrelated to SM gate.

8. **`rive-paintless-draw`** — found by the 0-compared census:
   `paintless_trim` golden contains zero `drawPath` events (native
   draws nothing — a trim-path with no paint) while ours emits 30
   `k=8` draws. We draw unpainted geometry native skips.

9. **STATIC-GOLDEN comparator gap** — 15 fixtures' goldens carry only
   `--- static t=0 ---` sections (draws present, no `--- frame`
   sections); tier1's frame-join never compares them. A static-side
   comparator (ours frame-0 vs golden static events) converts them
   to real verdicts — comparator work, not eval work.

10. **Corpus segfaults** — two fixtures segfault `corpusdump`
   (names land in `_fails.txt`/truncated `.txt` at sweep end);
   verdict CRASH, not silent pass.

# The closing plan

The three walls are shared subsystems, not per-fixture bugs. Build them
once; fixtures become regression tests:

- **VM/SM evaluation** (residual 1) is the highest-leverage target —
  it gates car_widgets' remaining 33 signatures AND clips AND likely
  parts of hunter_x's mounted-content state.
- **Nested-animation playback** (residual 2) is feature-sized but
  fully scoped — the 95/96→animation mapping decode is the only
  missing piece before the port is mechanical.
- **Text residuals** (3) are independent and smaller.

# What "done" looks like

Zero unexplained divergence across the corpus: every fixture either
matches the oracle or carries a residual specific enough to falsify
in one probe. The residual ledger is the gap map — each entry closes
by fix + re-measure, never by reclassification. Done is not "good
enough to ship"; done is "the oracle has nothing left to say that we
can't answer."
