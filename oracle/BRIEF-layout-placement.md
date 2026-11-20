# Brief: layout **sizing** (not placement) in authored Rive files — v2

Supersedes v1, which was withdrawn: its deltas paired our shape draws against the
reference's *text-label* draws, so they measured the distance between different
objects. Everything below was re-measured against the right drawables, most of it
with ground truth from rive-cpp itself.

## Ground truth is now available

`oracle/build-dump.sh` relinks `oracle/dump` against rive-cpp's own archives. The
only objects missing from `librive.a` are `rive-cpp/utils/no_op_factory.cpp` and
`rive-cpp/src/renderer.cpp`; `librive.a` has no RTTI, so the link takes `-fno-rtti`.
The resulting binary dumps **byte-identically** to the shipped one, so it is the
same runtime.

With that link working, a probe can be built against rive-cpp that prints
`LayoutComponent::layoutX/Y/Width/Height`, `worldTransform`, and
`TransformConstraint::targetTransform` — the exact numbers a fix must hit. A source
patch to `Shape::draw` can also stamp a stable drawable id, which is what draw
ordering needs.

## The defect, stated correctly

**Container positions are already right. Sizes and sibling distribution are not.**

| object | our size | rive's computed size | our offset | rive's offset |
|---|---|---|---|---|
| 2419 | 394 x 120 | **56.2857 x 113.1582** | (100, 0) ✓ | (100, 0) |
| 2434 | 3.25 x 4.8409 | **594 x 6.8418** | (0, 120) | (0, 113.1582) |
| 1385 | 240 x 70 | **40 x 106.0688** | (0, 0) | (0, 45.4581) |
| 1430 | 5.6875 x 8.4716 | — | (0, 190) | (0, 171.5269) |

The cause is in `layoutSizeOf`: it treats width/height units `607/608 == 3` as
"fill the parent" and returns the **whole parent content box** for every such child.
With seven fill siblings in a 394-wide row, each claims 394 — so positions compute
correctly while sizes balloon and siblings stack wrongly.

The decisive properties are **not** in the earlier key table:

| key | meaning |
|---|---|
| **655 / 656** | layout width / height **scale type**: 0 fixed, 1 fill, 2 hug |
| 607 / 608 | units: 1 point, 2 percent, 3 auto |
| 598 | flex direction (0 col, 2 row; 1/3 reversed) |
| 604 | wrap |
| 630 / 631 / 632 | align / justify / stack alignment |
| 179 / 180 | constraint source / dest space |
| 512–515 / 516–519 | padding / margins |

Mapping (rive-cpp `src/layout_component.cpp:1236-1345`): a **fill** axis becomes
`flexGrow = 1` with `flexBasis auto` on the parent's main axis, or `alignSelf =
stretch` on the cross axis; **hug** uses the measured content size (**plus
padding** — ours omits it, which is the 4.8409 vs 6.8418 gap); **fixed** uses the
stored size. All stored sizes in these chains are overridden by that model — the
"child wider than parent" oddity in v1 was simply every link being `fill`.

## Second, separate defect: `TransformConstraint` is not implemented

Type **83** has **no code path** in `rive/index.kz`: `hasConstraintChild` accepts
only 165, and `constrainedWorld` implements only FollowPath. Constraint-driven
positions therefore fall back to the authored `Node` transform, which happens to be
close (0.079 off on Circles) and wrong elsewhere (LineBars' pitch is 39.5 instead of
40 because six shapes constrained to inner boxes are placed at their authored
offsets).

rive's math (`src/constraints/transform_constraint.cpp:9-17`):

    targetTransform = target.world * translate(size.w * originX, size.h * originY)
    // then decompose both, shortest-arc blend rotation, lerp x/y/sx/sy/skew by strength

with `originX/Y` default 0, source/dest space at keys 179/180.

## What a fix looks like

**A. sizing (one conceptual change).** Solve each artboard's `LayoutComponent` tree
top-down into a box table, then have `layoutOffsetOf`/`layoutSizeOf` read the table.
Per container: content box = box − padding; main axis from 598; gap 498/499; per child
base size from 655/656 + 607/608; distribute free main space to fill items, shrink
when negative; align per 632/631; absolute (597 == 2) keeps the existing edge math.
Fix the hug measure to add padding.

**B. Type 83** in `hasConstraintChild` + `constrainedWorld`, as above, keeping 165
and 625 untouched.

Order matters: B alone would use the wrong sizes and make positions worse.

## Acceptance, stated so it cannot fool itself

Ground truth (from the relinked probe):

    layoutSizeOf(2419)  == 56.2857 x 113.1582 ±0.01   layoutOffsetOf(2419) == (100, 0)
    effectiveWorld(2068) == (156.2857, 56.5791)
    effectiveWorld(1262) == (30, 55.4581)
    layoutSizeOf(2434)  == 594 x 6.8418               layoutOffsetOf(2434) == (0, 113.1582)
    layoutSizeOf(1385)  == 40 x 106.0688              layoutOffsetOf(1430) == (0, 171.5269)

Harness: `python3 oracle/authored_parity.py --all-artboards data_viz_demo.riv` —
Circles' **identity-set** must go 14/44 → 44/44 and LineBars' 6/20 → 20/20.

**Do not expect `op-identical`.** Draw counts already match (44 = 44, 20 = 20) and
the remaining difference on those artboards is draw *order*, which is a separate
blocker: `first_divergence` only reaches the bbox test when positional colours
match, and the reference emits bottom-row labels before the circles. Quote the
identity-set, not the verdict.

Regressions that must not happen: joystick `op-identical`; `component_list_1 --golden`
`op-identical`; gate suite **32 PASS / 1 KNOWN / 0 FAIL**.

## Measurement hygiene

This workspace is edited by more than one session at a time. A single
`--all-artboards` run reported Circles ours = 196 against a baseline of 44; a re-run
a minute later gave 44. **Do not trust one run** — repeat, and compare against
`oracle/parity_baseline.json`.

## Deliverable

The sizing solver (A) plus type 83 (B), or a refutation with numbers from the
relinked probe. A patch that hits the ground-truth boxes above is correct even if
the harness verdict still reads `draw-order`.
