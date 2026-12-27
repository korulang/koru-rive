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
