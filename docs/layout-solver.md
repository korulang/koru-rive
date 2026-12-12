# Layout solver — design (evidence-scoped)

Status: DESIGN ONLY — implementation assigned to t4f after its
list-binding leg. Evidence base: `oracle/FINDING_layout_census.md`
(601 .riv files, prop-key tally, commit 64a0193).

## Why this exists

Three named divergences share one root: we never solve layout, we
approximate it.

- **Class 2** (per-item rects): `ForegroundLayoutDrawable` and
  LC-child paints need each child's *computed* rect; today every
  LC-fill paints the LC's whole box (`emitArtboardPaints` layout-box
  pass, `rive/index.kz` ~4984).
- **Class 1** (instance sizing): `NestedArtboard` instances need
  intrinsic sizing (fit/fill) resolved through the same layout pass.
- **FLD bounds**: `paintedWorldBounds` = parent LC's computed outline
  (rive-cpp `foreground_layout_drawable.cpp:95`).

## Coverage justification (census, 601 files)

| feature | files | tier |
|---|---:|---|
| flexDirection (598) | 104 | P0 |
| layoutAlignmentType (632) | 67 | P0 |
| gapH/V (498/499) | 57/62 | P0 |
| padding (512-515) | 56-59 | P0 |
| flexWrap (604) | 32 | P1 |
| positionType absolute (597) | 31 | P1 |
| position offsets (516-519) | 11-23 | P1 |
| margins (508-511) | 5-11 | P2 |
| NodeStyle fixed w/h (1066/7) | 5/7 | P2 |
| direction RTL (599) | 6 | defer |
| basisUnits (705) | 5 | defer |
| flexBasis (523) | 1 | defer |
| aspectRatio (546) | 1 | defer |
| min/max sizing (500-503) | ~0 | defer |
| borders (504-507) | ~0 | defer |
| justifyItems (1045) | ~0 | defer |
| overflow (605) | ~0 | defer |
| GridTrack/Item/Participant | 14/7/21 | P3 (real, minority) |

P0+P1 ≈ 95% of authored usage. Everything below P1 is evidence-deferred.

## Object model (what the solver reads)

- `LayoutComponent` (409): `width`(7), `height`(8),
  `fractionalWidth/Height`(706/707), `clip`(196), `styleId`(494).
- `LayoutComponentStyle` (420): flexDirection 598, flexWrap 604,
  gapH/V 498/499, padding 512-515, margin 508-511, position 516-519 +
  units 621+, positionType 597, layoutAlignmentType 632, corner radii
  640-643, width/height units 607/608.
- `LayoutNodeStyle` (1057): per-child width 1066/height 1067,
  fractionalWidth/Height 1057/1058, min/max + units.
- `LayoutSizingStyle` (1056): min/max w/h 500-503 + units 627-629.
- `ForegroundLayoutDrawable` (513): marker node; paint = own
  m_ShapePaints (empty in corpus — see FINDING_dv_enumeration).
- `NestedArtboard*` (92/451/452): instance sizing via
  `NestedArtboardLeaf.fit`(538), `fitToLayoutParent`(1098),
  `NestedArtboardLayout.instanceWidth/Height*`(663-668).

## Solver phases

### Phase A — measure (bottom-up)

For each layout item compute its *intrinsic* size:

- Shape/Text/FLD leaf: geometry bounds (path bbox, text advance,
  image pixel size) — most already have bbox code.
- NestedArtboard: the target artboard's intrinsic size
  (`artboardIntrinsicSize` exists) scaled by fit mode:
  `fit`(538) contain/cover/none/fill semantics, `fitToLayoutParent`
  (1098), fractionalWidth/Height weights.
- LC child: its own authored w/h (7/8) unless style units say
  fill/hug → defer to parent distribution.

Output: per-node `{minW, minH, maxW, maxH, basisW, basisH, fracW, fracH}`.

### Phase B — flex line breaking (wrap, P1)

Main axis = direction 598 (row/column; RTL 599 deferred). Collect
items' outer sizes (basis + gap). If wrap 604 == noWrap: one line.
Else greedy-fill lines at container main size; wrapReverse flips order.

### Phase C — main-axis distribution

Per line, distribute free space:

1. Fixed/basis items take their size.
2. `fractionalWidth/Height` (fill) items split remaining space
   proportionally — this is the dominant sizing mode in corpus files
   (component lists, dashboards).
3. hug items take measured intrinsic size.
4. min/max clamps (1056/1057) applied last — deferred props still
   honored when present (cheap clamps, not a feature).

### Phase D — cross-axis alignment + spacing

- `layoutAlignmentType` (632): align items within line cross axis
  (start/center/end/stretch — stretch resizes cross size).
- gapH/V (498/499) between items; padding (512-515) insets the
  content box; margin (512-515→508-511) outsets items.
- `justifyItems`/justifyContent deferred (unused).

### Phase E — absolute items (P1)

`positionType`(597)==absolute: skip flex flow; position from
position offsets (516-519) + units against the padding box.

### Phase F — grid (P3)

GridTrack(1058)/GridItemPlacement(1068)/LayoutParticipant(1066):
track sizing + placement. Minority (14-21 files) — implement after
flex core is green; can reuse Phase A measures.

## Output contract

The solver produces, per layout item, a **computed rect**
`{x, y, w, h}` in the parent's content space plus the world transform
chain already handled by `effectiveWorldRaw`. Consumers:

1. `emitArtboardPaints` layout-box pass — replace whole-box paint
   with per-item rect (class-2 fix).
2. `ForegroundLayoutDrawable` emission — item rect + own paints.
3. `NestedArtboard*` expansion — instance rect from Phase A/C sizing
   (class-1 fix); `artboardId` target subtree drawn into it.
4. Text/layout-bound content — text measures feed Phase A.

Solver runs once per `collectOps` frame evaluation (values may be
keyframed/bound — re-solve when inputs change; P0 ignores animation
of layout props, which census shows is rare).

## Deferred (evidence: ~0-6 files each)

flexBasis, aspectRatioAxis, min/max sizing (beyond cheap clamps),
borders-as-layout, justifyItems, overflow, direction RTL,
basisUnits, grid (P3 — real but minority).

## Non-goals

- No constraint solving (IK/scroll constraints are separate classes).
- No text shaping inside the solver — text measure is an input.
- No animated-layout interpolation — static solve per frame.

## Risks

- **Units**: position/padding/margin/border have `*UnitsValue`
  siblings (points/percent/flex) — percent resolves against parent
  box; must read units, not just values.
- **styleId indirection**: LC→style is by id (494), NodeStyle by
  child — resolution tables needed (same id→index machinery as
  artboardId).
- **Nested layout**: LCs inside LCs — solver must recurse bottom-up;
  depth bounded by file nesting (~3 observed).
- **Intrinsic text measure**: requires font metrics — the
  FontAsset/FileAssetContents path exists (emptybind proved bytes
  decode); glyph advance may need the canvas text measure or a
  cached approximation. Flag: measure can start as bbox-of-runs.

## Evidence update — scored-gate mapping (t13j arc, koru-rive-cons-fix)

Three scored gates pin this engine; all three were fresh-verified
post-flip (scoreboard @ survey commit 7745d61):

| gate | dist | mechanism needed | layout inputs |
|---|---:|---|---|
| image_fit_alignment_3 | 0.5293 | flexWrap(604) line-break + per-item rects + Image.fit compose | STATIC — 'Timeline 1' is an empty animation |
| image_fit_alignment_updated_test | 0.5554 | same machinery | ANIMATED — kf props 7/8 on 6 objects |
| transition_artboard_condition_test | 0.6410 | nested-AB instance scale-to-fit (452 scaleTypes 667/668) + runtime instance width feeding child-SM abc conditions | ANIMATED — container w 100→21.55 drives the compared width |

Corpus census of holders: ~10x 409+420+100 cells in image_fit_3
(one of each ImageFit 0-7), 3x 409 cells in updated_test, nested
452 inside animated 409 chain in transition_artboard_condition.

### Corrections to the design above

1. **"static solve per frame" non-goal is falsified.** Two of three
   gates keyframe LayoutComponent width/height (props 7/8) — the
   solve inputs must accept runtime-evaluated values (the kfExpr
   machinery already used for bones/constraints/trim). Emit the
   layout solve as runtime expressions where inputs are keyed;
   compile-time constants remain valid for static inputs.
2. **New consumer family: Image.fit(974) + alignmentX/Y(975/976).**
   Not in the original consumer list. Semantics ported from
   rive-cpp `image.cpp updateImageScale` (~370-490):
   fitScale per mode — contain=min(s), cover=max(s), fitWidth=w/imgW,
   fitHeight=h/imgH, none=1, scaleDown=min(s,1), fill/resize=
   non-uniform (w/imgW, h/imgH). Alignment offset =
   `-bounds*scale + remainder*align` where bounds=-img*origin,
   align=(alignmentX+1)/2. Composed as `M = T(offset)*UserLocal*
   S(fitScale)`; legacy files (pre-7.2, `m_layoutScaleSeparate`=0)
   overwrite scaleX/scaleY instead — flag per-file.
3. **New edge: layout→SM feedback.** abc conditions (496/497,
   already extracted+evaluated correctly) read
   `artboard->layoutWidth()/layoutHeight()` = the SOLVED size, so
   child-SM condition eval consumes runtime layout output. This is
   what pins transition_artboard_condition: ours feeds the child SM
   static file props (608x391) where ref feeds the instance-scaled
   width (<300 at all ticks → 'red' state; ours → 'green').
4. **Nested-artboard render gap confirmed in code:** the 92/451/452
   path (index.kz ~3146-3217) draws child content at FILE size with
   only an alignment-hack origin (~3181-3210); `instanceWidth/
   HeightScaleType` (667/668), `NestedArtboardLeaf.fit`(538) and
   `fitToLayoutParent`(1098) are never read. Ref composes a scale
   into the instance rect.
5. **Leg-1 measured correction — the oracle ignores Image.fit for
   non-participants.** Pixel forensics on image_fit_alignment_3
   (all 10 cells, every fit value 0-7) prove the oracle
   (rive_canvas 2.37.0 wasm) stretches every control-sized image to
   its parent border-box — non-uniform resize semantics, zero
   alignment offset, Node.x/y still composes. No uniform fit box +
   offset reproduces the pixels (cover/contain would bleed or
   inset); only sx=boxW/imgW, sy=boxH/imgH does. `imageFitLocalMat`'s
   `controlSized` branch encodes this; the participant path keeps
   the rive-cpp fit semantics (no corpus fixture exercises it —
   zero type-1066 objects in all 161 scored rivs).
6. **Leg-1 measured correction — flex items are LayoutNodeProviders
   only.** `LayoutNodeProvider::from` (layout_node_provider.cpp)
   admits LayoutComponent(409), NestedArtboardLayout(452) and
   ArtboardComponentList(559) directly; Shape(3)/Image(100)/Text(134)
   participate ONLY through a LayoutParticipant(1066) child, and
   plain NestedArtboard mounts (92/451) never join layout. The first
   `isFlexItemSpike` whitelist counted every drawable type, which
   squeezed cl2's Item-artboard card 409 into a 25px flex slice
   (0.0 → 0.457); restricting to providers restored byte-identical
   frames. ArtboardBase : LayoutComponent — type-1 parents are
   containers natively.
7. **Leg-1 measured correction — controlSize does not reach type-1
   artboard parents in the oracle.** image_listener_targets' six
   artboard-child images (style-bearing artboard, no 1066
   participants, no fit props) render at Node size in ref (0.0697
   baseline); stretching them to the 600×100 box scored 0.347. The
   controlSized branch is gated to `parent.type_key == 409` —
   consistent with `LayoutComponent::propagateSizeToChildren`
   running on 409 containers but not propagating through the
   artboard boundary in rive_canvas 2.37.0.
8. **L3 measured correction — layout space ≠ content-local space.**
   Flex/layout rects (flexWorldRect/layoutWorldRect/layoutOriginSpike)
   are measured from the layout box's top-left; `baseMat` maps
   content-local (frame-origin) space. Every composition site must
   subtract `artboardOriginOffsetSpike` = (layoutW·originX,
   layoutH·originY) — layout dims, not authored, so mounted artboards
   shift by their mounted box. Missing this painted every flex/bg
   rect offset by the origin (artboard_width_test: parent LC bg
   landed bottom-right, 192k black px vs ref's full-frame gray).
   With the offset applied the fixture is byte-near-perfect
   (107 diff px, dist 0.00002).
9. **L3 — 452 mounts join flex as first-class items.** The mount
   branch resolves its box via flexWorldRect (isFlexItemSpike already
   whitelists 452; flexChildRect reads instance overrides 667/668
   scale types + 663/664 declared size with 665/666 units, falling
   back to the child artboard's authored w/h), composes
   instWm = T(flexPos − parentOriginOffset) and the child frame
   origin from the LAYOUT w/h (artboard.cpp:3347
   layoutWidth()·originX), and paints the child artboard's own bg at
   the layout box. Content stays authored-scale — layout size never
   rescales child content.
10. **L3 side-effect — clfp_item family 0.3729 → 0.0470.** The
    Item-artboard gates (clfp_item/clfp_hover/kn_clfp_item/
    kn_sm_input) improved ~8× from the same layout-space corrections;
    verified by pre/post A/B (stash → rescore → pop), zero regressions
    across all suspects. Pre-existing issues surfaced but unchanged:
    state_machine_triggers compile OOM, clip_abc_* hole→0.8 flip,
    dsm 0.1533 — all identical on HEAD.

### Leg plan (bounded, merge-readiness per leg)

- **Leg 1 — image_fit_alignment_3 (static slice).** flexWrap line
  breaking in the existing flexChildRect slice + layout-positioned
  draw rects for LC children (Image + shapes) + Image.fit/alignment
  compose. Compile-time solve suffices (empty animation). Target:
  0.5293 → ~0.
- **Leg 2 — image_fit_alignment_updated_test (runtime inputs).**
  Same machinery with kfExpr-evaluated layout inputs (w/h/pos props
  7/8/13/14 keyed). Introduces the runtime-solve emission path all
  later legs reuse. Target: 0.5554 → ~0.
- **Leg 3 — transition_artboard_condition_test.** Nested-AB
  instance scale-to-fit render + runtime instance width/height
  feeding `{s}_abw/abh` in child-SM abc eval. Target: 0.6410 → ~0.
  STATUS: static half landed (mount flex box + 667/668 sizing +
  child bg at layout box; artboard_width_test 0.467→0.0000). Residual
  0.5928 = runtime piece: the container's ANIMATED w/h must feed
  mountedLayoutSizeSpike per-frame (currently compile-time static),
  which is also leg-2's runtime-solve path for image_fit_updated.
- **Leg 4 — sweep.** Regression pass over remaining 409/420/452/100
  holders; grid (P3) stays deferred per census.

Risks added: layout→SM dependency ordering (abc eval must run after
layout solve within a frame); `m_layoutScaleSeparate` resolved —
it is FILE VERSION ≥7.2 (image.cpp:155, importStack major/minor),
not a serialized prop; our `Decoded` currently discards the header
version (decode() reads the varu64s at rive_core.zig:1207-1210 but
keeps only objects+artboards) — plumb major/minor through for leg 2;
flexWrap interacts with alignment(632) packing — wrap lines align
independently on cross axis.
### Leg 4 — runtime layout-solve (landed bd23831)

One engine serves legs 2+3: emitted `__lrect_<idx>` (flexWorldRect
port), `__lrectL_<idx>` (layoutWorldRect port), `__las_<ab>`,
`__flex_<container>`, `__lwm_<n>` (image-fit matrices),
`__lmount_<idx>` + `__lval`/`__lprop` slot exprs — all evaluated
per-frame against `s.sm_anim_mask`, so kfExpr-tracked layout inputs
(width/height 7/8, style decls, instance 663/664, artboard 7/8)
resolve at the current SM pose instead of the compile-time bake.

- **Mark/ensure:** `lrtNeeded` walks ancestors requiring any
  runtime-evaluated prop on the chain (type-409 containers or
  kf-tracked decls); `lrtEnsure` propagates each variant bit
  (1=`__lrect_`, 2=`__lrectL_`) up through 409 parents
  unconditionally — an early-return-on-set bug stranded parent
  `__lrect_` refs (`__lrect_5` undeclared on tac).
- **Consumers:** participant/controlSized images get `.lwm`
  matrices; LC bgs under 409/1 parents get `.lwm`; 452 mounts get
  runtime `originRt` (`__lmount_`) replacing the static origin +
  instance chain inside `__dmat_`; abc `{s}_abw/abh` and root
  `__sm_abw/abh` read `__lval` slots when `lrtHas` marks them.
- **Wrap containers are rejected** (`lrtStyleWraps` on any 409/1
  ancestor → static path) — the port is packed-only, matching
  flexChildRect's wrapV==1 branch being compile-time-only for now.
- **Coarse-advance gap (manifest, not engine):** the gate exe's
  single `advance(dt=tick/30)` fires SM transitions and resets
  `state_time` to 0 in the same step, so layout kfs eval at t=0 and
  the mount rect degenerates (tac rendered blank, dist 0.672).
  `advances=10` in the manifest makes ours pump the same 10×1/30
  substeps ref does — precedent: `reverse_state_freeze`. Result:
  tac 0.6410→0.0255 (frame_diff/ink_mass/bbox all 0.0),
  image_fit_alignment_updated 0.5554→0.0038.
- **Version gate:** `Decoded.ver_major/minor` plumbed for
  `layoutScaleSeparate` (file ≥7.2) — updated_test's Image.fit
  semantics differ by file version.
