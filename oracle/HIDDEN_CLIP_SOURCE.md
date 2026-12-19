# Named mechanism: hidden-clip-source divergence

**Status: measured, unfixed. Evidence class: V (verified against reference runtime).**

## The mechanism

Rive clip-test fixtures (`clip_tests.riv` artboards `Empty-Shape` and
`One-Clipping-Shape-Visible-One-Hidden`) construct clipping shapes whose Fill
carries `ShapePaint.isVisible = false` by design — the clipper is an invisible
clipping region, never painted. The only painted geometry (the clipped
rectangle) is clipped by that hidden source. The reference runtime renders
these frames fully blank at every tick — confirmed two independent ways:

- `depdump` (native rive-cpp): `renderOpacity=0 childOpacity=0` on the nodes,
  frame 0 of `Empty-Shape`.
- `render_browser.mjs` rive_canvas 2.37.0: alphaMax=0 at tick=1 AND tick=30
  for both artboards (not animation-gating; content never appears).

**Ours paints ink where the reference is blank.** Hidden-clip-source semantics
— a clip source whose paint is invisible, or the resulting fully-clipped-away
geometry — is not honored koru-side; we render the rectangle (and possibly the
clipper) regardless.

## Measured dists (blank-aware scoring, t10f)

| gate | dist | ref_ink | our_ink | frame_diff_frac |
|---|---|---|---|---|
| clip_empty | 0.71372 | 0 | 143360 | 0.56857 |
| clip_ocvh | 0.61809 | 0 | 23180 | (row) |

The dists are bounded above by the spurious-ink coverage of the frame — they
measure "how much we paint that should not exist," not clipping correctness.
Once ours goes blank-correct both rows should score ~0 (blank-vs-blank parity,
dist_terms-proven: two blank frames diff to exactly 0.0).

## Census fingerprints

- `Empty-Shape` artboard: obj2 Shape 'Ellipse-clipper' (Fill obj9
  `k41 ShapePaint.isVisible = false`), obj5 Shape 'Rectangle-clipped',
  obj8 ClippingShape `k92 sourceId = 1` (the clipper).
- `One-Clipping-Shape-Visible-One-Hidden`: TWO clippers ('Ellipse-clipper-1/2',
  fills obj31/32 both `isVisible = false`), 'Rectangle-clipped' obj26 clipped
  by BOTH (`k92 sourceId = 4` and `= 1`). The test's semantic question: does a
  hidden clip source still clip? Reference answer, empirically: the frame is
  blank, so either the clip applies fully or the intersection is empty —
  either way nothing survives.

## What a fix looks like

When a clipping shape's source paint is invisible (or the clip region is
otherwise degenerate), the clipped geometry must not survive to raster. The
koru-side clip path presumably treats the clip as not-applying and passes the
rectangle through untouched. The fix belongs in the clip-application layer of
the bake/runtime, not in scoring. Verify by re-running these two rows: target
dist ~0.0 with `our_ink` collapsing to ~0, `blank_ref` staying true.

## Scoring-infrastructure note (t10f, same leg)

These rows previously scored dist=1.0 as oracle-refusal artifacts — the harness
refused blank references before writing them. Blank-aware scoring now:
render_browser writes the blank frame before exiting 3; scoreboard accepts
exit-3-with-png as a legitimate blank reference, marks rows `blank_ref: true`,
and `dist_terms` (already blank-safe) measures parity or spurious-ink
divergence honestly. Control row clv unaffected (dist 0.0, blank_ref false).
