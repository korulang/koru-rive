# hunter_x parity — measured state (2026-12-01)

## Where the numbers come from

```
koruc build opsdump_hx.k -O ReleaseFast -o /tmp/krv-odx
/tmp/krv-odx 2> /tmp/ours.txt > /dev/null          # our ab26 frame-0 ops
sed -n '2,12535p' /tmp/ref_ab26.txt > /tmp/ref_f0.txt   # ref frame 0
python3 /tmp/opcmp.py /tmp/ours.txt /tmp/ref_ab26.txt
```
`/tmp/ref_ab26.txt` = `sed -n '13,40000p' oracle/corpus_ops/hunter_x_demo.txt`
(the `=== ab 26 static ===` section; frame boundaries are where the 3387x1905.1875
artboard clip repeats, at relative lines 4, 13, 12537, 12546 ...).

## The gap

| | ours | reference |
|---|---|---|
| ops | 7,453 | 12,533 |
| draws (k=8) | 319 | 551 |
| distinct paint slots drawn | 145 | 206 |
| paints missing | 61 | — |
| paints extra | 0 | — |

Missing slots start `2, 6, 11, 16, 17, 28, 33, 44, 49, 55, 79, 86 ...` up to 443,
**interleaved** with slots we do draw (`12, 21, 30, 41, 46, 53, ...`): between
every two paints we emit there are one or two we do not.

That pattern says: we emit roughly one paint per shape, where rive's
`Shape::draw` iterates `m_ShapePaints` and draws every paint that passes
`shouldDraw()` (rive-cpp/src/shapes/shape.cpp:159-183).

## Ruled out this round

- **Not a missing subtree.** Nested mounts do expand (`RIVE_TRACE_NEST=1`
  gives 41 hits); the missing slots span the whole early scene.
- **Not the path builder's zero-length line dedup.** rive-cpp emits
  `rawPath.line(out)` unconditionally (path.cpp:411, 423), but the recorder
  that produced `oracle/corpus_ops` drops zero-length lines. Removing our dedup
  made things worse in both places it exists (27 → 29 and → 35 divergent
  blocks, +43 ops). Reverted.

## Next step

Find the shape paint loop in `rive/index.kz`'s shape branch (search for the
`c.type_key == 24` / `const isStroke` sites; the ab26 shape emit is around
line 13450-13560), and compare its filtering with rive's `m_ShapePaints`
iteration. Prime suspect: something takes the first matching paint per
style rather than iterating all paints of the shape.

Success test: distinct drawn paint slots 145 -> 206 and draws 319 -> 551, with
no extras (we currently emit zero extras, so any new slot must be one from the
missing list).

## Also uncommitted / needs review

- `~/src/oshun/canvas/index.macos.kz` — path-atlas exhaustion no longer panics
  mid-frame; the clip is skipped instead. Workaround, not a fix (correct fix is
  deduplicating identical viewport-sized masks).
- `rive/index.kz` — the hunter_x perf work (childrenOf walkers, artboard-id and
  clip-shape indexes). Ops unchanged, verified.
- `render_hx_fit.k` — renders at artboard native size (3387x1905). The shipped
  `render_hx.k` draws that artboard 1:1 into a 500x500 surface, which is why a
  "black box" was reported; that driver, not the renderer, was at fault.

## ROOT CAUSE FOUND (round 7): 201 opacity culls

`RIVE_TRACE_SKIP=1` on frame 0:

```
  3 why=no_paint
201 why=opacity
```

201 drawables are culled by `slabRenderOpacity(r, abIdx, si) <= 0`, across
**60 distinct objects**, all in the object-index region **5178-5199** (a nested
artboard's contents — high indices, one block). Their colours are opaque and
visible (`ffafff00`, `ffafff00`, ...). 60 objects ≈ the 61 missing paint slots.

So the missing draws are not an emission bug: those drawables reach the shape
branch and are discarded because the instance slab reports render opacity 0
for that region.

Next: check what `shadowFillCurrent` / the dependency-ordered fill writes into
`ObjState.render_opacity` for objects 5178-5199 when the enclosing artboard is
expanded (abIdx 26, nested mount). `ObjState.render_opacity` defaults to 1, so
a 0 means either the fill computed it as 0 (broken ancestor chain / host
opacity) or these cells belong to a different instance's slab than the one
being filled. `slabRenderOpacity` is the read; `shadowFillInstance` the write.

## Round 8: the zero-opacity chain

Traced `slabRenderOpacity` for the culled region (ab 4756 `FUI_nested`, obj 5199):

```
obj=5199 own=1 parent=5183 childOp=0.1 hostOp=0.1
   anc0 obj=5183 tk=2 own=0 render=0  child=0  flags=1   <-- the zero
   anc1 obj=5161 tk=2 own=1 render=0.1 child=0.1
   anc2 obj=5013 tk=2 own=1 render=0.1 child=0.1
```

So the whole subtree dies because **Node 5183 resolves to opacity 0**, while rive
draws its children. Its ancestors are all 0.1, so the cull is not a host-opacity
problem.

`shadowOpacityValue` (which the fill uses) is:

```zig
if (frame >= 0 and hasKeyframed(r, o.slot, 18)) return keyframedValue(r, o, 18, frame);
if (boundStaticProp(r, idx, 18, frame)) |bv| return bv;
return propF(o.props, 18, 1);
```

Candidates, in order of likelihood:
1. `hasKeyframed(slot, 18)` is true but the active animation holds no evaluated
   key at frame 0, and `keyframedValue` returns 0 (the documented trap in this
   file). Check with RIVE_TRACE_KF for slot 5183.
2. The authored prop 18 on 5183 really is 0 and rive does not apply a Node's
   opacity to its children in this nesting.
3. prop 18 is the wrong key for this component type when authored by this
   exporter.

Next: run with `RIVE_TRACE_KF=1` and look at slot 5183, and print
`propByKey(o.props, 18)` to see whether the value is authored or keyframed.

## CORRECTION (round 9): the 551-draw "reference frame" was wrong

`/tmp/ref_f0.txt` was sliced at the artboard-clip repeat, but that marker also
occurs for a nested artboard of the same size, so the slice spans MORE than one
frame. The oracle's own summary gives the true numbers for this fixture:

```
reference draws 316, ours draws 319
```

So our original 319 was +3, not -232, and the 201 `why=opacity` culls were
**correct** — those objects are meant to be invisible.

I tried switching `shadowOpacityValue` to `hasKeyframedScoped`, which un-culled
them: draws went 319 -> 514 against a reference of 316. That is a 198-draw
REGRESSION, caught by `oracle/authored_parity.py` (and only by it — the op-hash
gate would not have flagged it because it compares us to ourselves).

Reverted. Verified: draws back to 319, `fingerprint.sh check` IDENTICAL to the
reference again.

**Lesson for the next round:** bound the reference frame using the oracle's own
per-fixture draw count (316), not by pattern-matching an op I guessed was a
frame boundary. The remaining gap for hunter_x is 3 draws, not 232.

## Round 11: the 3 extra draws are one paint emitted too often

Correct reference = `oracle/dump <file> 6 0.0333333`, take the
`--- frame 0 t=0.0333 ---` block (316 drawPath lines, matching the oracle).

Multiset diff of draws `(style, colour, thick)`:

```
extra :  ('1','00000000',0.0) x3      <- the entire count delta
missing: ('1','02afff00',0.0) x1
ours: ('1','ffafff00',0.0)   ref: ('1','02afff00',0.0)     <- opacity multiplier
ours: ('0','1afaffee',7.6)   ref: ('0','1afffffe',7.98)    <- keyed stroke width + colour
```

Three of the four transparent fills carry **slot 2516**; per-slot counts show
2516, 2474, 2432, 2389 each drawn **7 times**. Those are the highest slot
numbers in the file. Likely: a nested/instanced subtree is expanded 7 times
where the reference draws it fewer, so one paint is emitted repeatedly.

Next: count expansions of the mount that owns slots 2389-2516 and compare with
the reference's draw count for those paints. `RIVE_TRACE_NEST=1` prints each
expansion; the guard chain that can duplicate is in `emitNestedMountOps`
(`g_abDepth`, cycle guard, `for (g_instPathStack[0..g_instPathLen])`).

Two value bugs to fix after the count is right:
- opacity multiplier: we apply 1.0 where ref gives alpha 0x02 on afff00;
- keyed stroke width 47: we evaluate 7.6, ref 7.98 (and the RGB differs:
  faffee vs fffffe), i.e. the keyframe colour/width blend is slightly off.

## Round 12 (resolved): 319 → 316 + both value bugs root-caused

The count delta and both value mismatches are all keyframe-evaluation bugs,
not geometry/emission bugs. All three are now fixed; gate green.

### 1. The 3 extra alpha-0 fills — gradient's own opacity is keyframed to 0

The "+3" is **not** a mount-expansion dup and **not** the `hasGradChild` guard
being too broad. The 3 extra draws are the "shadow" gradient fills of the
nested **Animation** artboard (artboard index 6), shapes 53/74/96/116. Each of
those shapes has two gradient Fills: an opacity-0.8 gradient and an opacity-1.0
gradient (+Feather). rive's `ShapePaint::shouldDraw()` = `isVisible() &&
mutator->isVisible()`, and a gradient mutator is invisible when
`gradient.opacity() * renderOpacity()` zeroes every stop. The SM keyframes the
shadow gradient's **opacity prop 46 to 0.0** at frame 0, so rive drops those
fills. Our guard only checked "has a gradient child", so we drew them anyway.

Fix (shape-draw site, `rive/index.kz` ~13542): instead of `hasGradChild`,
evaluate each gradient child's opacity via `propFAnim(r, gg, 46, 1, frame)` and
skip when every gradient is fully transparent. Count 319 → 316.

(The other 4 `hasGradChild` sites are background/text/FLD paths and did not emit
the extras; left alone.)

### 2. Opacity multiplier ff→02 — a valueless, frameless keyframe was dropped

The `02afff00` fill is the Tittle text (obj 9888). Its opacity track has TWO
KeyFrameDoubles: frame 0 (value defaults to 0.0, no prop67/70, only
interpolationType=1) and frame 240 (value 1.0). rive-cpp `m_Frame`/`m_Value`
default to 0, so the first one is a real keyframe at (0, 0.0). Our
`keyframedValueT`/`hasKeyframed` "only skip entries carrying no frame at all"
filter dropped it, leaving the single (240, 1.0) keyframe → opacity pinned to
1.0 (alpha ff) instead of interpolating from 0 (alpha 02 at t=1/30).

Fix: only drop a keyframe when it has **no frame AND no value AND no
interpolationType(68)**. Two sites (hasKeyframed ~5355, keyframedValueT ~5568).

### 3. Keyed stroke width/colour 7.6→7.98, faffee→fffffe — CubicEase dropped

The FUI_nested stroke's width (prop 47) and colour (prop 37) are keyframed with
a **CubicEaseInterpolator** (type 28, interpolatorId 553). Two bugs:
- `kfCubicValueAt` gated on `type_key == 138` (CubicValueInterpolator) only, so
  CubicEase returned null → linear fallback (7.6, faffee).
- `keyframedColorAmbient` lerped channels linearly, never applying the cubic
  ease factor.

Fix: accept type 28 in `kfCubicValueAt` and use the CubicEase 0→1-bezier formula
(`from + (to-from)*cubicBezierAt(t, y1, y2)`); add `kfEaseFactor` and apply it to
the per-channel colour lerp (rive `keyframe_color.cpp` applies
`interpolator->transform(f)` to the lerp factor).

### Remaining (known, pre-existing): 1-frame nested-animation clock skew

After the above, the multiset is down to the 12 FUI_nested strokes only:
ours `1affffff@8.0 / 4dffffff@8.0 / ffffffff@8.0` vs ref
`1afffffe@7.98 / 4dfffffe@7.98 / fffffffe@7.98`. The cubic ease now fires, but
our nested clock evaluates the FUI_nested "Timeline 1" at **2 file frames**
(u=1/15 → 7.990) where rive-cpp's draw is at **3 file frames** (u=0.1 →
7.977). This is a 1-frame skew in the nested-animation timebase (rive dump does
`sm->advanceAndApply(dt)` + `inst->advance(dt)`, and quantize/work-area interact
with the nested-SM chain), independent of the interpolation bugs above. It was
masked before (linear 7.6 vs cubic 7.98) and needs its own round.
