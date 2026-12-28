# C++ renderer submission economics on Metal

Source audit of `rive-cpp` at `ab3125064f8e0c81c3c4096c6781f94343745d4a`, using the working files. The local edit at `src/artboard.cpp:3483-3493` broadens the visitor branch. The trace below follows ordinary drawing with no visitor. The Echo inputs and wall times come from the question. I did not run a frame, inspect the competing implementation or verify which binary or options produced 1.95 ms.

**The useful unit for estimating CPU work changes three times.** Count effective clip writes, then path preparation and subpasses, then contiguous Metal batches. A clip push can produce zero writes. One push of an ancestor can lead to many writes. Hundreds of path records can share a single indexed draw. The C++ renderer still does per-path CPU geometry work, including on a warm frame.

All citations are relative to `rive-cpp/`. Bare implementation filenames live under `renderer/src/`, including `metal/` and `shaders/`. Bare public headers live under `renderer/include/rive/renderer/`. Local headers are marked `renderer/src/`. Snippets are verbatim ranges from this checkout.

**Mode assumption.** Apple Silicon Mac, framebuffer reads enabled, no MSAA, raster ordering enabled, ordinary frame options, successful pipelines and a nonempty target. Metal ties raster ordering to programmable blending and enables clip scissoring. Nonzero MSAA requests depth/stencil first. Otherwise special clockwise modes require supporting features, then raster ordering wins over atomics. A clockwise *fill rule* alone does not select clockwise interlock mode. See `metal/render_context_metal_impl.mm:610-641`, `render_context.cpp:395-439`, `draw.cpp:1012-1049`. Counts below are for raster ordering unless qualified. For the shader linkage see `shaders/metal/generate_draw_combinations.py:94-106` and `shaders/metal/tessellate.metal:6-12`. The generator selects the mesh fragment shader for atlas blits and the raster-order path fragment shader for ordinary paths.

## 1. Clip push, pop and first use

### What reaches the renderer

1. Root `Artboard::draw` normally calls `drawContent`. It can save, transform and clip to the artboard’s local path before walking the drawable list, and restores afterward. Nested content may use a bitmap under `RIVE_CANVAS`. See `src/artboard.cpp:3176-3194,3290-3310,3311-3389`.
2. `drawDrawableRange` walks via `prev`, tracks empty clip depth, skips suppressed drawables and queues starts. An end before a drawable cancels the pending start. Otherwise it drains the pending vector in order. An artboard boundary clip bypasses this queue. See `src/artboard.cpp:3416-3462,3483-3495`.
3. The clipping shape already assembled world or effect-adjusted fill paths when path, world transform or slicer dirt required it. The visible start saves if requested, retrieves a render path and calls `clipPath`. The end restores if appropriate. First acquisition can create a render path and copy raw verbs. A dirty one rewinds and adds the raw path again. A clean one returns the retained object. Charge these costs separately from tessellation. See `src/shapes/clipping_shape.cpp:13-46,58-78,220-276`, `src/shapes/paint/shape_paint_path.cpp:57-80`.
4. Each shape can have several qualifying paints or none. The ordinary paint call reaches `renderer->drawPath` through `src/shapes/shape.cpp:157-184` and `src/shapes/paint/shape_paint.cpp:241-289`. A traversal count of shapes, a count of renderer callbacks and a count of visible paths are different quantities.

`src/shapes/clipping_shape.cpp:19-33`

```cpp
  if (needsSaveOperation)
  {

    renderer->save();
  }
  if (m_clippingShape)
  {
    ShapePaintPath* path = m_clippingShape->path();
    if (!path)
    {
      return;
    }
    RenderPath* renderPath = path->renderPath(m_clippingShape);
    renderer->clipPath(renderPath);
  }
```

### What a push actually does

`save` copies the top RenderState by value. `restore` pops that vector only. State includes transform, modulation, active clip height, combined pixel bounds, one analytic rectangle with its transform, rounded bounds, inverse pointer and epoch. The separate clip vector retains its inactive suffix. No pop command, tessellation, mask copy or ID release occurs on restore. See `rive_renderer.hpp:158-174,215-232`, `rive_renderer.cpp:135-150,690-759`.

* Empty overall bounds short-circuit. Empty raw paths empty the clip. The rectangle recognizer checks move plus three lines, closure/repeated points and opposite corners. With rectangle support it keeps one rectangle in its own coordinate system. For an additional rectangle, transform to the first space if compatible, intersect, map back to pixel bounds, intersect the running bounds and allocate a normalized inverse in the frame arena. Incompatible relative axes fall through to a path. A rotated first rectangle is possible. This is analytic edge coverage, separate from integer hardware scissoring. No clip path draw or ID for a successful rectangle. See `rive_renderer.cpp:23-61,478-507,531-630`, `render_context.cpp:484-489`, `gpu.cpp:1008-1027`, `render_context.hpp:370-375`.
* General path, nonempty local bounds. Compare the slot at the current height by optional stroke parameters, exact matrix, raw mutation ID, fill rule, feather and force-closed flag. On a hit reuse its bounds and re-intersect. On a miss compute pixel bounds, reject empty intersections, discard the old suffix and append a retained path reference, local and pixel bounds, matrix, mutation ID, fill rule, stroke, feather, closure and initially zero ID/epoch. Increment the active height only for a live intersection. There is no global search for equal geometry. Noncentered stroke clips can expand into two clips and an inverted path. See `rive_renderer.cpp:84-129,632-759`.
* Bounds and coarse area are lazy. A dirty mutation ID costs an atomic increment once when requested. This is separate from clip ID allocation. On a bounds miss translation/axis scale maps the local box, while rotation/skew maps all raw points. A first bounds calculation, rebuilding a dirty render path, dropping a long suffix or growing a vector can make a push appreciably more expensive than a warm slot hit. See `rive_render_path.cpp:127-163,515-547`.

`renderer/src/rive_renderer.cpp:93-103`

```cpp
  matrix = matrix_;
  rawPathMutationID = path_->getRawPathMutationID();
  pathBounds = path_->getBounds();
  path = ref_rcp(path_);
  fillRule = fillRule_;
  clipID = 0; // This gets initialized lazily.
  clipEpoch = 0;
  pixelBounds = pixelBounds_;
  stroke = stroke_;
  feather = feather_;
  forceClosed = forceClosed_;
```

### What the next draw pays

`drawPath` performs early validity, visibility and determinant checks. It constructs the **consumer** PathDraw before `applyClip` performs its final intersection. This can pay for consumer geometry that is subsequently rejected. A clip update itself is deferred until a draw survives that intersection. See `rive_renderer.cpp:221-258,441-475,1034-1083,1168-1198`, `draw.hpp:123-132`.

A stale rectangle inverse is remade. For nonzero height and nonzero current content, scan active slots from the top downward for the context’s single currently represented ID **and epoch**. A top hit costs one comparison pair. A miss can scan the whole active depth. Zero content skips the search. A matching ancestor permits writing only the missing suffix. An unmatched stack starts at its root.

`renderer/src/rive_renderer.cpp:1202-1215`

```cpp
  size_t clipIdxCurrentlyInClipBuffer = -1; // i.e., "none".
  if (m_context->getClipContentID() != 0)
  {
    for (size_t i = clipStackHeight - 1; i != -1; --i)
    {
      // An ID from an earlier epoch names another flush's clip.
      if (m_clipStack[i].clipID == m_context->getClipContentID() &&
          m_clipStack[i].clipEpoch == m_context->clipEpoch())
      {
        clipIdxCurrentlyInClipBuffer = i;
        break;
      }
    }
  }
```

For every missing level, construct clip-update paint with the outer ID, propagate stroke/feather/closure, call the ordinary `PathDraw::Make` with the saved matrix and bounds, then allocate a fresh ID. Release builds use supplied bounds, debug builds recompute and check. This is where clip fan analysis or eligible interior triangulation occurs. The update and consumer are queued together, parent first. The consumer receives the last ID and the context tracks it even before GPU execution. No stack at all leaves the old content available for later reuse. See `rive_renderer.cpp:1217-1259,1283-1351,1374-1382`, `draw.cpp:730-753,821-939`.

**Concrete trace.** Push oval A, draw X then Y, push oval B, draw Z, restore B, draw W under A. With all visible in a fresh flush, recording produces A₁, X₁, Y₁, B₂(parent 1), Z₂, A₃, W₃. B replaced the current content. A must be drawn again even though its slot survived. If instead B is immediately re-pushed unchanged after restoring it, before W, B₂ can still match. If B never has a surviving reader it costs no update. A sequence of siblings under a shared ancestor can repeatedly rebuild that ancestor. These are recording dependencies, subject to spatially safe ordering in §3.

### ID, coverage and lifetime

`renderer/src/render_context.cpp:515-522`

```cpp
  if (m_clips.size() < m_ctx->m_maxPathID) // maxClipID == maxPathID.
  {
    m_clips.emplace_back(contentBounds, parentClipID, tightenedBounds);
    assert(m_ctx->m_clipContentID != m_clips.size());
    return math::lossless_numeric_cast<uint32_t>(m_clips.size());
  }
  return 0; // There are no available clip IDs. The caller should flush and
            // try again.
```

One capacity check, an amortized constant-time vector append and a one-based size conversion. Lookup uses index ID−1. Each ClipInfo stores parent, original content bounds, tightened bounds initially limited by parent or screen, and an initially negative read-union box. Each rewrite needs independent read bounds. No ID hash, search, per-pixel CPU array or free list. See `render_context.hpp:636-665,981`, `render_context.cpp:497-531`, `rive_renderer.cpp:1301-1345`.

* Limit = floor(31743 / granularity) − 1023 − 1, or **30,719** at default 1 and **2,943** at 8 on the indicated older devices. Path and clip counters share a ceiling but have separate sequences. Each clip path also consumes a path record. Zero means no clip or allocation failure. See `gpu.hpp:82-102,234`, `render_context.cpp:146-149,349-350,3313-3328`, `metal/render_context_metal_impl.mm:610-619`, `shaders/common.glsl:177-182`.
* Logical split clears current content, increments epoch and appends a fresh LogicalFlush. Final flush also clears and advances, later rewinding the first flush and recycling frame storage. IDs restart from one, never on restore. Copying a stack to a second renderer resets its IDs. See `render_context.cpp:316-328,800-829,1102-1125`, `rive_renderer.cpp:152-181`. The stale-ID collision is explicitly exercised in `tests/unit_tests/renderer/copy_clip_test.cpp:119-146`.
* Failed ID or resource allocation gets one retry after a logical split. The temporary vector clears on scope exit, and the consumer is reclaimed on failed push. Two failed attempts log and drop the draw. This is not a general transactional allocator. The pending atlas pointer caveat is explicit in `render_context.cpp:591-605`. See `rive_renderer.cpp:1046-1105`.

On Metal the raster-order pass clears shared R32Uint clip and coverage attachments and has scratch color. Each is discarded at pass end. There is no attachment per level. Path records pack the outer ID for updates or active ID for readers in the high 16 bits, plus a replacement ID for updates. The vertex shader encodes half IDs, negating the update ID. The separate path ID tags winding coverage so a different path starts at zero without clearing between paths. See `metal/render_context_metal_impl.mm:907-915,2211-2237`, `gpu.cpp:1235-1250,1287-1292`, `shaders/draw_path.vert:162-191,243-249`, `shaders/draw_raster_order_path.frag:38-83`.

On a nested first hit the shader takes matching parent coverage or zero and saves it in scratch for overlapping subsequent hits. Last, nonoverlapping interior triangles need no new stash. The intersection uses **minimum**, and a reader requires exact ID equality. Rectangle coverage further clamps the result. See `shaders/draw_raster_order_path.frag:85-160`.

`renderer/src/shaders/draw_raster_order_path.frag:127-132`

```glsl
        coverage = min(coverage, outerClipCoverage);
      }
    }
    #endif // @ENABLE_NESTED_CLIPPING
    PLS_STOREUI(clipBuffer, packHalf2x16(make_half2(coverage, clipID)));
    PLS_PRESERVE_4F(colorBuffer);
```

`renderer/src/shaders/draw_raster_order_path.frag:147-150`

```glsl
        half2 clipData = unpackHalf2x16(PLS_LOADUI(clipBuffer));
        half clipContentID = clipData.g;
        coverage = (clipContentID == clipID) ? min(clipData.r, coverage)
                                             : make_half(.0);
```

Depth/stencil and clockwise-atomic have different economics. They can clear previous clips, clockwise-atomic inverts nested paths and depth/stencil can insert intersection resets. Do not count those operations in the raster-order case. See `rive_renderer.cpp:1223-1241,1264-1281,1353-1372`.

## 2. Fixed cost of a solid path in a clip

**Zero immediate Metal calls per renderer draw. Six encoder calls per ordinary solid-only patch batch, plus a scissor call when it changes.** The first scissor is forced. A path extending an existing compatible range adds zero encoder messages. A new isolated fan batch costs one indexed draw. A newly required clip may merge with it or produce additional batches. These counts exclude pipeline lookup, command-buffer encoder creation, common bindings, endEncoding, wireframe and optional passes. See `metal/render_context_metal_impl.mm:2250-2285,2315-2374,2392-2465`.

| Raster-order main batch | Sampler | Pipeline | Vertex buffer | Cull | Vertex bytes | Fragment bytes | Draw |
|---|---:|---:|---:|---:|---:|---:|---|
| Fan, center-AA fan or outer curves | 1 | 1 | 1 | 1 | 1 × 4 B | 0 | 1 indexed, instanced |
| Interior triangles or atlas blits | 1 | 1 | 1 | 1 | 0 | 0 | 1 nonindexed |

The no-image branch still sets the bilinear clamp sampler. An image-bearing batch also binds its texture. A pipeline is looked up per batch. Even repeated state is set again in the switch. Base instance is passed as bytes for Apple Family 2 compatibility. The fragment bytes at `metal/render_context_metal_impl.mm:1661-1680` belong to a depth/stencil color-buffer setup.

`renderer/src/metal/render_context_metal_impl.mm:2433-2448`

```objcpp
        [encoder setRenderPipelineState:drawPipelineState];
        [encoder setVertexBuffer:m_pathPatchVertexBuffer offset:0 atIndex:0];
        [encoder setCullMode:MTLCullModeBack];
        // Don't use baseInstance in order to run on Apple GPU Family 2.
        // TODO: Use baseInstance instead once we deprecate Apple2.
        uint32_t baseInstance = batch.baseElement();
        [encoder
            setVertexBytes:&baseInstance
                    length:sizeof(uint32_t)
                   atIndex:METAL_BUFFER_IDX(DRAW_ARGUMENTS_UNIFORM_BUFFER_IDX)];
        [encoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                            indexCount:batch.indexCountPerInstance
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:m_pathPatchIndexBuffer
                     indexBufferOffset:batch.baseIndex * sizeof(uint16_t)
                         instanceCount:batch.elementCount()];
```

The common main encoder for paths with contours binds one viewport, two uniform-buffer bindings, five textures and three vertex storage buffers (path, paint auxiliary, contour), **11 setup calls** under these assumptions. The per-path matrix, paint, clip and radii reside in indexed records. The frame maps each required stream, writes many records, then unmaps before backend submission. See `metal/render_context_metal_impl.mm:1596-1660`, `render_context.cpp:1044-1049,1083-1095,3087-3173,3313-3349`, `gpu.cpp:1235-1296`.

### When one more path extends a batch

The renderer’s temporary clip-plus-consumer vector, a logical flush, a sorted pass record, a low-level DrawBatch and a Metal encoder are five different units. The merger looks only at the **tail** after ordering.

* Permitted low-level type, no blocking pseudo-barrier, same actual DrawType. Regular fans, center-AA fans, outer curves, triangle interiors and atlas blits form distinct types. Generic image rect/mesh and initialize/resolve cannot merge here. Some depth/stencil types can carry lists of ranges. See `render_context.cpp:4112-4166`, `draw.cpp:2413-2441`.
* Compatible miscellaneous shader flags. Raster-order clockwise fills use their own flag. Ignore that bit when either side lacks all fill bits, permitting strokes. Image paints with two non-null textures require identical texture and sampler. A null side is compatible. Optional scissor rectangles must compare equal on Metal. See `render_context.cpp:4026-4034,4168-4208,4467-4483`.
* The element interval must touch the tail before or after for ordinary patches/triangles. Otherwise start another batch. Depth/stencil list-capable types can append a range. Fan base and count divide tessellation locations and counts by eight. Instances count patches, not paths. See `render_context.cpp:3711-3738,4484-4545`, `gpu.hpp:605`.

`renderer/src/render_context.cpp:4468-4482`

```cpp
  if (drawTypeIsBatchable(drawType, m_pendingBarriers) && !m_drawList.empty())
  {
    DrawBatch* currentBatch = m_drawList.tail();
    if (currentBatch->drawType == drawType &&
        canCombineShaderMiscFlags(
            currentBatch,
            drawContents,
            shaderMiscFlags) &&
        canCombineDrawImages(
            currentBatch->imageTexture,
            draw->imageTexture(),
            currentBatch->imageSampler,
            draw->imageSampler()) &&
        (!m_ctx->platformFeatures().supportsClipScissor ||
         currentBatch->scissorRect == draw->scissorRect()))
```

`renderer/src/render_context.cpp:4491-4498`

```cpp
        if (elementRangeTail->base +
                (elementRangeTail->count << elementStrideLog2) ==
            baseElement)
        {
          // Splice immediately after elementRangeTail.
          batch = currentBatch;
          elementRangeTail->count += elementCount;
        }
```

Flags and contents are unioned, with feature masking. Clipping, nested clipping, analytic rectangle, even-odd and direct feather features can be enabled for a batch. A change of solid color, transform, clip ID or even draw group alone does not mandate a raster-order split. Clip update and reader can share compatible patches. Scissor differences frequently defeat that opportunity. The special clip-only flags are for clockwise modes. See `render_context.cpp:4045-4072,4409-4428,4554-4592,2089-2093`.

### Frame accounting

For path-only raster ordering, sum over logical flushes. Let P count main patch batches, T main interior triangle batches, B main atlas-blit batches, A offscreen atlas batches, S changes of effective main scissor including the first. Let G and V be indicators for a gradient-span draw and a tessellation-span draw. Assume no manual resolve.

| Quantity per flush | Calls |
|---|---:|
| Main batch-loop encoder messages for image-free paths | 6P + 5(T+B) + S |
| Literal Metal drawIndexedPrimitives | P + A + V |
| Literal Metal drawPrimitives | T + B + G |
| Total draw commands | P + T + B + A + V + G |

Gradient spans share a strip draw. All tessellation spans, including clips and atlas geometry, share one indexed instanced draw when present. Atlas and main execute separately. One ordinary all-fan frame with compatible ranges, no gradients and no atlas can use **two indexed draws and zero literal drawPrimitives**. With 200 visible fans and 184 effective fan updates, each incompatible with its neighbor, the same restricted model gives 385 indexed calls including tessellation. Neither is a prediction of the observed Echo frame. See `metal/render_context_metal_impl.mm:1894-1911,1935-1966,2037-2085,2426-2466`, `render_context.cpp:2392-2411`.

## 3. LogicalFlush and the seven-field key

The implementation is nested in `render_context.hpp:631-752,939-1020` and `render_context.cpp`. There is no separate logical_flush translation unit in this tree.

### Recording, capacity and layout

1. **Immediate.** Make a draw in the per-frame allocator, select coverage, compute bounds, choose and analyze geometry, count resources, apply clip and form the temporary group. `pushDraws` vector-adds resource counters, checks limits, counts prepasses/subpasses and calls each draw’s resource allocator, including gradients and atlas packing. Successful admission moves ownership into the flush, ORs contents and commits counters. See `render_context.hpp:370-375,678-710`, `draw.cpp:821-939,1944-2005,2033-2065`, `render_context.cpp:540-621`.
2. **Split conditions.** Path and clip IDs as in §1, 65,535 contours, combined midpoint and outer vertices above 2048² minus initial, between-type and trailing padding, pass-count gate, failed gradient/atlas/coverage allocation or an explicit logical flush. See `gpu.hpp:106-115`, `render_context.cpp:47-68,562-605,621-714,745-755,785-812`. The pass guard checks **non-raster-order** frames only, yet the sorted branch asserts ≤32,767 even for scissored raster ordering and iterates signed 16-bit indices. A port should enforce the limit whenever sorting. This distinction is immaterial at 384 passes.
3. **Deferred.** A split appends a description without GPU work. Final flush ends controller accounting, lays out all descriptions, sizes streams and shared textures, maps once per needed buffer kind, writes every flush, unmaps, dispatches each descriptor in order, then rewinds and recycles. A batch break does not trigger this process. See `render_context.cpp:800-870,1040-1125,1208-1238,1365,1461-1466,2573-2622`.

`renderer/src/render_context.cpp:804-811`

```cpp
  // Reset clipping state after every logical flush because the clip buffer is
  // not preserved between render passes.
  m_clipContentID = 0;
  ++m_clipEpoch;

  // Don't issue any GPU commands between logical flushes. Instead, build up a
  // list of flushes that we will submit all at once at the end of the frame.
  m_logicalFlushes.emplace_back(new LogicalFlush(this));
```

4. **Bounds before keys.** Reverse walk the draws. Each reader unions its clipped bounds into its clip. At an update intersect the initial write box with that read union, then propagate the result as a read of the parent. Accumulate combined target bounds using tightened updates on scissor-capable platforms. This reduces raster area and potentially false dependencies, while the CPU has already prepared the geometry. See `render_context.cpp:2641-2713`.

### Ordering algorithm

Metal sets `supportsClipScissor = true` at `metal/render_context_metal_impl.mm:639`. Thus the following direct-order branch is **skipped on Metal**, including raster ordering.

`renderer/src/render_context.cpp:1662-1683`

```cpp
  if (!platformFeatures.supportsClipScissor &&
      m_ctx->frameInterlockMode() == gpu::InterlockMode::rasterOrdering)
  {
    for (const DrawUniquePtr& draw : m_draws)
    {
      // TODO: We don't currently support a front-to-back prepass in
      // rasterOrdering mode. If we decide to support this, we will either
      // need to walk the draws backwards here, or, more likely, start
      // sorting and re-ordering in rasterOrdering mode as well.
      assert(draw->prepassCount() == 0);
      assert(draw->subpassCount() > 0);
      for (int i = 0; i < draw->subpassCount(); ++i)
      {
        // Non-depthStencil draws don't use zIndex.
        assert(m_ctx->frameInterlockMode() != gpu::InterlockMode::depthStencil);
        draw->pushToRenderContext(this, i, /*zIndex =*/0);
      }
    }
  }
  else
  {
    assert(m_drawPassCount <= kMaxReorderedDrawPassCount);
```

**Build spatial dependencies in original order.** Reset a disjoint IntersectionBoard, zero overlap masks, clear scissor interning and group metadata. Start with actual draw bounds. For a clipped draw intersect any clipping bounds with tightened ID bounds. Only if the clip fails to contain the on-screen part of the draw, intern the uint16 box, attach the scissor and substitute that box for dependency testing. ID zero means absent. Expand each finite side by one pixel, protecting extreme sentinels. Clockwise-atomic clip updates instead occupy the whole screen. See `render_context.cpp:89-100,1732-1746,1781-1789,1823-1907`.

The board clamps to the viewport, finds every touched 255×255 tile using exclusive right/bottom minus one, queries maximum intersecting layer, then assigns base = max + 1. Store top = base + layers − 1 in every touched tile. A full-tile covering insert can replace earlier detail with a baseline. Partial bounds are packed in groups of eight. Cost depends on tile visits and retained rectangle tests. Sharing a tile alone does not imply overlap. See `renderer/src/intersection_board.hpp:39-40,116-136`, `intersection_board.cpp:113-142,516-574,770-785,828-855,880-903`.

Normally reserve max(prepasses, subpasses) layers, one per ordinal, and OR contents into the base group. The depth/stencil destination-blend case without advanced KHR support reserves one layer to avoid losing MSAA across a copy. It uses combined contents for every ordinal so higher-priority contents bits cannot permute the passes. See `render_context.cpp:1791-1819,1909-1961`. A seven-layer rectangle followed by one touching its interior starts the latter at eight, as in `tests/unit_tests/renderer/intersection_board_test.cpp:337-352`.

**Pack one signed key per pass.** The builder walks the declaration backward, assigning masks and shifts from bit zero. It ORs masked values. The seven widths sum to 63. Bit 63 is reserved for the sign. See `renderer/src/sort_key_builder.hpp:99-133,137-162,186-205`, `render_context.cpp:1748-1779,1923-1979`.

| Priority | Field | Bits | Source and effect on positive keys |
|---:|---|---|---|
| 1 | drawGroup | 62–48 (15) | Base + ordinal or shared base. Earlier overlapping work wins before any state grouping. |
| 2 | drawType | 47–45 (3) | High-level Draw::Type in order path, imageRect, imageMesh, stencilClipReset. A fan and a blit may both sort as path. |
| 3 | textureHash | 44–31 (14) | Low bits of texture resource hash or zero. Truncation explicitly allowed. Real binding comparison still required. |
| 4 | scissorID | 30–16 (15) | Zero then first-seen interned rectangle numbers. This is not the clip ID. |
| 5 | blendMode | 15–12 (4) | Converted PLS blend mode, not raw application enum. |
| 6 | drawContents | 11–3 (9) | Per signed subpass or combined contents in shared-layer case. |
| 7 | subpassIndex | 2–0 (3) | Nonnegative ordinal i. Sign of whole key distinguishes phase. |

Contents bits low to high are opaquePaint, featheredFill, stroke, clockwiseFill, nonZeroFill, evenOddFill, activeClip, advancedBlend, clipUpdate. See `draw.hpp:39-45`, `gpu.hpp:1426-1442`, `draw.cpp:1012-1050`. A clip update sorts late only among disjoint peers sharing higher fields. Spatial dependencies protect its consumers.

`renderer/src/render_context.cpp:1748-1779`

```cpp
    static constexpr SortKeyBuilder keyBuilder{
        // Our top priority in re-ordering is to group non-overlapping draws
        // together, in order to maximize batching while preserving
        // correctness.
        {.entry = SortEntry::drawGroup, .bitCount = 15},

        // Within sub-groups of non-overlapping draws, sort similar draw
        // types together.
        {.entry = SortEntry::drawType, .bitCount = 3},

        // Within sub-groups of matching draw type, sort by texture binding.
        {.entry = SortEntry::textureHash, .bitCount = 14},

        // It's less expensive to change the scissorID than texture, but
        // more expensive than the blend mode, so here's where it lives.
        {.entry = SortEntry::scissorID, .bitCount = 15},

        // If using KHR_blend_equation_advanced, we need a batching barrier
        // between draws with different blend modes. If not using
        // KHR_blend_equation_advanced, sorting by blend mode may still give
        // us better branching on the GPU.
        {.entry = SortEntry::blendMode, .bitCount = 4},

        // depthStencil mode draws strokes, fills, and even/odd with
        // different stencil settings.
        {.entry = SortEntry::drawContents, .bitCount = 9},

        // Finally, we need sorting by subpass. Without this, the
        // depthStencil subpasses (and maybe others) won't run in the
        // correct order when allSubpassesInSameDrawGroup was true.
        {.entry = SortEntry::subpassIndex, .bitCount = 3},
    };
```

`renderer/src/render_context.cpp:1927-1935`

```cpp
      const int64_t drawKeyCommon = keyBuilder.buildPartialKey({
          {SortEntry::blendMode,
           gpu::ConvertBlendModeToPLSBlendMode(draw->blendMode())},
          {SortEntry::drawType, draw->type()},
          {SortEntry::scissorID, scissorID},

          // The hash may lose bits in the key
          {SortEntry::textureHash, textureHash, ValidateKeyEntry::no},
      });
```

`renderer/src/render_context.cpp:1962-1978`

```cpp
        if (i < draw->prepassCount())
        {
          // Negating the key is an easy way to sort the prepasses
          // front-to-back, and before the subpasses.
          indirectDrawList.push_back({
              .sortKey = -subpassKey(-1 - i),
              // (because of course "-int16_t" is an "int".)
              .signedDrawIndex = static_cast<int16_t>(-drawIndex),
          });
        }
        if (i < draw->subpassCount())
        {
          indirectDrawList.push_back({
              .sortKey = subpassKey(i),
              .signedDrawIndex = drawIndex,
          });
        }
```

**Sort and decode.** Ascending std::sort on (signed key, signed original index). Negate the whole prepass key, reversing secondary priorities too. Negative prepasses run front-to-back before positive back-to-front work. Ties reverse original order for prepasses and retain it for main passes. Index zero is unambiguous because phase comes from the key. Consistent tie order keeps reused tessellation ranges contiguous. Recover the absolute index and fields, dispatch negative ordinal −1−i or positive i. Recover base by subtracting i unless shared. All passes of a draw receive base shifted toward the high bit of the 15-bit depth range. See `render_context.cpp:1981-2005,2148-2160,2191-2225`.

`renderer/src/render_context.cpp:2003-2005`

```cpp
          return a.sortKey != b.sortKey ? a.sortKey < b.sortKey
                                        : a.signedDrawIndex < b.signedDrawIndex;
        });
```

**Schedule barriers separately from ordering.** Compare adjacent signed keys under mode-specific masks. Initial barriers are handled separately. See `render_context.cpp:1486-1517,2007-2146,2232-2287,2346-2411`.

| Mode | Consequence |
|---|---|
| Raster ordering or clockwise | No key-difference barrier. Different groups can still merge in safe sequence. |
| Atomics | Initial PLS barrier and batch break, repeat on group change. Metal requests an initialization draw. Resolve at end. |
| Clockwise atomic | Phase transition for borrowed coverage, batch break on group change, track clip writes across groups for clip-read barriers. |
| Depth/stencil | Group changes break element ranges. Contents changes break batches, as can blend changes under advanced KHR. |

Destination-read barriers, when required, go at the first batch of a base group with advanced blend, keeping copies outside the group’s subpasses. The sorted loop calls `pushToRenderContext`, tolerates a null batch for zero output, attaches scissor and threads destination-read lists. The first path pass assigns a path ID and writes PathData/PaintAuxData. It is this **emission order** that makes ranges contiguous. A sort of already scattered buffer offsets would lose much of the benefit. See `render_context.cpp:2246-2328,3313-3349,4467-4529`, `draw.cpp:2159-2209`.

**Port check.** Record overlapping A then B plus distant C with A’s state. A and C can share group 1, B must remain later. If A reserves two layers, B starts at 3. Give A and C different scissors to force distinct batches despite a shared group. Conversely, two overlapping compatible fan draws in distinct raster-order groups can remain one Metal draw. A global material sort fails the first dependency. A mandatory batch break at every new group fails the last case.

## 4. What gets tessellated again

**Geometry animation normally repeats path preparation and GPU tessellation. Transform-only animation can reuse a local interior mesh.** A retained RenderPath is not proof that the renderer kept its last frame’s tessellation texture. The cache key depends on mutations, so rebuilding identical raw verbs can still lose reuse.

### Common midpoint fan

* At construction, count contours and cubic verbs, reserve contour and segment scratch, walk raw verbs and gather four-lane cubic blocks. Strokes can split cubics around inflections/cusps, retaining chop keys. Process four pieces at a time with transformed Wang counts. Ordinary fills additionally test whether a chord suffices. Count polar segments and joins where needed, round each contour to eight tessellation vertices, and allow doubled directions. Mirrored spans can share input. See `draw.cpp:597-669,1369-1515,1586-1717,1719-1810,1820-1908`.
* At flush, allocate a range and emit contour records and spans, including splits across texture rows. CPU work scales with visited verbs, pieces, joins, contours, span splits and output records. It need not generate one CPU triangle per final curve segment. See `draw.cpp:2159-2183,2463-2555,2556-2640`, `render_context.cpp:3392-3417,3473-3507,3537-3578,3626-3667`.

`renderer/src/render_context.cpp:3554-3563`

```cpp
    m_tessSpanData.set_back(
        pts,
        joinTangent,
        static_cast<float>(y),
        x0,
        x1,
        parametricSegmentCount,
        polarSegmentCount,
        joinSegmentCount,
        contourIDWithFlags);
```

* GPU work evaluates positions and tangents in a data texture, then reusable patch geometry connects them. The texture pass discards prior contents and uses one instance per span. It runs again on a fresh flush with spans. See `metal/render_context_metal_impl.mm:1910-1964,2432-2448`, `shaders/tessellate.glsl:305-325,410-448,570-622`, `gpu.hpp:605-611`.

`renderer/src/metal/render_context_metal_impl.mm:1957-1962`

```objcpp
    [tessEncoder drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                            indexCount:std::size(gpu::kTessSpanIndices)
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:m_tessSpanIndexBuffer
                     indexBufferOffset:0
                         instanceCount:desc.tessVertexSpanCount];
```

### Large fill exception and its cache

Only unstroked, unfeathered fills with no inkbleed override or additional outset enter the interior gate. This includes qualifying clip updates. Area is local bounding-box width × height × absolute transform determinant, before tightening to readers. Defaults require at least 512² px², at most 256 raw verbs and positive budget. Default **2 ms is a configurable budget for new interior builds**, not a frame estimate. See `draw.cpp:879-931`, `gpu.cpp:1740-1745`, `render_context.hpp:116-123`, `triangulation_controller.hpp:15-39,70-96`.

`renderer/src/draw.cpp:896-909`

```cpp
    if (triController.isEligible(triArea, triVerbCount))
    {
      triangulator = path->cachedTriangulator();
      if (triangulator != nullptr)
      {
        // A cached triangulation is free to reuse.
        triController.recordCacheHit();
      }
      else if (triController.admits(triArea, triVerbCount))
      {
        const double triStart = context->impl()->secondsNow();
        triangulator = path->createTriangulator(context->perFrameAllocator());
        triController.recordBuilt(context->impl()->secondsNow() - triStart);
      }
```

On a miss with finite budget, stop admitting once recorded construction time reaches budget. An in-progress build can cross it. Compare area / (n log₂ n) strictly against a persistent score threshold. Initial threshold 1, time EWMA weight 0.1, ±5% dead band, square-root adjustment clamped to 0.5–2 and bounded against observed admitted/rejected scores. Zero disables even hits, infinity keeps only hard guards. Eligible hits bypass the spent-budget check. Timing brackets construction only. See `triangulation_controller.cpp:13-46,49-126`, `triangulation_controller.hpp:119-142`, `render_context.cpp:462-463,825`.

The same raw mutation ID must reach **construction twice**. The first build lives in the frame allocator. The second builds again in a persistent path-owned allocator. Further eligible uses return that object. These can be requests in one frame. Stale storage resets on lookup after mutation. Repeatedly changing geometry requested only once per version never promotes. The cache holds local polygons and grout, independent of transform and fill rule. Per draw, handedness and winding still change, outer curves are counted and emitted, and polygons are filtered and written with the current path ID. See `rive_render_path.cpp:165-235`, `draw.cpp:1912-1942,2963-3020,3144-3199`, `render_context.cpp:3771-3807`, `tests/unit_tests/renderer/triangulation_cache_test.cpp:40-91`.

`renderer/src/rive_render_path.cpp:204-215`

```cpp
  const uint64_t mutationID = getRawPathMutationID();
  if (m_triangulatorFirstSightingMutationID != mutationID)
  {
    // First sighting of this geometry. It may never be drawn again -- an
    // animating path gets a fresh mutation ID every frame -- so build a
    // throwaway rather than committing storage that outlives the frame.
    m_triangulatorFirstSightingMutationID = mutationID;
    return perFrameAllocator.make<GrInnerFanTriangulator>(
        m_rawPath,
        getBounds(),
        &perFrameAllocator);
  }
```

`renderer/src/rive_render_path.cpp:228-234`

```cpp
    m_cachedTriangulator = m_triangulatorAllocator
                               ->make<GrInnerFanTriangulator>(
                                   m_rawPath,
                                   getBounds(),
                                   m_triangulatorAllocator.get());
    m_cachedTriangulatorMutationID = mutationID;
    return m_cachedTriangulator;
```

**Algorithm.** This is Rive’s adaptation of Skia Ganesh GrTriangulator, not Earcut. GrInnerFanTriangulator sweeps along the longer bounds dimension, preserves collinear vertices and collects breadcrumb/grout triangles. Inner contours use curve endpoints. Build a mesh, sort vertices, merge coincident ones, simplify intersections, tessellate to monotone polygons, then emit weighted triangles. Curved boundaries and grout remain separate. Raster-order PLS schedules outer patches then interiors, with no triangle batch if actual output is zero. See `gr_triangulator.cpp:1-12,464-502,750-864,2178-2199,2544-2572,2625-2648,2671-2727`, `renderer/src/gr_inner_fan_triangulator.hpp:19-60,99-125`, `draw.cpp:2041-2050,2173-2211`.

`renderer/src/gr_triangulator.cpp:2548-2567`

```cpp
  Comparator c(fDirection);
  VertexList mesh;
  this->contoursToMesh(contours, contourCnt, &mesh, c);
  TESS_LOG("\ninitial mesh:\n");
  DUMP_MESH(mesh);
  SortMesh(&mesh, c);
  TESS_LOG("\nsorted mesh:\n");
  DUMP_MESH(mesh);
  this->mergeCoincidentVertices(&mesh, c);
  TESS_LOG("\nsorted+merged mesh:\n");
  DUMP_MESH(mesh);
  auto result = this->simplify(&mesh, c);
  if (result == SimplifyResult::kFailed)
  {
    return {nullptr, false};
  }
  TESS_LOG("\nsimplified mesh:\n");
  DUMP_MESH(mesh);
  return this->tessellate(mesh, c);
}
```

**Per vertex.** The source provides a heuristic in input verbs, no calibrated ns/vertex. Intersections change the number of generated vertices, and cache hits avoid construction but retain output traversal. The fixed storage prices are useful. PathData is 64 B, PaintAuxData 128 B, ContourData 16 B, TessVertexSpan 64 B, TriangleVertex 12 B (float2 and packed weight/ID). For N paths, C contours, H emitted spans and J actual triangle vertices, budget **192N + 16C + 64H + 12J bytes** of record space before extra clear slots, alignment, uniform, gradient and other streams. Reserved space differs from bytes actually written. Metal maps shared ring-buffer contents directly. See `gpu.hpp:78-80,386-390,1913-1928,1960-2001,2009-2042,2052-2072,2093-2113`, `metal/render_context_metal_impl.mm:556-578`, `render_context.cpp:1219-1230,1635-1639`.

For a measured price, separate construction time per admitted input verb from emission time per actual output vertex. Report cache hits and misses separately. The controller’s tool counters expose construction seconds, builds and hits only (`triangulation_controller.hpp:98-115`). A single average over fans and interiors would mix GPU-generated samples with CPU-written vertices.

## 5. FeatherAtlas and direct feathers

### First identify the operation

Feather strength is a paint property. On dirt, `Feather::update` sets strength and may rebuild an inner path from a padded rectangle plus a reversed, offset source. An inner paint saves and clips to the original or effect path. Outer offsets can add transforms. Noncentered strokes have a separate clip-and-double-width path. A feather operation can therefore already account for both a draw and one of the clip pushes. See `src/shapes/paint/feather.cpp:39-102`, `src/shapes/paint/shape_paint.cpp:153-166,185-241,281-292`, `rive_renderer.cpp:260-347`.

### Two independent decisions

1. **Soften the fill geometry?** A nonzero feathered fill requires clockwise fill or the override. When authored strength f × maximum matrix scale s > 1, pass a softened copy into PathDraw::Make. Otherwise pass the original. Centered strokes skip this fill-specific step. The softened copy is chosen before final clipping and before the atlas decision. See `rive_renderer.cpp:441-475`.
2. **Where to evaluate coverage?** Local radius = 1.5f. Let R = 1.5fs in screen pixels. Atlas scale q = 16 / max(R,16). Nonzero feathers use the atlas if forced by platform, if depth/stencil, or if q ≤ 0.5. Ordinary Metal leaves the force flag false. Thus R ≥ 32, equivalently fs ≥ 21⅓, selects the atlas at half linear resolution or less. The source comment about quarter resolution refers to area at the threshold. Otherwise raster ordering uses direct PLS. See `include/rive/shapes/paint/paint_outset.hpp:36-50`, `gpu.cpp:2654-2662`, `gpu.hpp:163`, `draw.cpp:404-413,755-784`.

`renderer/src/draw.cpp:412-412`

```cpp
  return 16.f / fmaxf(featherRadius * matrixMaxScale, 16);
```

`renderer/src/draw.cpp:761-772`

```cpp
  if (paint->getFeather() != 0)
  {
    if (platformFeatures.alwaysFeatherToAtlas ||
        interlockMode == gpu::InterlockMode::depthStencil ||
        // Always switch to the atlas once we can render quarter-resultion.
        find_atlas_feather_scale_factor(
            featherRadiusFromFeather(paint->getFeather()),
            matrixMaxScale) <= .5f)
    {
      return CoverageType::featherAtlas;
    }
  }
```

At unit scale f=1 uses the original fill directly, f=8 uses a softened fill directly, f=32 uses a softened fill at atlas scale ⅓. A small depth/stencil feather can still be atlased at full resolution. Count these populations independently.

### CPU cost shared by both routes

The softened-copy lookup derives a rotation spacing from scaled feather, adjusts for large radii and clamps to π/2. The path keeps **one** last copy. The exact derived angle, fill rule and clean geometry must match. On a miss it can rewind an exclusively held copy, otherwise it builds new storage. Reserve four times input verbs and points, walk verbs, split cubics into convex pieces, bridge cusps with short lines, measure tangent rotation and chop at uniform rotation. Reusing storage saves allocation even when geometry changes. See `rive_render_path.cpp:330-490`, `tests/unit_tests/renderer/feather_softened_copy_test.cpp:149-175,212-244`.

`renderer/src/rive_render_path.cpp:363-368`

```cpp
  if (m_softenedCopy != nullptr && !(m_dirt & kSoftenedCopyDirt) &&
      m_softenedCopyRotation == rotationBetweenJoins &&
      m_softenedCopy->m_fillRule == m_fillRule)
  {
    return m_softenedCopy;
  }
```

Both routes still prepare midpoint fans, including expanded bounds, radius-dependent polar precision, stroke joins/caps or fill joins, segment counting and span output. Large feather polar radius is capped for counting, and parametric precision may relax. No interior triangulation. Direct fills use center-AA patches. Direct feather strokes use regular midpoint patches and can share them with compatible other work. The shader performs coverage evaluation, including feathered corners. See `draw.cpp:885-888,1295-1299,1379-1416,1479-1489,1733-1748,2419-2440`, `render_context.cpp:4045-4051`, `shaders/draw_path_common.glsl:716-784`, `shaders/draw_raster_order_path.frag:55-61`.

### Additional atlas costs and savings

* **Pack during admission.** Intersect expanded pixel bounds with viewport, without further active-clip tightening here. Ceil scaled width and height, request two pixels of padding each side, clamp padded extent to capacity. Store scale and translation, padded rectangle, and enable a private atlas scissor if viewport clipping changed the original bounds. Track maximum occupied extents and append a pending pointer. The default packing limit is min(platform max, 4096), enlarged per dimension for an oversized initial request. Failure resets the packer and causes logical retry. See `draw.cpp:1961-2005`, `render_context.hpp:414-419`, `render_context.cpp:725-783`.
* **Packing is variable CPU work.** Skyline scans candidates, tests adjacent segments for fit, minimizes y then segment width, inserts and trims the skyline. Fragmentation matters. Rewind resets packing and pending draws. The private, shader-readable single-level R16Float texture is resized as a shared resource and cleared before rendering. It is not a persistent cache of finished feather masks. See `sk_rectanizer_skyline.cpp:20-121`, `render_context.cpp:352-358,1461-1466,3015-3019`, `metal/render_context_metal_impl.mm:1270-1306,1992-2002`.
* **Write main first, execute atlas first.** The main sorted subpass is a six-vertex bounds rectangle carrying path ID, 72 B per blit. After path IDs and Z are known, scan pending draws four times, fills then strokes, unscissored before scissored. Emit each fan’s tessellation once into the shared stream. All unscissored fills form one patch run, likewise strokes. Each scissored item gets its own batch. See `draw.cpp:1143-1148,2401-2408,2443-2461`, `render_context.cpp:2480-2571,3809-3831`.

`renderer/src/render_context.cpp:2532-2546`

```cpp
          if (lastBatch == nullptr || scissored)
          {
            lastBatch = currentBatch++;
            *lastBatch = {
                lastBatch->scissor = scissored ? draw->featherAtlasScissor()
                                               : fullAtlasViewport,
                lastBatch->patchCount = patchCount,
                lastBatch->basePatch = basePatch,
            };
          }
          else
          {
            assert(lastBatch->basePatch + lastBatch->patchCount == basePatch);
            lastBatch->patchCount += patchCount;
          }
```

* **Encode.** One atlas render encoder per populated flush. With a nonempty class set cull and pipeline once, then per batch set scissor, set four-byte base patch and issue one indexed instanced draw. Fill uses no culling and additive signed coverage, stroke uses back culling and maximum. Main blits sample the atlas using path transform, clamp coverage and apply rectangle and clip ID tests. They merge separately under the main rules. See `metal/render_context_metal_impl.mm:223-245,1296-1306,2000-2085`, `shaders/render_atlas.glsl:36-45,65-74,240-253`, `shaders/draw_path_common.glsl:873-892`, `shaders/draw_mesh.frag:89-105,118-147`.

`renderer/src/metal/render_context_metal_impl.mm:2045-2058`

```objcpp
        const gpu::AtlasDrawBatch& fillBatch = desc.featherAtlasFillBatches[i];
        [atlasEncoder setScissorRect:make_scissor(fillBatch.scissor)];
        [atlasEncoder
            setVertexBytes:&fillBatch.basePatch
                    length:sizeof(uint32_t)
                   atIndex:METAL_BUFFER_IDX(DRAW_ARGUMENTS_UNIFORM_BUFFER_IDX)];
        [atlasEncoder
            drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                       indexCount:gpu::kMidpointFanCenterAAPatchIndexCount
                        indexType:MTLIndexTypeUInt16
                      indexBuffer:m_pathPatchIndexBuffer
                indexBufferOffset:gpu::kMidpointFanCenterAAPatchBaseIndex *
                                  sizeof(uint16_t)
                    instanceCount:fillBatch.patchCount];
```

For F atlas paths, let K be viewport-truncated paths and U the number of nonempty unscissored classes (0–2). **A = K + U** per flush. The atlas batch loop costs 3A messages plus two per present fill/stroke class, excluding common setup. For 108 all-visible atlas fills, one offscreen indexed draw can cover all of them. With all 108 cropped, expect 108 offscreen indexed draws in the same pass if they fit. Main blit count is independent of A.

## 6. Echo, with 200 draws, 184 clip pushes and 108 feather operations

**Working assumption for the arithmetic** — 200 visible paint draws including the 108 feathers, 184 renderer-level clip pushes, one logical flush, all paths, no gradient spans, no split or retry. If 108 are additional visible draws, replace 200 with 308. If they count effect callbacks or inner clips, first reconcile those events with actual paint draws. See `src/shapes/shape.cpp:157-184`, `src/shapes/paint/shape_paint.cpp:185-225,281-292`.

Let M be the number of materialized clip updates, I the number of paths using interior triangulation, F the atlas subset of the 108, and L the total number of slots examined when searching for current clip content. Then in this model:

* 184 pushes and their state restores, plus L comparisons, **M** ID allocations and **200 + M** admitted PathDraw records. Extra rejected consumers can still pay construction cost. M is the sum of missing suffix lengths on surviving draws, not bounded by 184. For example, hold one outer oval and visit 183 distinct sibling ovals with one reader each. Each sibling after the first finds the preceding child absent from its stack. That yields 183 outer writes and 183 child writes, **366 updates** for 184 pushes. Place the other 17 readers under existing children without changing clips. See `rive_renderer.cpp:1193-1245,1301-1382`.
* **200 + M + I** sorted pass entries in raster-order mode, with F atlas rectangles included. The offscreen atlas renders outside that pass count. Reverse bounds and board insertions operate on draws. Sorting costs O(Q log Q) comparisons for Q entries, plus tile tests, scissor lookup and essentially a linear emission walk over passes and geometry. See `draw.cpp:2033-2050,2401-2408`, `render_context.cpp:1823-1922,1981-2005,2191-2220,2480-2518`.
* With M=184 and I=0, 384 path/aux pairs reserve **72 KiB**, before contours, spans and padding. With F=108, add **648 triangle vertices or 7,776 B**, 108 packing attempts and 432 pending-list visits, plus the fan work. The atlas does not turn these 108 paths into 108 render passes. See `render_context.cpp:3313-3349,3809-3831,2494-2547` and §4.
* The 108 feathers incur between zero and 108 fill-softening requests in the ordinary single-paint case, and potentially fewer rebuilds than requests. A changing matrix scale can invalidate a copy even with the same raw verbs. Measure the angle-key hit rate, chopped piece count and direct/atlas split before assigning a cost. See `rive_renderer.cpp:441-475`, `rive_render_path.cpp:330-390`.

### Draw totals that are consistent with the source

These examples specify **post-sort runs**, which the operation counts alone do not provide. One tessellation pass is included in each. For the first two examples assume all 184 pushes resolve analytically, the unfeathered draws form one compatible run and the feathers form another. The last two assume M=184 and every main draw starts a new batch. All feathers are fills. No interior triangulation.

| Conditional workload | P | B | A | Indexed incl. tess | Nonindexed | Total |
|---|---:|---:|---:|---:|---:|---:|
| 92 ordinary + 108 direct, two main runs | 2 | 0 | 0 | 3 | 0 | 3 |
| 92 ordinary + 108 atlas, two main runs, no viewport cropping | 1 | 1 | 1 | 3 | 1 | 4 |
| 276 ordinary/update + 108 direct, fully split | 384 | 0 | 0 | 385 | 0 | 385 |
| 276 ordinary/update + 108 atlas, fully split, all atlas items cropped | 276 | 108 | 108 | 385 | 108 | 493 |

These are examples, not universal lower or upper bounds. Deep nesting alone predicts neither scissor changes nor fan compatibility. As an intermediate example, if a capture shows 40 patch batches, 12 blit batches, 3 atlas batches and 24 main scissor sets, the model predicts **56 draw commands** and **324 main-loop encoder messages** (6×40 + 5×12 + 24). Count main, tessellation and atlas encoders separately. See §2 and `metal/render_context_metal_impl.mm:1957-1964,2040-2085,2362-2374,2395-2465`.

### What should the CPU time be?

No absolute C++ microsecond estimate follows from those counts. The code defines which costs multiply. A usable frame model is the sum of traversal/dirty updates, clip-state operations and searches, path construction including rejected draws, geometry and cache misses, admission and packing, reverse bounds and scheduling, mapped emission, encoder setup and batch calls. Add host synchronization or GPU waits separately if the wall timer includes them. A measured wall delta cannot isolate those terms.

The supplied numbers imply the following **comparison budgets**, with no attribution to C++:

| Supplied category | Time/frame | Mean per reported operation |
|---|---:|---:|
| Clip pushes | 430–500 µs | 2.34–2.72 µs |
| Feather submissions | 580 µs | 5.37 µs |
| Draw glue | 200 µs | 0.417 µs over 480 |
| Tessellation | 300 µs | No vertex denominator supplied |

The wall difference is **850 µs**, about 30.4% of 2.8 ms. If the first three categories are exclusive, total 1,210–1,280 µs, and everything else costs exactly the same, matching the target would leave **360–430 µs combined** in those categories. That would require eliminating about 66–70% of them. Even completely removing the reported glue covers only 200 µs. With unchanged glue, clips plus feathers would have to fall to 160–230 µs combined. These are break-even calculations. Nested timers, different frame boundaries or overlapping CPU/GPU work invalidate the subtraction. No evidence here establishes that C++ actually spends those amounts.

### How to resolve the uncertainty with one matched trace

For the same warmed frame sequence, viewport, scale, interlock mode and timer boundaries, collect the following counters. These are proposed measurement sites, not tests run in this audit.

| Observation | Source site | What it distinguishes |
|---|---|---|
| Pending starts canceled, rectangle accepts, stack hits/misses, inspected levels, update IDs, retries | `src/artboard.cpp:3439-3461`, `rive_renderer.cpp:498-506,699-759,1203-1215,1332-1345` | Calls avoided versus repeated parent work |
| Fan input verbs, chops, spans, interior builds/hits and output vertices | `draw.cpp:1733-1773`, `triangulation_controller.hpp:98-115`, `render_context.cpp:2616-2622,3783-3806` | Geometry cost versus per-draw overhead |
| Softened returns, in-place rebuilds, atlas allocations, padded pixels, scissored classes | `rive_render_path.cpp:363-386`, `draw.cpp:1980-2004`, `render_context.cpp:2494-2569` | Avoided preprocessing versus shared passes |
| Logical flushes, keys, groups, distinct scissors, failed tail merges by reason, final draw types | `render_context.cpp:800-812,1867-1881,1981-2005,4467-4545` | Actual degree of batching and why it stops |
| Encoder draws by selector and pass, main scissor changes, CPU record/write/encode times, submit and completion times | `render_context.cpp:1044-1095`, `metal/render_context_metal_impl.mm:1894-1964,2039-2085,2250-2263,2362-2374,2426-2466` | CPU submission versus wall wait and GPU work |

## DELTAS

Ranked hypotheses for the supplied gap. Each depends on a measurable condition in the workload.

1. **Defer clip geometry until a reader needs it.** Pending cancellation, analytic rectangles, retained stack slots, bounds rejection and current-ID reuse can remove entire clip preparations. Shared GPU coverage and ID tests avoid mask allocation or restoration per level. Prioritize this if M is low relative to pushes. If M is high, investigate rewritten ancestors and per-update fan preparation first. A faster ID generator alone targets a vector append. See `rive_renderer.cpp:690-759,1168-1245`, `render_context.cpp:510-523`, `shaders/draw_raster_order_path.frag:85-150`.
2. **Separate feather preprocessing from coverage rendering.** Check softened-copy hits first, then direct classification and the ratio A/F. A stable path can avoid repeated cubic chopping, small feathers can avoid offscreen work, and large feathers can share downscaled coverage in one pass. Cropping, mutation and scale changes erode different savings. At 580 µs supplied, this is the largest single bucket. See `rive_render_path.cpp:360-390`, `draw.cpp:755-784`, `render_context.cpp:2494-2547`.
3. **Pack draw state into shared streams and encode contiguous ranges.** The three-slot shared Metal ring, indexed records, shared tessellation draw and tail merging move state changes to batch boundaries. The benefit depends on P, B, T and S. The seven-field sort costs CPU time and helps only where geometry and scissors permit grouping. Preserve overlap ordering and emit in sorted order before judging its value. See `metal/render_context_metal_impl.mm:556-578,1596-1654,2432-2465`, `render_context.cpp:1912-2005,4467-4529`.
4. **Avoid treating all tessellation as a removable cost.** Fan analysis and span emission recur. C++ moves final curve sampling to the GPU and selectively caches interior topology, with two builds before reuse. A cache of all animated geometry is unsupported by this evidence. Compare raw mutations, verb/piece counts and output traffic before attributing the supplied 300 µs to an architectural difference. See `draw.cpp:885-931,1763-1773`, `rive_render_path.cpp:193-235`, `shaders/tessellate.glsl:410-448,570-622`.

The most useful first comparison is **effective clip writes, softened-copy misses, atlas batches and main batches on the same ticks**. Those four counts show whether the candidate savings come from skipping work, reusing geometry or sending fewer commands. They also expose the cases where the C++ reference still pays per operation.
