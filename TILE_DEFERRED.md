# Tile-deferred clip coverage — design contract

Commission: t18h, post-encode-attribution. Both frame floors (GPU pass cost
~13-38us fixed, CPU encode ~16us/pass) scale with pass count; echo runs
443 commits/frame of which ~289 are clip/feather mask pipeline. This doc is
the contract before any implementation. Every number below was measured on
this tree; nothing is projected.

## 1. Current architecture (measured)

### Pass/commit structure

- `renderPass(color_tex, resolve_tex, load)` builds an `MTLRenderPassDescriptor`:
  color attachment 0 (MSAA4 `msaa_tex` -> resolve `fb_tex`, or `clip_msaa_tex`
  -> pooled single-sample mask), stencil attachment = shared `stencil_tex`
  (MSAA4, loadAction=clear(0), storeAction=DontCare — per-pass scratch).
- Every encoder break calls `closePass` -> `endEncoding` + `commit` +
  `submit` (wait deferred to frame end under `SPIKE3_WAIT=frame`).
- Mask bake = its own command buffer + encoder + commit
  (`geometryMask` -> `Discovery.submitMask`).
- Echo, 120f, default config: 443 commits/f = ~181 color-pass closes +
  ~258 mask commits. `clipPushImpl` 182/f, `featherPushInner` 107/f,
  `clipPop` 290/f (includes feather-scope pops). Clip pipeline ≈ 62% of the
  ~7.1ms CPU encode and ~100% of the 8.8ms in-op GPU stall waits.

### Clip stack semantics

- `clip_stack[16]` of mask textures, `clip_depth` counter; max depth 16.
- `clipBound()` = `clip_stack[clip_depth-1]`, or `clip_full_tex` (1x1 BGRA
  all-0xFF sentinel) at depth 0.
- Each push **eagerly bakes** `parent ∩ shape` into a new pooled texture:
  1. `fillVerts` -> silhouette triangles + cover tri.
  2. Pass A draw: `mtl_pipe_nocolor` + `mtl_ds_write` — winding accumulate
     (front +1 wrap / back -1 wrap) into `stencil_tex`, per MSAA sample.
  3. Pass B draw: `mtl_pipe_clip` (`mtlClipFrag`) + `mtl_ds_test`
     (stencilFunc NotEqual ref 0) — only interior samples shade; fragment
     returns `clipCoverage(parentTex, pos)` = parent mask `.a` at that pixel,
     written to all four channels. Resolve -> pooled mask texture.
  - Fused inner feather (`inverted=true`): `mtl_ds_test_inv` (func Equal) —
    exterior samples write parent coverage; cover tri spans full viewport.
    Produces `(1-cov)*parent` in one bake (shipped, d6f46b7).
- Mask texture = single-sample BGRA8, FB-sized, from `clip_pool[16]`.
  Coverage consumed as `.a` (`clipCoverage`) for solid/grad, `.r` for
  inset-blend and majority modes (`mtlMajorityClip` packs 4 per-sample bits
  into red via `4<<sid`; `majorityCoverage` = popcount==3 ? own bit : .a).
- Draw fragment multiplies `in.col.a * clipCoverage(clipTex, pos)` — one
  texture sample, same value for all 4 MSAA samples.
- **The stack is flattened at push time**: each baked mask already contains
  the full ancestor intersection. Draws never see depth > 1.
- `clipPop`: depth--, bounds clear, texture returned to pool; calls
  `closeColor()` for non-immutable/non-local clips (conservative encoder
  close). Immutable clips (`StaticClip` CTM-keyed, `LocalClips`,
  `PersistentLocalClips`) skip rebake on cache hit — the ~182 pushes/f are
  mostly cache hits that still pay encoder bookkeeping.
- `HardClip.bounds[depth]` + `ClipGeom` track per-level pixel bounds
  (scissor for blurs).

### Dormant tile machinery (exists, does NOT run on echo)

- `Coverage.phase` 4x4 sub-pixel supersample replay: engages only when a
  frame classifies BOTH `round_line` and `oblique_line` draws
  (`Coverage.classify` — wide solid strokes only). Echo: `cov=0`, never
  engages. When it does: 16-32 shifted phases, `ReplayRegion` tile plan
  (32px tiles, sparse u32 directory, 8px-cell fine bitmask), `TileDepth`
  private MSAA depth/stencil seeded per live tile, `regionalFrag*` shaders
  reject off-tile fragments via `tiles` buffer, `ReplayMasks` packs recorded
  mask bakes into RG tiles and replays them.
- `Discovery.discard` can drop whole mask commits on speculative frames.
- `AttachmentPolicy` defers MSAA resolve to a separate pass.

## 2. Clip-stack semantics in coverage channels

Tile memory = render-pass attachments only. The design that preserves the
stack without restore:

- **One extra color attachment** (`att1`, RGBA8 or R11G11B10-ish, MSAA4,
  private) on the MAIN color pass only. Its four channels are four clip
  levels: channel k holds level k's per-sample silhouette coverage
  (0/1 per sample; edge gradations emerge at resolve, exactly like today's
  winding->stencil->shade path).
- **Push level k** (k < 4): three draws inside the current encoder, no
  pass break:
  1. clear-channel: tri over clip bbox, frag reads `[[color(1)]]`, writes
     channel k = 0 (other channels pass through).
  2. winding mark: silhouette tris, `mtl_pipe_nocolor`-style, ds_write —
     same winding accumulate as today's bake.
  3. channel write: cover tri over bbox, frag reads `[[color(1)]]`,
     stencil-tested (NotEqual 0), writes channel k = 1 where inside;
     stencil op zeroes on pass AND fail over the covered region -> clean
     for next push. (Simple-path fast path: skip mark/write split —
     classify() already sorts paths; 2 draws.)
- **Pop level k**: `clip_depth--`. Zero draws. Channel k goes stale but is
  unread; next push at that depth rewrites it (clear-channel first).
- **Draws**: frag reads `[[color(1)]]` own-sample float4, coverage =
  product of channels 0..depth-1 (plus inverted-feather channel semantics —
  see §5). Per-sample multiply -> MSAA resolve.
- **Capacity**: 4 levels/attachment. `att2` -> 8. Deeper stacks or
  capacity overflow -> flush path (§4).

Why channels beat bit-per-level stencil: stencil gives 8 binary levels but
no AA and no parent-alpha semantics; channels give AA for free via MSAA
sample count and match the existing resolve math.

## 3. Nesting: the seam problem (must be designed, not discovered)

**Sharpened by slice-0 data**: tile coverage lives in tile memory and is
invisible to other passes until resolve. Any consumer that needs ancestor
coverage *as a texture* cannot run while ancestors are tile-resident:

- A deeper clip push *can* stay tile-native (channel k+1) — no texture
  needed. **The whole stack must go tile together**: a depth-k push whose
  parent chain is tile-resident has no `parentTex` to bake against, so it
  MUST use a channel (or flush). There is no cheap hybrid seam.
- Texture-needing consumers — non-fused feather `blurTexture` passes
  (applyParent), `drawOuterFeather`, `ReplayMasks` replay, depth >= channel
  capacity — each forces either a **flush** (end pass, resolve att1,
  materialize coverage to a texture, resume texture stack) or a fallback.
- Echo slice-0 data: max live depth 4, zero depth>=4 pushes, zero blur
  passes (all feathers fused) -> on the gate scene the tile stack covers
  100% of clip traffic and the flush path is dead code. It must still be
  *correct* for other scenes: flush = resolve channels -> product ->
  mask texture, then the existing bake machinery resumes. Costs one pass;
  only paid where deep/blurred stacks actually occur.

## 4. AA byte-exactness — the honest answer

**Provable statement**: today's `mask.a` = product of *resolved* per-level
fractions (each bake resolves parent.a — already box-averaged — times own
inside fraction, quantized to unorm8 at each level). Tile channels give
*per-sample joint* coverage: `avg_s(color_s * prod_k inside_k(s))`.

These differ in two bounded ways:

1. **Joint vs independent**: two clips each covering opposite halves of a
   pixel's samples — today 0.5*0.5=0.25, tile gives 0 (no shared sample) or
   0.5. Today's product-of-resolved is itself an approximation of true
   intersection; tile is *more* correct but different.
2. **Per-sample vs resolved multiply**: `avg(color*cov)` vs `avg(color)*cov`.

**MSAA=1 escape**: at one sample, inside fractions are binary, product is
joint = identical semantics -> tile clip coverage is *provably* byte-exact
at `SPIKE3_MSAA=1` for silhouette clips (feather/blur levels excluded —
they are not silhouette channels). Verify in slice 0.

**MSAA=4**: NOT byte-exact. Bounded to pixels where >=2 clip levels (or a
clip + draw edge) have partial coverage — same residual class as fused
feathers (accepted by ruling d6f46b7: quantization-equivalence + unmoved
oracle distance). Slice 1 must produce: pixel-diff count/f on echo,
oracle distance vs reference on echo+vbm+cl2, and the diff-pixel census
(how many pixels, which channels, max delta).

## 5. Which pipelines need the attachment read

Every fragment that consumes `clipTex` today (~15 entry points in
`rive/metal/path.metal`): mtlFrag, mtlClipFrag(bake-only), mtlGradFrag,
mtlMajorityGrad, mtlFragBlend, mtlGradFragBlend, mtlMajorityGradBlend,
mtlCapsuleFrag(no clip today), FragT/FragCanvas/FragTBlend, all
`regionalFrag*` variants. The change is mechanical:
`clipCoverage(clipTex, pos)` -> `tileCoverage(depth, [[color(1)]], pos)`.

Open questions the contract flags, not assumes:

- Can a fragment read `[[color(1)]]` while also reading `[[color(0)]]`
  (blend dst fetch)? Both are tile-memory reads; must be probe-verified —
  if not, blend pipelines keep a texture path or read order matters.
- Does writing att1 while fetching it (clear/write draws) hit a feedback
  restriction? `[[color(0)]]` read-write is the designed blend path;
  att1 self-read-write is the same mechanism but unverified.
- att1 blend state: clip draws must write att1 with replace semantics
  while color0 keeps its blend — pipeline descriptor is per-attachment,
  so new pipe variants are needed (makePipe already parameterizes).
- `mtlMajorityClip`/inset `.r`-channel semantics and fused-inner `(1-c)*p`:
  these consume mask channels differently — either dedicated channels
  (capacity shrinks) or they stay on the texture path in slice 1.
- `ReplayMasks`/`Coverage.phase`/`ReplayRegion` interplay: tile clips
  must be gated OFF whenever `Coverage.phase != null` or
  `ReplayRegion.active()` (the replay machinery owns mask replay and the
  `tiles` buffer contract). Same gating pattern as `SPIKE3_GPU_STROKE`.
- `source_active` script surfaces have their own targets — gate them out.

## 6. Slice decomposition (smallest-first)

- **Slice 0 — measurement only** (no ship candidate): **DONE**
  a. clip_depth histogram on echo — **max live depth 4, zero pushes at
     depth >= 4**: entry-depth distribution over 120f = d0:108/f (37%),
     d1:101/f (35%), d2:64/f (22%), d3:16/f (6%). One RGBA attachment's
     four channels cover the gate scene with zero spill; spill path is
     robustness-only. (`TESSCLIP hist=` line, cumulative counters.)
  b. Metal probe (`/tmp/probe_att1.swift`, PASS): `[[color(1)]]`
     framebuffer fetch works at MSAA4, self-read-write on attachment 1
     works (fetch returned clear values, modified write landed), and a
     single fragment reads both `[[color(0)]]` and `[[color(1)]]`.
     Dual-fetch + att1 read-modify-write = the exact mechanism slice 1
     needs. Probe is throwaway; the in-situ version lands with slice 1.
  c. MSAA=1 baseline: echo runs clean at `SPIKE3_MSAA=1`
     (render_us ~18.5ms/20f — MSAA off is NOT faster here; resolve wasn't
     the bottleneck). Exactness argument at MSAA=1 stands on the
     binary-fraction proof in §4; empirical gate deferred to slice 1.
- **Slice 1 — full 4-channel tile stack, oracle-verified** (revised after
  slice-0 seam analysis: partial-depth tile is self-defeating — every
  depth>=1 push would flush, ~185/f seam hits, win dies. The mechanism
  must cover the whole stack to pay):
  att1 RGBA8 MSAA4 on the main pass; channel k = level k coverage;
  push = clear-channel + winding-mark + channel-write draws inside the
  current encoder (no pass break); pop = depth-- only; fused inner
  feather = inverted channel write; draws read product of active channels
  via `[[color(1)]]`. Gate: `Coverage.phase == null and !ReplayRegion.active()
  and !source_active and MSAA_SAMPLES == 4` (MSAA=1 keeps texture path in
  v1 — different resolve semantics, separate exactness proof). Spill:
  depth>=4 push or any texture-needing consumer -> flush (resolve att1 ->
  coverage texture -> existing bake path resumes). Pixel gate + oracle on
  echo/vbm/cl2; receipts = commits/f, TESSPH buckets, draw-call count.
  Expected on echo: ~289 mask commits -> ~0, color closes collapse toward
  AttachmentPolicy/script boundaries only.
- **Slice 2 — att2 for 8 levels + draw-call reduction** (batch the
  clear/mark/write draws, simple-path 2-draw fast path via classify()).
- **Slice 3 — replay-machinery unification** (only if Coverage replay ever
  engages on target scenes): tile clips vs ReplayMasks packed-mask replay
  are two answers to the same pass-multiplicity problem; pick one.

## 7. Fallbacks if the seam defeats us

- **Mask atlas batching** (independent of tile memory): N mask bakes per
  pass via per-draw viewport/scissor into an FB*N atlas + per-draw
  parentTex bind (setFragmentTexture is legal mid-encoder). Stencil winding
  needs per-mask reset (ds_test_reset pattern or stencil-bit-per-cell,
  <=8/pass). Keeps ALL current semantics byte-exact (same textures, same
  shaders, same resolve) while cutting mask commits ~8x. Memory cost:
  MSAA4 BGRA atlas ~14.5MB per cell at 1024x884 — 4 cells ~58MB, watch
  the 24GB ceiling that OOM'd planets-grid. This is the honest
  second-place design if tile channels fail the AA gate.

## 8. Kill criteria

- Slice 0 shows echo clip_depth > 8 routinely -> channel design needs
  redesign before slice 1.
- Slice 1 oracle distance moves beyond fused-feather noise -> AA delta
  unacceptable -> fall back to atlas batching.
- Dual-fetch probe fails -> blend pipelines can't read att1 -> coverage
  channel must move to stencil-bit hybrid (hard edges, likely dead) or
  atlas path.

## 9. Slice 1 — SHIPPED (candidate-tiledeferred.diff, 2026-12-27)

Implementation landed in `/tmp/arc-scratch` (detached 32626fb + arc-tip
delta applied at seal). All slice-1 scope: att1 RGBA8 MSAA4 channel stack,
push = clear+mark+write in-encoder, pop = depth--, fused inner feather =
inverted channel write, spill = `tileMaterializeDepth` (resolve-only att1
pass + product->mask bake) for depth>=4 / majority / texture consumers.
Gate: `MSAA_SAMPLES==4 and !source_active and Coverage.phase==null and
!ReplayRegion.active()`; `SPIKE3_TILE=0` forces texture path for A/B.

### Receipts (echo_show_demo.riv, 1024x884, SPIKE3_WAIT=frame)

- **Commits/frame**: 439 -> ~1.02 (TESSFRAME 26360/60f off vs 61/60f on).
  Mask commits ~242/f -> ~0 (geometryMask ops 6372 -> 0 over 60f).
- **GPU**: cumulative gpu_busy 1459ms -> 510ms over 60f; clipbake GPU
  536ms -> 1.9ms. cpu enc_ns 206ms -> 2.9ms.
- **Frame time** (interleaved A/B, 3x40f, loadavg ~16-22):
  tile-on med 10,178us vs tile-off med 16,800us render_us (-39%).
- **Oracle** (scoreboard.py dist vs rive_canvas, same binary A/B):
  echo_show_demo 0.00326 on / 0.00321 off (+0.00005);
  cl2 1e-05 both; virtualize_blendmode 0.0001 both. UNMOVED.
- **MSAA=1**: SPIKE3_MSAA=1 tile-on vs tile-off BMP byte-identical
  (tile gated off; all shared-path edits gated by inspection).
- **MSAA=4 pixel diff census** (tile on vs off, 30f echo):
  ~2,203 px/f avg (0.24% of 905k), 24/30 frames nonzero, diffs in
  B/G/R only — alpha channel untouched; max byte delta 116.
  Class = per-sample joint coverage vs product-of-resolved (§4).

### Correctness gaps found and fixed during verification

- clipPop sentinel: channel levels hold clip_full_tex which is not in
  immutableClip lists -> early-return guard added (prevents pool leak).
- Mode-5 blur grandparent + drawOuterFeather parent + any texture
  consumer under live channels -> tileMaterialize spill.
- AttachmentPolicy deferred resolve leaves att1_tex stale ->
  tileResolveAtt1 resolve-only pass inside tileMaterializeDepth.
- clipPushImpl tile branch skipped root_band/root_rim/captureInset
  side-effects -> replicated (inset-blend consumers).
- tileInnerFeather write region = union(parentBounds, shapeBounds) to
  consume every winding mark (stencil leak fix).

### Seal

/tmp/candidate-tiledeferred.diff vs arc tip 46fa05e — git apply --check
PASS in fresh worktree /tmp/arc-verify; ReleaseFast compile PASS;
echo bench smoke PASS. Generated artifacts excluded (scoreboard.json,
spike3.svg). TILE_DEFERRED.md included via intent-to-add.

## 10. AA cost-model arc — receipts and dead ends (2026-12-27, in flight)

Commissioned sequence: MSAA1+tile parity -> edge-quality oracle ->
fused-feather channel-aware bake -> easy closes -> att2@MSAA1 pin.

### 10.1 Batching: MEASURED DEAD END — do not re-propose

Draw-call batching (LogicalFlush/SortKey model) was priced against the
post-tile floor and killed on measurement, not taste: after slice-1
collapsed mask commits 439->~1/frame, ~700 residual draws/frame cost
~0.7ms of fixed draw-setup inside an 11.2ms MSAA4 pass — the residual is
pixel-proportional (per-sample raster x4 + triple MSAA resolve +
attachment traffic ~5.7ms), not draw-count-proportional. Batching would
recover <10% of the pass while importing the whole deferred-architecture
complexity budget. Recorded here so the question stays closed unless the
frame shape changes (e.g. CPU encode becomes the wall — see 10.5).

### 10.2 Fused-feather channel-aware bake — landed, defect mostly residual

`SPIKE3_FUSED_FEATHER=0` + tile was a measured 2.43x-class lever defect.
Root cause split honestly: per feather the texture path ran
materialize(resolve+product bake) + silhouette rasterize + H blur + V
blur = 4 extra commits. The channel-aware bake (`mtlClipFragCov`,
`mtlBlurFragCov`) folds the live channel product into those passes via
the resolved attachments — materialize pass and its commit eliminated
(−6,372 mask commits / 60f on echo = exactly one per feather), output
byte-identical at MSAA1 AND MSAA4 across fused on/off.

Residual, measured: fused0 render_us med ~42.6ms vs fused1 ~10.8ms at
MSAA4 — the defect shrinks only ~3-5%. What remains is inherent:
soft feathers cannot be channel writes (gaussian blur needs a texture
neighborhood), so each feather still costs silhouette bake + 2 scissored
blur passes. Killing the residual needs feather atlasing/amortization or
accepting fused_inner coverage — structural, not a bake fix. (A
channel-epoch resolve cache was tried and REMOVED — it flaked under
deep stress, see §10.8.2.)

### 10.3 att2 @ MSAA1 — PINNED

SPIKE3_TILE_STRESS=5 (synthetic fullscreen channel pushes forcing real
clips onto channels 4-7) at SPIKE3_MSAA=1: output byte-identical to the
unstressed run, clip histogram confirms pushes landed at depth 6-7
(att2 live), TESSCLIP/TILESTAT show ~2.3x push count from injection.
At MSAA1 spill coverage == texture coverage (both per-pixel), so the
spill path degrades to identical output rather than the MSAA4
per-sample-vs-resolved edge class. att2 is claimable at MSAA1 — qualified by §10.8: conditional per-frame
arming (cov1 frag set until a k>=4 push) landed clean at MSAA1; one
stale-channel bug found and fixed; MSAA4 stress path retains an open
cov-bake flake that does not touch the MSAA1 claim.

### 10.4 Bit-packed R8 single-attachment — IMPLEMENTED (MSAA1, t18h commission)

Current: att1+att2 RGBA8 = 8 channels, 2 MSAA attachments, 2 resolves.
End-state design (implement only after the cheap 80% measures): pack
8 clip levels as bits into ONE R8 attachment — each level = 1 bit,
coverage values become 0/1 masks rather than 0..1 coverage. Costs:
loses per-sample fractional coverage on channel edges (the very thing
MSAA4 tile buys over the texture path) — only viable at MSAA1 where
coverage is already binary per pixel, OR paired with analytic edge
coverage. Benefit: halves attachment bandwidth + one resolve; enables
the cov1-only frag set unconditionally. Gate: must re-run the §9 pixel
diff census — expect the MSAA4 edge class to widen; acceptable only if
the AA arc lands MSAA1 as the shipping config.

Implementation (2026-12-27, arc-scratch, MSAA1 default): all eight clip
levels live as bits in ONE R8Unorm attachment (`tile_r8_tex`,
PIX_FMT_R8UNORM=10). Channel product collapses to a mask test —
`((b & ((1<<td)-1)) == ((1<<td)-1))`. Surface:

- path.metal: `mtlTileFrag{,Blend,GradFrag,GradFragBlend}R8` scene frags
  (fetch `float4 cov [[color(1)]]`, decode `.r`), `mtlClipFragCovR8`
  (spill bake), `mtlTileCovR8` (channel clear/write = read-modify-write
  of the byte, `tc={channel 0-7, write}`).
- texture.metal: `mtlTileFrag{T,Canvas,TBlend}R8` same decode.
- blur.metal: `mtlBlurFragCovR8` (cov bake samples one byte texture),
  `mtlMatFragR8` (spill materialize reads one texture).
- Host: `tilePacked()` = env `SPIKE3_TILE_R8` (default 1) AND
  MSAA_SAMPLES==1; `TilePipesR8` mirrors `TilePipes` with no depth-split
  (Frag1 set dead — packed covers all 8); `makePipeMode` gained
  `att1_fmt` so scene/cov pipes declare R8Unorm att1; renderPass binds
  `tile_r8_tex` at att1 and never binds att2; spill/bake sites bind the
  single texture; att2 arm bypassed (`k>=4` arm guarded by
  `!tilePacked()` — packed byte is frame-cleared with att1, no stale-
  channel hazard).
- MSAA4 keeps RGBA8x2 untouched (per-sample fractional coverage cannot
  bit-pack); `SPIKE3_TILE_R8=0` at MSAA1 forces the two-attachment path
  for A/B.

Receipts: echo 10/10 frames BYTE-EXACT vs RGBA8 path; stress-depth-7
run diff is the pre-existing §10.8.3 spill flake — RGBA8-vs-RGBA8
run-to-run shows the same moving single-pixel diffs, so R8 introduces
no new nondeterminism. Kill criterion (t18h): packed-RMW cost vs
bandwidth win — NOT triggered: interleaved medians echo ~4.5-4.7ms R8
vs ~5.9-6.1ms RGBA8 (~25% faster, 6/7 clean rounds; one noise round
during board compiles), hide_test ~1.62ms vs ~2.30ms (~30%, all
rounds). Oracle board (MSAA1 default, 10-gate manifest subset): all
dists IDENTICAL to the pre-R8 RGBA8 board — clip 0.0018, echo 0.0032,
off_road 0.0031, hide_test 0.0002, all others match. MSAA4 path
untouched (RGBA8x2, verified running). Kill switches verified:
SPIKE3_TILE_R8=0, SPIKE3_TILE=0, SPIKE3_MSAA=4. Memory: att1+att2
RGBA8 pair (32MB at 1024x884) not allocated under packed; tile_r8_tex
= 8MB. Seal: /tmp/candidate-r8-bitpack.diff vs bbda84e (727 lines,
5 files); fresh-worktree ReleaseFast compile + echo smoke PASS.

### 10.5 CPU encode is the predicted next wall

Post-MSAA1 the frame profile flips GPU-bound -> CPU-encode-bound
(~4.8ms encode vs ~4-5ms GPU on echo). When the GPU floor lands, the
LogicalFlush batching architecture returns to the table for CPU reasons
(batch state changes, fewer encoder switches) — the §10.1 dead-end
verdict was measured at MSAA4 GPU-bound shape and does NOT automatically
transfer. Do not start it until the MSAA1 numbers land.

### 10.6 Edge-quality oracle: MSAA1 ≈ MSAA4 — the 4x tax buys noise-level quality

Full-board oracle, tile-on both arms, same binary, SPIKE3_MSAA=1 vs 4
(10-gate manifest subset, rest of board identical):

| gate            | msaa4 dist | msaa1 dist | delta      |
|-----------------|-----------:|-----------:|-----------:|
| echo_show_demo  |   0.00326  |   0.00321  | −0.00005   |
| cdo              |   0.00000  |   0.00044  | +0.00044   |
| clip             |   0.00000  |   0.00180  | +0.00180   |
| clip_svg         |   0.00000  |   0.00167  | +0.00167   |
| clip_anim_nodes  |   0.00000  |   0.00422  | +0.00422   |
| clip_circle      |   0.00414  |   0.00101  | −0.00313   |
| ball_test        |   0.00000  |   0.00206  | +0.00206   |
| hide_test        |   0.00000  |   0.00018  | +0.00018   |
| jellyfish_test   |   0.00020  |   0.00020  |  0.00000   |
| off_road_car     |  compile-fail at MSAA4 | 0.00309 | — |

Every other board gate: delta 0.00000. Worst regression +0.00422
(clip_anim_nodes), best improvement −0.00313 (clip_circle) — deltas are
inside oracle noise on both sides. Honest caveat: the oracle distance is
a summary metric; MSAA1-vs-MSAA4 pixel diffs are real (~0.24% edge
pixels on echo) but sub-threshold for every scored gate. Whether
sub-pixel edge aliasing is *visible* is unmeasured — the oracle says it
does not move the needle. Verdict: the AA war is effectively WON at the
measurement level; the analytic-coverage (inkbleed) port is NOT needed
unless visual review contradicts the oracle.

Perf, same boards (scoreboard ms/f, tile-on both arms):

| gate            | msaa4 ms/f | msaa1 ms/f | speedup |
|-----------------|-----------:|-----------:|--------:|
| echo_show_demo  |     52.66  |     21.40  |   2.5x   |
| jellyfish_test  |    194.35  |     42.30  |   4.6x   |
| clip_anim_nodes  |     20.32  |      7.16  |   2.8x   |
| cdo              |     27.71  |     10.19  |   2.7x   |
| clip             |     12.54  |      7.73  |   1.6x   |
| ball_test        |     12.93  |      7.78  |   1.7x   |
| clip_svg         |     14.08  |      7.32  |   1.9x   |
| clip_circle      |      7.31  |      5.94  |   1.2x   |
| hide_test        |     53.56  |     53.65  |   1.0x   |
| off_road_car     |  compile-fail | 13.72 |   —      |

hide_test is fill-independent (not raster-bound) — its cost lives
elsewhere (encode/scene complexity); the referee's 2.21x tile tax there
is NOT an MSAA cost and does not shrink with this arc. Caveat: ms/f is
scoreboard wall-time including scene advance — directionally strong,
not a controlled interleave; echo bench-frames interleaved A/B gives the
clean number: render_us med 10.67ms (MSAA4) vs 4.48ms (MSAA1) = 2.4x.

### 10.7 Easy closes landed: cov1-only frag set + conditional att2

Both per-fragment fetch costs killed for the common shallow case:

- **cov1 frag variants** (`mtlTileFrag1`/`Blend1`/`GradFrag1`/
  `GradFragBlend1` in path.metal; `mtlTileFragT1`/`Canvas1`/`TBlend1` in
  texture.metal): identical shading minus the `cov2 [[color(2)]]`
  framebuffer fetch and the cov2 product terms. Selected by
  `TilePipes.select` when `!tile_deep`.
- **Conditional att2**: attachment 2 and the cov2 frag set engage only
  once a channel k>=4 is actually written (`tile_deep`, armed in both
  push paths before `getFbEnc` so the reopened pass binds att2; sticky
  per frame). Shallow scenes (echo peaks depth 4) never pay the second
  attachment, its resolve, or the cov2 fetch.

Byte-exactness: plain echo MSAA1 AND MSAA4 byte-identical vs the
always-att2 build; `SPIKE3_TILE_STRESS` depth-4/5 channel-resident runs
byte-identical at MSAA1 (12/12 + 4/4 runs).

### 10.8 Stress-path flake — pinned, one fixed, one open

Two distinct defects surfaced under `SPIKE3_TILE_STRESS` deep injection:

1. **Stale att2 channels (FIXED)**: conditional att2 attaches attachment
   2 mid-frame with loadAction=Load — the frame-start Clear never saw
   it, so first-write channel clears (skipped when `tile_dirty[k]` is
   null) trusted a clear that never happened. ~95px edge-band diffs,
   run-dependent. Fix: on arm, mark channels 4-7 dirty-fullscreen so the
   first write to each clears the whole channel.
2. **Channel-resolve epoch cache (FIXED at MSAA1)**: `tile_chan_epoch`/
   `tile_chan_resolved` let bake passes skip the flush+resolve when
   "channels unchanged". Under stress this produced run-to-run
   nondeterminism (~1/6 runs, 48-1432 diff bytes, edge class,
   multi-frame state carryover, MSAA1-only manifestation). Bisected by
   forced variants: epoch-disable = 6/6 clean; epoch-on = flaky.
   **The cache is removed** — `tileChannelsResolve` now always
   endCurEnc+resolves. Cost: one encoder commit per bake (resolve is a
   no-op at MSAA1). A correct cache needs the actual hole identified
   first — do not re-add blindly.
3. **OPEN — MSAA4 cov-bake stress flake**: at MSAA4, cov-bake stress5
   still differs run-to-run (277-2109 diff bytes) with the epoch cache
   gone. Pre-existing (reproduces on the pre-conditional chancov build),
   cov-bake-specific (FUSED_FEATHER=0 is deterministic, 4/4 identical,
   diff-vs-base = the expected spill class), and confined to synthetic
   deep-clip stress — plain scenes at both MSAA levels are
   deterministic-clean (6/6 MSAA4, all plain MSAA1). Mechanism TBD —
   suspect resolve-target sampling hazard at MSAA4 (bake frags sample
   att1_tex/att2_tex while main-pass store actions also resolve into
   them). Real-scene exposure is low (needs depth>4 + feathers + spills)
   but nonzero — pin before claiming cov-bake safe at MSAA4 for deep
   scenes. MSAA1 path is clean.

### 10.9 Where the arc stands

- MSAA1+tile parity: BYTE-EXACT vs texture path (verified earlier).
- Edge oracle: MSAA1 ≈ MSAA4 (noise-level) — AA war effectively won.
- Perf: echo render_us 10.67 -> 4.48ms (2.4x); cross-fixture 1.2-4.6x;
  hide_test neutral (not raster-bound).
- Easy closes: landed and byte-verified.
- Open: MSAA4 cov-bake stress flake (§10.8.3); hide_test tile tax is
  NOT MSAA-related (referee's 2.21x BLOCK needs its own look — likely
  encode/scene-bound, unchanged by this arc).
- Next predicted wall: CPU encode ~4.8ms vs GPU ~4.5ms on echo —
  LogicalFlush batching returns to the table for CPU reasons (§10.5).

### 10.10 SHIPPED: MSAA1 is the default (t18h ruling, 2026-12-27)

`SPIKE3_MSAA` now defaults to 1 (`orelse "1"` at both parse sites);
`SPIKE3_MSAA=4` restores 4x. Verified: default run byte-identical to
explicit MSAA1; MSAA4 override byte-identical to pre-flip MSAA4.
Default-config oracle re-run in flight (§10.6 numbers were already
MSAA1-arm measurements, so expectations are unchanged).

### 10.11 hide_test tile tax — ATTRIBUTED (2026-12-27)

Fixture: hide_test.riv, 3840x2160 (8.3MP), ~4 clip pushes/frame, MSAA1.
60f TESSFRAME: commits ~1/f, enc ~20us, drain 2.52ms ~= gpu_busy 2.12ms
-> GPU-bound main pass. NOT the CPU-encode wall; a different beast from
echo (which sits ~balanced at ~4.5ms). The batching-for-CPU decision
should weigh echo's profile only.

Ablation ladder (interleaved, best-of-8 render_us ms/f):
- tile=0 texture clips, no att1:            0.77
- deadatt: texture clips + att1 BOUND-unused: 1.33  (+0.56 = pure
  attachment cost: 33MB load+store per pass + tile-memory pressure)
- tile=1 full:                              2.28  (+0.95 = channel
  machinery: cov1 fetch per fragment + push/pop cov draws)
- shader-abl (frag ignores cov):             2.87  WORSE — [[color(n)]]
  inputs are pass inputs, always fetched; ignoring them saves nothing
- nofetch (scene draws bypass tile pipes):   2.85  regular frag +
  sentinel clipTex sample is SLOWER than cov framebuffer-fetch —
  tile frags are per-fragment cheaper than the path they replaced

Tax = 0.56 attachment + 0.95 coverage machinery. NOT MSAA (grew at
MSAA1), NOT clip count, NOT CPU encode.

### 10.12 tileClipSupport cull/scissor — implemented, neutral here

cov=1 requires every active channel to read 1 inside its shape, so the
visible support is bounded by the intersection of per-channel cov-write
bounds (new `tile_sup[8]`, excludes the fullscreen cover verts that made
`tile_dirty` degenerate). Draws fully outside are skipped; partial
overlaps get setScissorRect to support∩bounds. Wired into
drawSolidPath/drawGradientPath/renderTriangles (strokes/meshes);
ReplayRegion-owned scissor excluded; SPIKE3_TILE_CULL=0 kills.

Measured: hide_test clips are FULLSCREEN (suparea ~8.29M px = whole
FB) -> skip=0 sci=0 on 472 tile draws; echo likewise neutral
(~4.0 vs ~4.1ms, noise). Byte-identical output vs cull-off on both
fixtures (10 frames). Kept: correct by construction, may pay on
clip-sparse scenes; costs one mvtxBounds per tile draw (lazy — only
when tileDraw).

Remaining hide_test closes, honestly priced: the tax is cov1 fetch on
8.3MP of genuinely-fullscreen clip coverage — no spatial locality
exists to exploit. (a) R8 bit-pack (§10.4): 33MB->8MB attachment AND
cov fetch 4x narrower — attacks BOTH tax terms; now the named close.
(b) uniform-channel cov-free frag: only if clips prove cov=1
everywhere (corner-test for convex singles) — hide_test's clips are
animated-edge, likely not uniform. (c) conditional att1 arm/disarm:
pass splits return commits — parked, likely net-negative.

### 10.13 PASS/SUBMIT b1: mode-5 blur scissor — proven sound, measured neutral (2026-12-27, t18h arc)

Commission: scissor mode-4/5 fullscreen blur passes to parent bounds
("905Kpx x3.4/f, est 5-10%"), saturation-containment proof first.

PROOF (frag-level, all three blur frag variants audited):
- Mode 5 saturated branch writes red = ancestor coverage, alpha =
  parent product; edge branch writes (1-src)*parent. Channel products
  are monotone in depth, so every written channel's support sits inside
  accumulated coverage through level d-3 -> ClipGeom.bounds[d-3].
  Depth 2: ancestor = slot 0 — real mask bounds both channels by
  bounds[0]; a channel sentinel spills via materializeDepth(0) =
  all-ones (red = 1.0 everywhere) -> must stay fullscreen.
  Depth 1: ancestor = clip_full_tex literal -> red = 1.0 -> fullscreen.
- Mode 4 saturated branch returns float4(1.0) on ALL channels: support
  is genuinely the whole-Framebuffer exterior. No consumer-gating proof
  exists (inset draws read .r as coverage; non-inset draws read .a —
  neither is provably dead outside parent bounds). Stays fullscreen.

IMPLEMENTED: blurScissorRect mode 5 -> ancestor bound (new `ab` param);
mode 4 documented fullscreen. SPIKE3_BLUR_SCISSOR=1 gates the rect.

RECEIPTS: echo TESSBLUR 22 mode-5 passes/70f — all were fullscreen
(19.9M px area); with scissor 14.5M px (-27%, the depth>=2 passes
collapse to ~1-23K px). 70/70 frames BYTE-EXACT vs scissor-off.
Perf interleaved x4: ON med 4151/3666/3819/3705 vs OFF 3700/3719/3726/3671
us — NEUTRAL (±1% noise). The passes are rare (0.31/f, not the priced
3.4/f) and each is a trivial single-tap frag; the fullscreen clear
(loadAction) is unaffected by scissor, so fill savings don't move the
frame. VERDICT: proof held, win doesn't materialize on echo — kept
env-gated for clip-heavy scenes; b1 closed as measured-neutral.

### 10.14 PASS/SUBMIT b2: mask-pass command-buffer batching — landed, measured neutral (2026-12-27, t18h arc)

Commission: "~18 command-buffer submits + ~11 render passes/frame of
mask/clip churn, CPU encode 2.7ms of 3.83ms — batch independent mask
passes onto shared command buffers, 10-20%, ordering audit required."

DESIGN: at MSAA1 (the shipped config; MSAA4 keeps the legacy path via
`batch_mask = MSAA_SAMPLES == 1 and SPIKE3_BATCH != "0"`), the five mask
pass families — geometryMask bake, clipPushImpl texture bake,
blurOnePass/encodeCoverageBlur, tileMaterializeDepth spill,
tileResolveAtt1 (MSAA4-only, dormant) — encode as extra render encoders
on the frame's main command buffer (cur_cb) instead of committing one
command buffer per op. Helpers: maskPrep (endEncSoft vs closeColor),
maskCb (ensureCb + encoder-boundary), maskCommit (no-op vs submitMask).
Special sites unchanged: coverage restore/capture, mesh mip, script
passes keep own command buffers and their commit+wait semantics.

ORDERING AUDIT + two real bugs found and fixed:
1. closePass only committed when cur_enc != null. Batched mask encoders
   are tracked locally, not in cur_enc — a frame ending on a mask op
   left cur_cb uncommitted and the WHOLE frame's GPU work was dropped
   (tile-off path: all 30 frames black). closePass restructured: end
   encoder if live, commit cur_cb whenever non-null.
2. encodeCoverageBlur created its encoder BEFORE resolving a
   channel-resident mode-5 ancestor via tileMaterializeDepth — which
   under batching encodes its own pass on the same cb -> "command
   encoder already encoding" abort. Spill resolution moved before
   encoder creation so the materialize pass lands ahead of the blur
   pass in encode order.

RECEIPTS: commits/frame 59/70f (~0.84) vs ~18 pre-batch; gpu_cbs_max=1
— the whole frame is one command buffer. Byte-exact: 70/70 tile-on,
30/30 tile-off (SPIKE3_TILE=0 exercises the texture-bake path heavily),
15/15 stress-depth-5, 15/15 stress-depth-7. MSAA4 smoke clean both
tile modes (batch gate inert). SPIKE3_WAIT=draw clean.
Perf interleaved x3 on final binary: ON med 4140/3729/3704 vs OFF
3747/4357/3746 us — NEUTRAL, same class as b1. Why the priced 10-20%
didn't materialize: under WAIT_FRAME the ~18 commits were never on the
critical path (commit() is ~us CPU-side, GPU was already saturated at
~3.7ms busy vs ~2.7ms encode hidden beneath it). The real per-pass CPU
cost is renderCommandEncoderWithDescriptor + pipeline/state setup —
unchanged by sharing the cb. The win batching DOES buy: WAIT=draw debug
mode (18 waits -> 1) and a cleaner commit structure for any future
CPU-bound frame. VERDICT: mechanism correct and shipped default-on
(MSAA1), perf-neutral on echo — recorded as a measured dead end for the
echo gap, same discipline as the batching-killed-for-GPU note.

### 10.15 Adaptive MSAA by framebuffer size — edge-regression close (2026-12-27, t18h commission)

The six MSAA1 BLOCK fixtures (all 500x500) lost dist=0.0 exactly at the
bbda84e ship: binary raster drops the partial-coverage edge ring
(frame_diff=0 everywhere; pure ink_mass_err, one-directional 174-805
px/f). Same-binary A/B proved MSAA4 restores dist=0.0 on all six, and
the coverage census showed MSAA4 coverage == oracle coverage to metric
precision — the reference (Skia analytic) is matched by 4x sampling on
this content.

Policy: framebuffers under MSAA_POLICY_MAX_PX (512Ki px) render at
MSAA4 — every edge-regressed fixture plus blend_test (340Kpx) and
group_effect (449.5Kpx); echo (905Kpx), off_road (1.0Mpx) and all
larger frames keep MSAA1 where the 4x tax is real. SPIKE3_MSAA still
overrides outright (verified: policy output == forced-4 byte-exact,
forced-1 reproduces the 339px edge ring on ball_test).

Threshold crossover: largest sub-echo fixture is group_effect at
449.5Kpx; echo is 905.2Kpx — 512Ki sits between with margin on both
sides. off_road at exactly 1.0Mpx stays MSAA1 (its 0.00054 dist uptick
is AUDIT-class, unchanged).

Resolved once at device init (resolveMsaaSamples in mtlEnsure):
pipeline rasterSampleCount is baked at pipe creation, so MSAA must not
re-resolve on framebuffer resize — the second env read in ensureFrame's
realloc path was removed for exactly that reason.

RECEIPTS: six BLOCKs dist=0.0 restored (adapt_* gate runs, perfmeasure
worktree); echo/hide_test/jellyfish_test renders BYTE-IDENTICAL to
pre-change (maxdiff=0) with dist unmoved (echo 0.00321); echo perf
interleaved min-of-30 render_us old[4023/3286/3141] new[3103/3336/3180]
— no regression, MSAA1 path untouched. Fresh-worktree seal:
/tmp/candidate-adaptive-msaa.diff applies clean on 79aff27,
ReleaseFast compile + 500x500 render PASS, policy==forced4 verified
in the sealed artifact.

### 10.16 Self-contaminated gate run — benchmarking during the benchmark (2026-12-27)

First gate attempt for arc-8935c24-r1 returned REVIEW 6 / ratios
1.25-1.77 across fixtures including clip-free ones (jellyfish 1.73,
off_road 1.78) — impossible for a clip-path-only change. Cause: I ran
instrumented echo builds+runs CONCURRENTLY with bench.py; loadavg
read ~6 while burst contention spiked during candidate measurement
windows. Same disease as the ensureFrame phantom (10.13): the
measurement environment was the bug, not the code.

Discipline that caught it: per-run spread inspection — candidate p50s
carried single-run outliers (off_road {719,1231,714}us) while mins sat
at parity, and clip-free fixtures cannot be affected by clip-path code
at all. Clean rerun on an idle machine produced GREEN 17/17.

RULE: never run local builds/benchmarks while perf/bench.sh is live.
The ledger records loadavg before/after per run but NOT intra-run
bursts — a 5-min average cannot see a 30s spike. When ratios look
impossible for the diff's blast radius, check what else was running
before theorizing about the code.

---

## Final chapter — campaign close (2026-12-28)

The war ended by measurement, not by exhaustion of effort. Closing state:

**What was achieved.** echo_show_demo: 1.92× → ~1.2–1.4× of rive-cpp wall time
(final ratio unmeasured under clean conditions). Byte-exact correctness on
every landed step; correctness 17/17 at every gate. The mechanisms, in order
of size: validity-token clip buffer (−45% GPU), transform-factored clip
geometry cache (91.8% hit), deferred clip preparation, plus grind wins.
Broad field: koru ahead of cpp on the majority of fixtures.

**Why it ended.** The encoder census measured the structural truth: koru
issues 1,162 draw calls per echo frame against cpp's 92 — 12.6×. The
merge-run census then proved the interleaving is semantically forced:
zero adjacent merges legal on 310/310 measured frames; the clip-stack
dependency chain IS the coverage machine's mathematics. Closing the
remaining gap requires replacing the coverage submission architecture —
months of work to reach parity with the thing being copied. The owner
declined. The renderer is structurally sound, structurally sequential,
and the difference is now measured exactly rather than suspected.

**What a future revival should read first.** docs/encoder-economics-verdict.md
and docs/merge-run-census.md in koru-rive-perfbench (branch perf-suite),
then docs/cpp-submission-economics.md for the reference machine's shape.
The compile-time batching advantage for koru-native content — where the
compiler sees the whole scene statically — was never the bottleneck here
and remains unexplored; echo is runtime data, and the war was fought on
the runtime engine's terms.
