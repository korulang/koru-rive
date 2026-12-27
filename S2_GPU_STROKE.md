# S2 GPU stroke-expand — implementation contract (drafted 2026-12-26)

## Chosen mechanism: vertex-shader expansion (NOT compute kernel)

Compute-kernel + atomic-append was the first design, killed by two facts:
1. `submit(cb)` waitUntilCompleted per stroke = ~10-20us stall x42 strokes.
2. drawPrimitives needs vertexCount on CPU; atomic count is GPU-side.

Vertex amplification solves both: `vertexCount` is DETERMINISTIC
(E*15 + C*9 padded slots), expansion happens inside the vertex shader,
output feeds EXISTING fragment pipelines via the existing Vtx/VOut
layout ({packed_float2 pos, packed_float4 col} == MVtx {x,y,r,g,b,a}).
No new render pipelines beyond vertex-function variants; no extra
command buffer; no readback; draw order unchanged.

## CORRECTED data flow (verified vs source 3845-4025)

Expansion loop in buildStrokeGeometryImpl: flattenPath(mode, projection)
fills flat_pts/flat_counts/flat_closed (+ stroke_cubics for curved spans).
Per edge: m_expand = projection?I:basis applied to local pts -> stroke-space;
join/quad emitted into stroke_xy (stroke-space f64 pairs). Then
strokeVertices applies m_final = strokeBase orelse currentCtm() -> device px
-> optional grid quantize -> NDC f32. TWO transforms confirmed — shader
draft's mM/mS split is correct: mM = projection?identity:basis,
mS = strokeBase orelse ctm. basis = strokeBase? inv(outer)*ctm : I.

## Eligibility gate (at the expansion loop, AFTER flattenPath)

GPU path iff ALL of:
- `stroke_cubics.items.len == 0` (no curved spans; `curved` edges use
  span.direction + different quad emit — excluded)
- `join == 0` and `cap == 0` (fixed 15-slot padding; sector_scale unused)
- projection may be non-null (mM=identity then; usually has cubics anyway)
- Route labels (.chords/.projected_lines/.round_polygon/.local_curve)
  only affect fresh_stroke_grid — NOT emission correctness. GPU handles
  ALL loop-reached routes with cubics==0; grid = (grid or outline!=.chords)
  computed by factoring the label block (lines ~4004-4025) into a fn.

Insertion: inside buildStrokeGeometryImpl right after
`flattenPath(mode, projection)` + flat_pts.len check, before the edge loop:
if eligible -> emitStrokeGpu(...) sets pending_gpu_geom + returns label;
caller (prepareGeometry stroke branch) checks pending_gpu_geom first.
Early returns (sampledCubicStroke .local_curve/.scripted, .tangent) never
reach the gate — automatically excluded.

Reuse policy V1: stroke_reuse hits keep CPU strokeVertices path (cached
stroke_xy re-transform); GPU only on buildStrokeGeometry miss. base==null
&&!scripted strokes remain CPU-cacheable as today.

## Vertex layout (deterministic)

Per edge work item: 15 verts = 9 join slots (3 tris x 3 corners, padded
degenerate) + 6 quad slots (2 tris). Per closed contour: +9 end-join verts.
Per open contour: +0 (cap==0 emits nothing). vertexCount = E*15 + C*9,
computed CPU-side from flat_counts/flat_closed — O(contours).

Degenerate edge -> all 15 slots collapse to edge start point (zero-area).
First non-degenerate edge -> join slots degenerate. |turn|<1e-9 join ->
degenerate. denom<0.125 tip -> degenerate slot. Unused refine slot ->
degenerate. Padding is FREE correctness: every slot always emits a valid
position; unused slots emit the join point (zero-area tri).

## Work blob (buffer 2, u32 words)

```
[0]=ncontours [1]=total_edges [2]=closed_count [3]=pad
contours: ncont*4 u32 {pt_off, count, closed, edge_base(unused)}
edges:    E*2 u32 {contour_idx, i}          // i in 0..edges_n-1
ends:     C*1 u32 {contour_idx}             // closed contours only
```

Shader vid decode: vid < E*15 -> e=vid/15, slot=vid%15, edge rec;
else r=(vid-E*15)/9, end rec, slot=(vid-E*15)%9 (join tri slots only).

## pts buffer (buffer 1): float4 per flat point = (xh, xl, yh, yl)

CPU packs f64 -> ds pair: hi=(float)x, lo=(float)(x-hi). Same packing
the G0 probe validated (0/78554 post-quantize mismatches).

## Params (buffer 3, setVertexBytes ~200B)

StrokeVP struct in draft: mS[12] (final transform S=strokeBase orelse
ctm ds pairs), mM[12] (stroke-space M=basis orelse identity), halfw[2]
(ds), one/c125/c1e9/c16 ds constants, grid, refine, fbw, fbh, color[4].

Transform order per vertex (matches CPU exactly):
local pt -> M (ds) -> stroke-space -> +stroke offset (ds) -> S (ds) ->
device px,py -> grid round(px*16)/16 if grid -> NDC ds -> f32 VOut.

## Shader draft

`/tmp/arc-scratch/rive/metal/stroke_expand_draft.metal` — COMPILES clean
(xcrun metal, warnings only). Contains full ds helper set (add/sub/mul/
div/sqrt/cmp), pt_xf, mtlStrokeVert with edge-join scan, quad emit,
closed-contour end-join scan. ~380 lines.

Known TODOs in draft before landing:
- ds_div/ds_sqrt need numerical audit vs f64 (probe validated cubic eval
  only; normalize/div/sqrt are new ops — rerun probe-style check).
- NDC tail now ds -> single f32 cast; boundary-flip risk ~2^-24/vertex on
  non-grid strokes — pixel gate decides (same standard as fills plan).
- `firstK==lastK` end-join collapses to startPt — verify vs CPU strokeJoin
  (turn==0 -> emits nothing -> degenerate = same pixels, OK).
- count==0 / all-degenerate contours: collapse position uses (0,0) —
  change to transformed pt[0] for safety.

## CPU plumbing checklist (not yet written)

1. `Geometry` += `gpu: ?GpuGeom` {pts_off, work_off (vring), or MTLId bufs,
   params bytes}; bind() sets buffers 1,2 + setVertexBytes 3, NO buffer 0.
   Saved/cached entries need real MTLBuffers (vring resets per frame);
   transient can use vring like bindVertices.
2. New vertex fn `mtlStrokeVert` in path.metal; pipe variants for the 5
   renderTriangles frag paths (nocolor/pipe/pipe_blend/pipe_grad/
   pipe_blend_grad) — makePipeMode needs a vertex-fn parameter.
3. renderTriangles: pick *_gpu pipe when vbuf.gpu != null.
4. prepareGeometry stroke branch: after flattenPath + route decision,
   if eligible -> build work blob + pack pts -> Geometry{len=nv, gpu}
   instead of strokeVertices; skip stroke_xy entirely (matchesStrokeSource
   returns false naturally -> always re-expand, acceptable: reuse hits
   were only ~14% and GPU expand is cheap).
   - verts []MVtx downstream: Coverage.shifted / remember() need CPU
     verts -> gate GPU on shift==null; remember() stores gpu Geometry
     (buffer lifetime like .buffer field, released in resetGeometryCache).
   - `stroke_xy.items.len < 6` guard -> use nv>=6 equivalent.
   - fresh_stroke_grid computed same way -> grid param.
   - half = same local `half` var; join/cap/refine/color/matrix params.
5. flat_pts f64 -> float4 pack (hi=(float)x, lo=(float)(x-hi));
   work blob: contours{pt_off,count,closed} + edges{cidx,i} + ends{cidx}
   per the layout in "Work blob" section. nv = E*15 + C*9.
6. Factor outline-label block into fn for grid value; pending_gpu_geom
   global handoff; Geometry.gpu variant carrying MTLIds (vring for
   transient, real buffers for resident like .buffer path).
7. Pipe variants: mtlStrokeVert for the 5 frag paths; makePipeMode gains
   vertex-fn param; renderTriangles picks *_gpu pipe when vbuf.gpu.
8. SPIKE3_GPU_STROKE=1 env lever for A/B + kill switch.

## Measurement plan

CPU_REC_TESS render_us p50 echo before/after; route histogram should show
chords strokes skipping expansion; pixel gate echo+vbm+cl2 12-frame BMP
byte-cmp vs arc-tip builds (NOTE: scene is COMPTIME-baked via
~paintScene line in index.kz — SPIKE3_RIV env does NOT work in these
builds; must edit index.kz:16674 per scene and rebuild BOTH binaries).

## S3 addendum — widened gate: round joins + round/square caps (2026-12-27)

Gate widened from join==0/cap==0 to join in {0,1,2}, cap in {0,1,2}
(env-tunable SPIKE3_GPU_JMAX / SPIKE3_GPU_CMAX, defaults 2/2). Still
excludes cubics, feather, projection!=null paths per original contract.

Layout v2: StrokeVP.spare = {join_kind, cap_kind, steps}.
steps = disc fan step count = strokeDisc's count*4, computed on CPU as
clamp(ceil(7.1*sqrt(half*dscale)/4),2,32)*4 with
dscale = sqrt(max(m0^2+m1^2, m2^2+m3^2)) — identical to CPU.
Per-edge stride = J+6 where J = join==1 ? steps*3 : 9.
End region per contour: closed -> J seam-join slots; open ->
cap==1: steps*6 (two discs), cap==2: 12 (two quads), cap==0: 0.

Join decode: join_kind==1 -> full strokeDisc fan at every non-first
non-degenerate edge vertex (CPU strokeJoin returns disc before the
turn test when scale==null — unconditional). Fan corner fcn 0/1/2 =
center / arc step ft / arc step ft+1, alpha = tau/steps, per-step f32
cos/sin (NOT iterative rotation — see below). join_kind 0/2 keep the
S2 miter/bevel decode.

End decode: closed+join==1 -> seam disc at startPt (first ND edge);
open+cap==1 -> two discs at startPt/endPt; open+cap==2 -> two
strokeQuad(p, p+outward*half) with outward = -firstDir / +lastDir.

BUG FOUND via blob verifier (not eyeballing): quad corner qs4 emitted
b+n; CPU strokeQuad vertex order is (a+n,b+n,b-n | a+n,b-n,a-n) so
qs4 must be b-n. Same slip in square-cap decode (qs4 -> tip-n).
Caught by dumping per-emit work blobs (SPIKE3_GPU_DUMP) and diffing a
Python port of the shader decode against a Python port of the CPU
emitters tri-for-tri — 92 mismatched tris on a 93-edge ellipse, exactly
one per edge. Fixed both sites; verifier then reports missing=0
extra=0 on all dumped classes (join 0/1 x cap 0/1).

f32-vs-f64-rotation worry (iterative f64 rotate in CPU strokeDisc vs
per-step f32 cos/sin in shader) proved MOOT: after the qs4 fix the
decode is byte-exact on all 12 echo frames — the ulp deltas never
crossed a pixel threshold. Keep per-step f32 trig.

Result: echo 12/12 byte-exact, GPU on vs off, join<=2 cap<=2.
Emits 944 -> 3320 per 120f (3.5x); GPU verts 240K -> 2.59M.
Scoped timers (interleaved, cumulative counters at f=60/f=120 dumps):
stroke-prep arm delta grows with scene weight — window A ~34us/f,
window B ~210us/f; impl-only ~18.5us/f -> ~127us/f. S2 was ~20us/f.
Remaining rejection class on echo: cubics=600 (local_curve spans).

## S4 addendum — cubics in-gate via CPU-resolved tangent dirs (2026-12-27)

Gate widened past stroke_cubics: localStrokeSteps spans (mode=.local_curve,
projection==null) now emit through the GPU path. Projection-emitCurve
spans (steps=1 endpoint-derivative records) cannot occur — the gate
requires projection==null.

Design choice: direction() is NOT ported to Metal. emitStrokeGpu runs the
CPU emit loop's cubic cursor + span.direction() per curved edge and
stores resolved unit dirs {cidx, i, in, out} as f32 bit patterns in a
curved table appended after the edge table (wu[2]=ncurved, 6 u32/record).
CPU cost is bounded to curved edges only; f64->f32 dir rounding is
~6e-8 rad -> sub-micro pixel, verified byte-exact.

Decode sites (all tangent-aware, matching CPU emit loop exactly):
- curved quad: a-side perp(incoming)*half, b-side perp(outgoing)*half,
  corner order (a+n, b+q, b-q, a+n, b-q, a-n) — same slots as chord quad
- joins: prev dir = prev ND edge's outgoing, next dir = current
  incoming (tangent when curved, chord otherwise)
- contour ends: firstDir = first ND edge's incoming, lastDir = last ND
  edge's outgoing — feeds seam join, round-cap discs (unused), square
  caps
- first-seen edge stores incoming (not chord dir) like CPU `first`

Layout note: ALL contour points are now packed (nc<2 included) so
pt_off == flat_pts index == CPU emit loop's global edge base; this also
fixes a latent pt_off skew for degenerate contours.

Result: echo cubics rejections 600/frame -> 0; emits 3320 -> 4748/120f;
GPU verts 2.59M -> 2.88M. Pixel gate 60/60 byte-exact; blob verifier
40/40 sampled curved blobs missing=0 extra=0 (verifier extended to v3:
curved table parse + tangent quad/dir decode in both ports).
Remaining rejection class: proj=2188/120f (StrokeProjection routes —
emitCurve/projected trims, needs sampledCubicStroke port or stays CPU).
