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

## Current status (2026-11-20)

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
| | LineBars | 20/20 | draw-order | order only (identity-set 20/20) |
| | Data | 45/46 | divergent | +1 |
| | Pie Chart | 16/16 | draw-order | identity-set 10/16, **not** order-only — see below |
| | Circles | 44/44 | draw-order | order only (identity-set 44/44) |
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

### 2. Layout **sizing** — LANDED, and TransformConstraint with it

`layoutSizeOf`/`layoutOffsetOf` now read a per-handle box table solved
top-down per artboard (`ensureLayout`/`solveLayoutChildren`): 655/656 scale
types (fixed / fill / hug), 607/608 units (point / percent / auto), fill
distribution with fractionalWidth, hug = measured content **plus padding**,
flex direction/gap/alignment (632), reverse and absolute children. Verified
against the relinked `oracle/probe_yoga.cpp`:

| object | ours | rive |
|---|---|---|
| 2419 | 56.2857 x 113.1591 @ (100, 0) | 56.2857 x 113.1582 @ (100, 0) |
| 2434 | 594 x 6.8409 @ (0, 113.1591) | 594 x 6.8418 @ (0, 113.1582) |
| 1385 | 40 x 106.0699 | 40 x 106.0688 |
| 1430 | @ (0, 171.5284) | @ (0, 171.5269) |

Residual is <=0.0015 (text line-height measurement), inside the brief's
+/-0.01. The old "placement" deltas were the mispairing documented above:
Circles' circles are 0.079 off, LineBars' ~0.1, not tens of units.

Type 83 **TransformConstraint** also landed: `hasConstraintChild` accepts
165 and 83; `constrainedWorld` implements
`targetTransform = targetWorld * translate(size * origin)`, source/dest
space, and the decomposed shortest-arc blend. Two ancillary fixes were
required: Bone/SkeletalComponent/RootBone (38-41) are now TransformComponents
in the ancestor walk, and RootBone reads its own x/y keys 90/91. Without
them the constraints on RootBone 2093 were invisible and every gradient
circle drew at the authored artboard centre.

Identity-set: **Circles 14/44 -> 44/44, LineBars 6/20 -> 20/20**. The last
Circles draws were not layout: a non-inner `Feather(533)` paint offset
(offsetY=4 on the black ring) adds a world translate
(`shape_paint.cpp:158-165`); the LineBars residuals were a plain Shape child
of a layout container, which is not a Yoga participant and keeps its authored
transform, and the first stroke's `Feather` offsetY=-1.

Regressions checked with `oracle/check.sh`: joystick op-identical,
`component_list_1 --golden` op-identical, 33 gates 32 PASS / 1 KNOWN / 0 FAIL,
leaf self-test PASS.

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

**Where the order comes from (source read, not yet measured).** rive does not simply
walk its objects. `Artboard::updateDrawables` links drawables into a doubly-linked
list and then sets `m_FirstDrawable = lastDrawable` (`rive-cpp/src/artboard.cpp:896`),
and `drawDrawableRange` iterates `drawable = drawable->prev`
(`artboard.cpp:3431`) — i.e. **reverse of insertion**. Two things break the naive
"reverse the stream" fix already tried: clipping shapes are then interleaved between
drawables that share clippings (`artboard.cpp:898`), and draw targets are spliced
before/after a target drawable (`artboard.cpp:854-890`). So the permutation is a
reversal *plus* splice operations, which is why stream / reversed / DFS pre-order all
failed. A `Shape::draw` patch that prints the shape's runtime id (its slot) per paint
would turn this into a measurable permutation instead of an inference.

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
  always did. The fixture moved from `paint` to `draw-order`. **The colour is fixed,
  but the residual is not order**: identity-set is 10/16, and the six misses are the
  data-bound labels. The dumper binds no data, so its text draws carry 0–14 points of
  placeholder glyphs; ours draws the default run (177 points) six times. There is no
  golden for this artboard (`--golden` covers the first artboard only), so no
  reference here adjudicates label *content*. Do not chase 16/16 against the dumper;
  it is the `ref-incomplete` trap with equal draw counts.
- **follow-path target world — RESOLVED (this commit)**: `shapeWorld` baked the
  artboard's authored `Node.x/y` into its children. data_viz's Pie Chart artboard is
  authored at `(-780, 968)`, so the pie target resolved to `(-565, 1168)` and every
  constrained label sat at the path's start: all six drew at `(-565.0, 994.5)`.
  `shapeWorld` now treats an artboard as the coordinate root, as `effectiveWorld`
  already did. Separately, the FollowPath `distance` (key 363) was read with bare
  `keyframedValue`, which returns 0 for an unkeyframed property — the labels'
  authored `0.12 … 0.60` never arrived. Both now read the static property unless the
  file keyframes it (`hasKeyframed`, the same pattern the Node path uses). Evidence
  is the new `RIVE_TRACE_FP` line: `tgtW=(215.00,200.00)`, `dist=0.120 … 0.600`,
  positions spread around the pie. The labels are still 6 identity misses because of
  label content, above.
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
| the probe **build** must receive the probe's env | `run_probe` passed `env` (with `ZIG_GLOBAL_CACHE_DIR`) only to the binary, not to `koruc build`. Under a sandbox that forbids writes to `~/.cache/zig`, any cache-missing compile died with `manifest_create PermissionDenied` and read as `ours-unavailable`: both op-identical checks and the leaf self-test failed while the decoder was fine. `env` now goes to the build |

Guards now in the harness: `ref-incomplete` fires only when the reference is under
half the golden (so a regression that reduces our draws cannot hide behind it), and
the leaf self-test fails when a probe produces no output (so a broken toolchain
cannot read as a pass).
