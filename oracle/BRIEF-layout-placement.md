# WITHDRAWN — the numbers below are mispaired

**Do not hand this to anyone.** A second-opinion review (2026-11-20) showed the
evidence table is wrong, and the errors were reproduced here:

| claim in this brief | what the data says |
|---|---|
| Circles artboard is 260x190 | it is **594x120** (260x190 is VerticalBars/LineBars) |
| reference white circles sit at `ty 113.1582` | those draws have **313 points** — they are **text labels**. The actual circles are `80ffffff`, **12 points**, at `ty 56.5791` |
| our circles are 56.66 units too high | ours are at `ty 56.5`, i.e. **0.079 off** — essentially correct |
| LineBars offset `+20/−118`, uniform | the pairing was again ours-circle against the reference's *text label*; the real deltas are order 0.1 |
| `TransformConstraint` math and id resolution are fine | type 83 has **no code path at all** in `rive/index.kz` (only 165 FollowPath) |
| the dumper cannot be relinked | it can: the missing symbols come from `rive-cpp/utils/no_op_factory.cpp` and `rive-cpp/src/renderer.cpp` |
| Main's 0.9841 scale is a layout scale | it is the authored `Node.scaleX/Y` on six Text objects, and we already emit 0.984 |

The one that matters most: **the placement defect is far smaller than this brief
claims**, and it is in `layoutSizeOf` (no Yoga fill/grow distribution, scale-type
keys 655/656), not in a missing translation solver. A corrected brief supersedes
this file.

---

# Brief: layout placement in authored Rive files

A self-contained problem statement for an outside model. It assumes no repo access;
everything needed to reason is here, plus file anchors for a model that does have it.

## What the system is

`koru-rive` decodes an authored `.riv` binary into a flat **op stream** (paths,
matrices, clips, draws) that Koru/Omni replays. Correctness is measured by
`oracle/authored_parity.py`, which diffs our stream against rive-cpp's recording
renderer (and, for data-bound files, against rive's real render in
`oracle/goldens/corpus/*.txt` via `--golden`).

Current standing: **two files op-identical** (joystick, component_list_1), gate suite
32 PASS / 1 KNOWN / 0 FAIL (33 gates). Every remaining *count* divergence in the
chart fixtures comes from one unsolved area: **layout placement**.

## The ask

Design and sketch the layout pass (a Yoga-compatible subset) that turns the stored
layout data into the world positions rive uses, or show with evidence that the data
encodes positions some other way. Precise acceptance tests are below.

## Three consumers of the same missing computation

1. **`ForegroundLayoutDrawable` (type 513)** — draws a rect from its parent
   `LayoutComponent` (409) box. Sizes are stored; positions are computed.
2. **`TransformConstraint` (83)** — positions an object at
   `target.world * translate(bounds.left + w*originX, bounds.top + h*originY)`,
   blended by strength. (rive-cpp: `src/constraints/transform_constraint.cpp`.)
3. **Text clip rects** — rive clips a text run to its layout box; the rect is
   computed, not stored.

## Measured evidence

All numbers are reference-vs-ours on frame 0, same file, same artboard.

### Circles (data_viz_demo, artboard object 2066, 260x190)

Six white circles. Our transform `(1.0, 0)` at `tx` 156.29, 212.57, …; reference is
the same `tx` and `ty = 113.1582` where ours is `56.5`. **x already matches; only y
is wrong** (delta `+56.66`).

### LineBars (same file, artboard 1166, 260x190)

Bars: reference `(10, 172), (50, 172), (90, 172) …` (step 40); ours
`(30, 54), (69, 54), (109, 54) …`. A constant `(+20, −118)` offset, not a per-child
layout difference.

### TransformConstraint, worked example

Shape **2068** (Ellipse 3x3, Fill 2516 = `0x80ffffff`) owns
`TransformConstraint 2071`: `targetId 326`, `originX 1.0`, `originY 0.5`, strength
default 1.

- `targetId 326` resolves through the per-artboard slot map to **LayoutComponent
  2419**, size **25 x 110**, style 327.
- rive's offset is `(w*originX, h*originY) = (25, 55)`.
- The reference's constrained position is `(156.2857, 113.1582)`, so the target's
  world must be **`(131.29, 58.16)`**.
- We compute the target at **`(101.0, 0.5)`** — off by **`(30.29, 57.66)`**.

So the constraint math and the id resolution are both fine; the *target's layout
position* is wrong. That delta is the quantity to explain.

### The chain around that target

    2419  LayoutComponent  25 x 110      (style 327: alignment 7, flexDirection 0)
    2418  LayoutComponent 144 x 117      (style: paddingLeft = 100, alignmentType 7)
    2417  LayoutComponent 257 x 187      (style: flexDirection = 0, alignmentType 4)
    2415  LayoutComponent  21 x 124.281
    2066  Artboard        260 x 190

Note the child is wider than its parent at 2417/2415 (257 inside 21). Either
overflow is allowed with computed growth, or the parent links deserve a second look —
worth checking before assuming a plain flexbox.

### Scaling

data_viz Main: reference draw transforms carry scale **0.9841**, ours **1.0**. That is
a layout *scale* (width/height units + scale type), separate from translation.

## What exists in the decoder today

- `layoutOffsetOf(r, idx)` — handles **absolute** children only (positionType 597 == 2)
  with margins; returns identity otherwise. This is the function to extend.
- `layoutSizeOf(r, idx)` — stored width/height (keys 7, 8) with unit handling.
- `effectiveWorld` / `effectiveWorldRaw` — compose ancestor `Node` transforms; a
  `LayoutComponent` parent applies `layoutOffsetOf(child)`.
- `artboardIntrinsicSize` — content bounds + padding for intrinsically sized artboards.

## Property keys (schema names in `rive/index.kz`)

| key | name |
|---|---|
| 7 / 8 | LayoutComponent.width / height |
| 196 | LayoutComponent.clip |
| 494 | LayoutComponent.styleId |
| 597 | position type (2 = absolute) |
| 599 | LayoutComponentStyle.flexDirectionValue |
| 498 / 499 | gapHorizontal / gapVertical |
| 512–515 | paddingLeft / Right / Top / Bottom |
| 516–519 | marginLeft / Right / Top / Bottom |
| 621–624 | margin units |
| 607 / 608 | widthUnitsValue / heightUnitsValue (3 = fill parent) |
| — | layoutAlignmentType, layoutWidthScaleType / HeightScaleType |
| 173 / 372 / 373 / 172 | TransformConstraint targetId / originX / originY / strength |

Object types: 1 Artboard, 3 Shape, 18 SolidColor, 20 Fill, 24 Stroke, 409
LayoutComponent, 513 ForegroundLayoutDrawable, 83 TransformConstraint, 42
ClippingShape, 559 ArtboardComponentList.

## Ruled out (measured, do not repeat)

- **Constant offset patching** — the offsets differ per consumer (`+20,−118` on
  LineBars; `0,+56.66` on Circles; `30.29,57.66` on the constraint target).
- **Artboard `Node.x/y`** — chart artboards carry `Node.x = −780` and per-artboard
  `Node.y` (207, 2224, −29, 408). Applying it moves things by `−780/+408`, not by the
  observed deltas.
- **A single linear stacker over `LayoutComponent` children** — three positioning
  regimes coexist in one artboard: explicit `Node.x` shapes, bone-attached content
  (`RootBone` x −108.75…88.75), and nested layout components.
- **Constraint target-id hypotheses** — `findBySlot(targetId)` gives `(101, 0.5)`;
  treating `targetId` as an object index gives `(268.6, 493.2)`. Neither is
  `(131.29, 58.16)`; the slot mapping is the correct one and the error is positional.

## Acceptance tests (falsifiers)

Run from the repo root:

    python3 oracle/authored_parity.py --all-artboards rive-cpp/tests/unit_tests/assets/data_viz_demo.riv

1. **Circles**: white-circle draws land at `ty = 113.1582` with `tx` unchanged
   (156.2857, 212.5714, …); the artboard moves from `draw-order` to op-identical or
   bbox-equal.
2. **LineBars**: bars at `y = 172`, `x` from 10 step 40.
3. **Transform target 2419**: world `(131.29, 58.16) ± 0.5`.
4. **No regressions**: `joystick_databound_keyframe_test.riv` stays `op-identical`;
   `component_list_1.riv --golden` stays `op-identical`; gate suite stays
   **32 PASS / 1 KNOWN / 0 FAIL**.
5. No artboard-specific constants, no new environment variables in the facade, no
   changes to the op-stream encoding.

## Deliverable

Either (a) a design for the layout pass naming the exact Yoga subset required
(flex direction/wrap, justify/align, padding/gap/margins, sizing units, absolute,
scale types) plus a patch sketch against `layoutOffsetOf`/`effectiveWorld`, or (b) a
demonstration that the positions are encoded differently in the `.riv` — with the
numbers to prove it. A refutation with evidence is as useful as a patch.
