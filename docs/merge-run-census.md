# Echo merge census — zero adjacent draws saved with current shaders

**Decision. Skip an adjacent index batcher for Echo.** Across 360,157 draws, no two neighbors can share one draw with the current bindings. Conservative reordering saves 5.11%. Getting close to C++ requires changing how coverage and paint are submitted together.

## Compressed draws per frame

| Schedule | Main | Other | Total | Saved | vs C++ |
|---|---:|---:|---:|---:|---:|
| C++ state machine, measured | 87.96 | 4.00 | 91.96 | — | 1.00× |
| Koru, measured | 1,148.20 | 13.60 | 1,161.80 | 0 | 12.63× |
| Current bindings, maximal consecutive runs | 1,148.20 | 13.60 | **1,161.80** | **0** | 12.63× |
| Current bindings, conservative reorder floor | 1,088.82 | 13.60 | **1,102.42** | **59.38** | 11.99× |
| Hypothetical per-primitive clip IDs, consecutive | 1,133.20 | 13.60 | 1,146.80 | 15.00 | 12.47× |
| Hypothetical per-primitive clip IDs, reordered schedule | 1,057.40 | 13.60 | 1,071.00 | 90.80 | 11.65× |

The last two rows count groups if only the clip update ID pair can vary inside a draw. They require a shader change and ordered attachment feedback. Neither is credited as a safe merge today. The last row is a feasible grouping under that assumption, without a claim of optimality.

## Why a shared clip shader buys so little

All **310.29** clip-buffer writes use one pipeline object, the same vertex and fragment shaders, blending disabled, color attachment 1, stencil reference 0, no culling and full scissor. The attachment instance is fixed within each encoder. Three depth/stencil states split them.

| Main operation | Stencil marks | Writes or paints | State after mark |
|---|---:|---:|---|
| Simple clip push | 0 | 136.15 | Always |
| Complex clip push | 22.85 | 22.85 | Test and reset |
| Inner feather | 92.53 | 92.53 | Inverted test, clear winding |
| Re-emit simple / complex / feather | 0 / 14.10 / 0.44 | 44.23 / 14.10 / 0.44 | Same three recipes |
| Solid fill | 198 | 198 | Test and reset |
| Gradient fill | 83 | 83 | Test and reset, gradient inputs |
| Stroke / triangle path | 72 | 73 | Union mark at ref 1 then test/reset at 0, one direct paint |
| Image | 0 | 1 | Separate image pipeline |

The 292 logical pushes are a different denominator. Here 251.53 first writes plus 58.76 re-emissions make 310.29. A pop can trigger later repair. Counting repairs again would double-count. Auxiliary draws are 3.47 mask marks, 3.47 mask covers, 3.47 blur and 3.19 clip resolves.

Only **26.10** neighboring boundaries per frame share a pipeline within a pass. Of these, 11.10 switch stencil state. The other **15** are exactly 15 two-draw runs every frame, 11 simple repairs followed by pushes and 4 push/push pairs. All other fixed-state runs are singletons. In **all 4,650 pairs**, the first child is the second parent. They are dependent even when the recorded stack depth matches.

The shader reads the old pixel, checks its token and stamps the new token. One fragment constant in slot 0 supplies both IDs for the whole draw. Concatenating indices would give both primitives the same pair. Even with varying IDs, the pairs must retain primitive order.

## What the reorder floor proves

- The trace records draw site, encoder, actual pipeline object (including blend and formats), depth/stencil object, reference, cull, scissor, fragment bytes, textures and samplers. Vertex ranges can be concatenated in order. All observed draws were triangle lists. Paint bindings must match byte for byte, including potentially stale slots. For clip updates only slot 0 matters. Color-disabled marks have no observable fragment output or discard.
- Keep passes and auxiliary work fixed. For every main draw, bound the submitted vertices including resident buffers, round outward with one pixel of padding and intersect with scissor. Unknown geometry gets the full scissor. Mark and cover have separate bounds. Preserve the order of **every overlapping pair**, including stencil and clip feedback. Only disjoint footprints may cross. Equal stack depth alone grants nothing.
- Build a dependency graph per pass. Merge equal keys when no intervening dependency forces separation. Try both scan directions and keep the shorter schedule. Verify each draw occurs once and every inverted pair is disjoint. Separately, for each key count the longest chain of occurrences forced apart by a different key on a dependency path. Sum those minima across keys and passes. The schedule **matched this bound on all 310 frames**.
- Reordered counts range from 1,090 to 1,170. Savings are 43.38 stencil marks, 14 solid covers, 1 gradient cover and 1 same-token repair per frame. Of the 1,102.42 groups, 1,070.84 remain singletons. This is exact for the stated rule. Overlapping boxes can hide independent triangles. Finer pixel tests or a different coverage representation could lower it.
- Even dropping **all** fragment binding differences from the key, the same dependency test requires at least **1,053.63** groups per frame. The dominant constraint is repeated alternation between writing stencil and consuming it, with 482.91 main marks per frame.

## Audit

Echo `Main_Artboard`, root state machine, 1024×884, MSAA1 tile clipbuf, 1/30 s, no bound view model. Two temporary `SPIKE3_ENCODER_COUNTS` traces on Koru `5fc91dd`, 320 frames each. Both matched the [prior census](encoder-economics-verdict.md) counter vectors frame by frame. Means use frames 10–319. C++ uses that census’s matched machine run, with the same playback caveats. Counting only. No merged renderer was built or timed.

Source anchors in `spike3/index.metal.kz` are bounds 291–311, pipelines 1149–1198 and 1916–1945, masks 3125–3171, clips 3700–3787, feathers 3913–3954, repairs 5040–5110, fills 6354–6427, triangles 6554–6601 and image 8301. Token feedback is in `rive/metal/path.metal:358–378`.
