# Authored-file parity

`oracle/authored_parity.py` runs the reference rendering and our `kr/rive:opsdump`
on the same authored file, digests both, and names the first layer that differs.

    python3 oracle/authored_parity.py FILE              # one artboard, dumper reference
    python3 oracle/authored_parity.py --all-artboards FILE
    python3 oracle/authored_parity.py --golden FILE      # real-render reference
    python3 oracle/authored_parity.py --attribute AB FILE # per-class draws + skip reasons
    python3 oracle/authored_parity.py --save-baseline    # always with --all-artboards

Verdicts: `op-identical`, `divergent` (first layer named), `ref-unavailable`,
`ref-incomplete` (the reference cannot produce the content — see below).

This file is the state of record. Superseded findings were removed; git history
holds them.

## Current status (2026-11-19)

| file | artboard | draws ref/ours | verdict | remaining cause |
|---|---|---:|---|---|
| joystick_databound_keyframe_test | Main | 2/2 | **op-identical** | — |
| car_widgets_v01 | Main_Artboard | 612/628 | divergent | +16, layout-driven over-draw |
| | TIRE PRESSURE | 68/73 | divergent | +5 |
| | COMPASS | 413/417 | divergent | +4 |
| | G_Meter | 69/66 | divergent | −3, keyframe slot match |
| data_viz_demo | Main | 199/196 | divergent | −3 |
| | HorizontalBars | 40/34 | divergent | −6, per-run text |
| | ColorGuide | 38/38 | draw-order | order only (identity-set 38/38) |
| | VerticalBars | 31/33 | divergent | +2 |
| | LineBars | 20/20 | draw-order | order; positions within ~0.1 |
| | Data | 45/46 | divergent | +1 |
| | Pie Chart | 16/16 | draw-order | order only, after text opacity landed |
| | Circles | 44/44 | draw-order | order; positions within 0.08 |
| jellyfish_test | Jellyfish | 2/1, 1/0 | divergent | mesh |
| inventory_demo_test_v2 | — | — | ref-unavailable | importer assert (`file_asset_importer.cpp:25`) |
| component_list_1 | Main | **17/17** golden | **op-identical (golden)** | — |
| component_list_follow_path | Main | **29/29** golden | draw-order | row colour + order |

Gate suite: **33 gates, 32 PASS, 1 KNOWN (mesh), 0 FAIL**, plus the leaf
self-test PASS (`oracle/run_gates.py`). `KNOWN` = a gate whose manifest label is
LIMIT/NOTE; only an unlabelled or PASS-labelled failure fails the suite.

## What is verified today

| capability | evidence |
|---|---|
| path geometry, fills, strokes, fill rule, blend mode | joystick op-identical |
| nested artboard expansion, instance clipping | nested fixtures byte-exact |
| colour animation, ancestor opacity culling | reproduces the reference's drawn set |
| data-bound component lists (rows, follow-path placement, list SMs) | draw counts equal the goldens exactly: 17 and 29 |
| root-artboard clipping | golden has one layout clip, never an artboard-bounds clip |
| per-handle leaf state (vm binding, input schedule, pointer channel) | `selftest.handles` passes on three fixtures |

## Open work

Each item carries the measurement that identifies it and the step that follows.
None is a missing predicate; all four are structural or blocked.

### 1. Clip grouping — LANDED (936e97a)

car_widgets Main_Artboard emitted **276 clips against the reference's 25**; every
one came from the `ClippingShape` (type 42) site pushing per shape. The fix holds
a clip stack open across the shape pass: each shape's wanted CS set is diffed
against the stack (common-prefix pop/push), so one clip wraps each contiguous run.
Result: **15 clips** — at the low end of the ~15 expected; ref's 25 means we now
under-clip by 10 (CS components whose subtrees carry no type-3 shapes we emit, or
unresolved srcId matches — named residual, not yet chased). Verdict layer moved
to the pre-existing drawable-count +16 over-draw. No regressions on
animated_clipping / clip_tests / nested_artboard_opacity.

### 2. Layout **sizing**, not placement (corrected 2026-11-20)

An earlier version of this item claimed large placement offsets (`+20/−118` on
LineBars, `+56.66` on Circles, `(30.29, 57.66)` on a constraint target). **Those
numbers were mispaired**: in both fixtures the colour used to match a reference draw
belonged to a *text label* (313-point glyph outlines), not to the shape.

Re-measured against the right drawables:

- Circles is **594x120** (not 260x190 — that is VerticalBars/LineBars). Its circles
  are `80ffffff`, 12 points, at `ty 56.5791`; ours are at `56.5` — **0.079 off**.
- LineBars' deltas are the same order (~0.1), not tens of units.

What is actually missing is **sizing**: `layoutSizeOf` returns stored sizes with no
Yoga fill/grow distribution, while rive computes a box (e.g. target 2419's computed
box is 56.2857 x 113.1582 against a stored 25 x 110). The scale-type keys
(**655** width, **656** height: fixed / fill / hug) decide this; stored width/height
are the base, not the answer.

Also corrected: `TransformConstraint` (type 83) has **no code path** in
`rive/index.kz` at all — only FollowPath (165) is handled. Constraint-driven
positions therefore come from the ordinary transform chain, which is why they land
close but not exact.

Next: implement fill/grow distribution in `layoutSizeOf` and add type-83 handling;
verify against the relinked probe's Yoga output rather than against draw colours.

### 3. Draw ordering — blocked on the reference

ColorGuide's 38 drawables are **identical** by (composed CTM, colour, style) and
ordered differently. Stream, reversed, DFS pre-order and row-major orders all fail;
ordering is material (703/703 draw pairs overlap on ColorGuide).

**The dumper can be relinked** — `oracle/build-dump.sh` does it, and the result
dumps byte-identically to the shipped binary, so it is the same runtime. The only
objects missing from `librive.a` are `rive-cpp/utils/no_op_factory.cpp` and
`rive-cpp/src/renderer.cpp`; the archive has no RTTI, so the link takes `-fno-rtti`.
That makes a ground-truth probe possible: print `LayoutComponent` boxes, world
transforms and `TransformConstraint::targetTransform`, and (with a `Shape::draw`
patch) a stable drawable id per `drawPath`.

Getting further needs a stable drawable id in the reference stream. **The dumper can
be relinked** — an earlier note here said otherwise and was wrong: the undefined
symbols are supplied by `rive-cpp/utils/no_op_factory.cpp` and
`rive-cpp/src/renderer.cpp`, not by a missing renderer archive. A probe built that
way can also ask rive's own Yoga for computed layout boxes, which is how the sizing
item above was corrected.

### 4. Mesh

The gate's headline failure is a **496-pixel magenta seam** along the artboard
quad's shared triangle edge (the probe's clear colour showing through one pixel),
not our path data: the reference draws the same `ff313131` fill and our ops for it
are correct. The remaining colour/coverage disagreements are separate and unresolved.

### Smaller, named

- **text advance — RESOLVED (3631aa6)**: the 0.73-unit gap was GPOS **PairPos
  format 2** (class-based records), not the format-1 lookup that had been
  implemented, and not the `kern` table (the font has none). With it,
  `component_list_1` is op-identical against the golden.
- **paint alpha — RESOLVED**: `Pie Chart`'s six labels were text draws whose
  `WorldTransformComponent.opacity` is 0.400; the text path never folded opacity into
  the colour, so the reference's `66ffffff` came out `ffffffff`. Text now multiplies
  its own and its ancestors' opacity into the run colour, the way the shape path
  always did. The fixture moved from `paint` to `draw-order`.
- **G_Meter −3**: keyframe groups are matched by derived slot because the file
  carries no object ids.
- **per-run text**: the reference's text-draw counts differ between artboards with
  identical run structure, so the rule needs reference identity.
- **script VM (Lua)**: `scripted_*` fixtures need a Lua→Koru transpile or a script
  VM — feature-sized and separate; see `GATED_REVEAL.md`.
- **facade globals**: `g_activeAnim`, `g_blendFrom/T`, `g_cframe`, `g_rowVmid`,
  `g_instVmid`, `g_rowInstOrd` are still module-global; the restore is a `defer` so
  they cannot be left dirty, but they belong on the handle.

## Instrument truths

Every one of these was a way the harness lied; each changed a conclusion when fixed.

| truth | what it hid |
|---|---|
| draws are compared as **sets**, not positions | four artboards looked like paint failures and were ordering only |
| colours compare **8 digits** | we recorded gradient paints as opaque black for many rounds: `FF000000` where the reference has `00000000` |
| the **dumper binds no data** | data-bound lists render empty there: 1 vs 17 and 3 vs 29 draws. Use `--golden`; `ref-incomplete` flags it automatically |
| the baseline must be **regenerated** (`--all-artboards`) | an 11x clip divergence went unreported while drift compared against a months-old state |
| probes build to **unique paths** | `koruc run` writes a shared `./a.out`; a concurrent session swapped the measured binary |
| `oracle/dump FILE <frames> <dt>` | the second argument is a frame count, not an artboard index |
| the triangle trace used the **full affine** | it reported every triangle as a degenerate line |

Guards now in the harness: `ref-incomplete` fires only when the reference is under
half the golden (so a regression that reduces our draws cannot hide behind it), and
the leaf self-test fails when a probe produces no output (so a broken toolchain
cannot read as a pass).
