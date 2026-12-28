# Echo decision — would caching local draw geometry close the gap?

**No. Koru already reuses local fill topology on 99.73% of Echo fill requests.** A second subdivision variant could lift that to 100% in this sample. It would save less than one fresh fill preparation per frame. The sizeable count is **130.4 existing local hits per frame** that still need projection. That is a different opportunity.

The quoted 76% miss rate does not reproduce here. Across fills and strokes, 38.40% missed the finished-geometry cache. **82.03% of those misses were already local fill hits.** The claim of hundreds of recoverable microseconds conflates a finished vertex buffer, a reusable local mesh and the time spent submitting a paint.

**Evidence.** Koru `5fc91dd` in `/tmp/arc-scratch`. Host references below are `spike3/index.metal.kz`. I used the existing Phase 4 command recorder with counters on production Echo, Main_Artboard, 1024×884, default MSAA1. No timing comparison or new renderer build. The five cumulative TESSSTATS snapshots matched the production diagnostic. Census script and counts are in `/tmp/astra-map/{final.py,finalcounts}`. Timing estimates below use only the earlier Phase 3b trace, not load-sensitive results from this census.

## 1. What gets cached and what Metal receives

| Stage | Actual data and work |
|---|---|
| Look up a draw | The cache keeps the first successful geometry per draw position, up to 512 slots and an 8 MiB budget. A finished hit checks source, matrix, color, stroke and precision mode. Path coordinates are compared by bits. Matrix and color use numeric equality, so the premise of strictly bit-equal matrices is slightly too strong. [Host 5194–5261, 5992–6054, 6146–6219] |
| Reuse a fill | On a finished miss, compute the number of steps for each cubic. If that sequence and the exact path match, use saved local points and triangle indices regardless of matrix or color. This branch still increments the general miss count. [Host 5222–5225, 6041–6066, 6115–6129] |
| Build a fresh fill | Flatten in local double-precision coordinates. A separate triangle cache hashes contour counts and flat points. On its miss, `earClip` checks orientation, selects ears and emits 32-bit indices, using a fan if stuck. No device matrix enters ear clipping. [Host 2560–2639, 2653–2721, 2929–2956] |
| Project and bind | `fillVerts` transforms each local point once, snaps to 1/16 pixel, converts to normalized float coordinates, then copies a colored vertex per index and adds a padded three-vertex cover. Metal receives **expanded triangles**. `Geometry.bind` binds a resident buffer or uploads bytes inline up to 4 KiB and otherwise normally through a ring. The fill shader has no matrix. [Host 2960–3010, 5175–5191, 2072–2097, 6341–6377. `rive/metal/path.metal:3–8`] |

The clip cache differs mostly in lookup policy. It searches up to 16 prior entries per sampled hash slot, verifies the full input and checks step counts when the matrix differs. Draws already use the same geometric principle with one saved variant per position. Clip hit percentages are a separate population. In this window the combined clip and fused cache hit 58,426 of 60,346 lookups (96.82%). [Host 541–550, 598–690, 3623–3664, 3844–3878.]

## 2. Which transforms are safe?

A fixed polygon keeps its connectivity under an invertible affine transform. A **curve** need not keep the same sampled polygon. Koru chooses a power-of-two step count per cubic using the transformed second differences of its controls. Translation cancels. Rotation and reflection preserve lengths mathematically, but finite precision can matter at a threshold. Scaling or shear can change the counts. Require identical local verbs and coordinates **and** identical steps before reusing a sampled mesh. [Host 2409–2469.]

**Echo population per frame**, counted at geometry preparation before rejection. Classification uses the accumulated matrix, not the change since last frame. Rigid means orthogonal unit axes, including identity and translation. Scale rows allow rotation. Axis tests use relative tolerance 10⁻⁶ for classification only.

| Matrix class | Fills | Strokes | Fills matching first local variant |
|---|---:|---:|---:|
| Rigid | 4 | 0 | 4 |
| Uniform scale, non-unit | 217 | 48 | 216.13 |
| Unequal orthogonal scales | 60 | 29 | 60 |
| Nonorthogonal axes / shear | 0 | 0 | — |
| Negative determinant / mirror | 0 | 0 | — |
| Zero determinant | 44 | 12 | 44 |
| **Total** | **325** | **89** | **324.13** |

A mirror reverses projected winding. Keep the original local index order and apply the live matrix, just as the CPU does now. Swapping indices again would change which stencil face receives the mark. Recompute any device-space winding flags. Exclude mirrors from an initial GPU probe until nested holes and both fill rules pass. Preserve singular-transform rejection, which can happen *after* preparation. The 56 singular requests are not evidence of 56 visible draws. [Host 1020–1028, 1177, 1743, 2322–2325, 6340, 6403, 7421–7439.]

## 3. Strokes have a narrower contract

- Koru already reprojects a stored CPU outline when translation changes and the four linear coefficients, source, stroke style and precision mode agree. It stores that outline only for ordinary non-scripted strokes without a separate stroke basis. GPU stroke records take a different route. [Host 5230–5237, 6077–6114, 6146–6165, 6181–6207, 6530–6552.]
- Even uniform scaling can cross width thresholds, change curve sampling or select another join and cap treatment. A non-scaling stroke first expresses its centerline relative to a separate outer matrix. Changing translation relative to that basis changes the input. Keeping only width and local path is unsafe. [Host 7158–7255.]
- Echo has 72 separate-basis strokes per frame out of 89. **Zero** partial stroke hits were recorded. Of 6,637 changes identified against first-frame stroke inputs, all used that separate basis. In 3,791 the path also changed. The other 2,846 retained the path but moved relative to the same basis. None qualify for the existing translation shortcut. Do not price those as saved expansions.
- A shared path-only history would recognize 17,908 of 21,360 stroke inputs (83.84%). That is **source recurrence**, not valid outline reuse. The run recorded 6,649 stroke attempts outside finished hits. The first-frame comparison explains 6,637, leaving 12 unresolved. First input and first successfully saved geometry need not coincide.

## 4. Measured ceiling

I compared the recorded path segments byte for byte, recomputed the host step sequence for every fill and tracked prior variants per draw position. Frames 1–59 seeded the history. Frames 60–299 inclusive contributed 240 frames, 99,360 preparations and no image commands to the denominator. The fixed 414 draw positions matched the counter totals. This models actual sampled geometry, without guessing validity from the matrix class.

| Fill outcome | Requests | Per frame | Share of fills |
|---|---:|---:|---:|
| Finished geometry hit | 46,495 | 193.73 | 59.61% |
| Finished miss, local points and indices reused | 31,297 | 130.40 | 40.12% |
| Fresh fill, including triangle-cache lookup | 208 | 0.87 | 0.27% |
| **Total** | **78,000** | **325** | **100%** |

**Cross-check.** TESSN counted 31,505 fill-branch visits, including 208 triangle lookups. TESSSTATS counted 31,297 local hits. The independent step model predicted exactly those 208 exceptions, all at zero-based draw slot 10, a solid fill. All 325 slots kept identical local paths. 324 needed one step sequence and one needed two. A warmed two-variant key would hit **78,000/78,000**. A path-only first entry would report the same rate while accepting 208 mismatched subdivisions.

**What is left to save?** Earlier instrumented averages in µs/frame from `/tmp/astra3/tess3b`, cumulative frames 60 to 300. These nested scopes cannot be added.

| Scope | µs/frame | Effect of another topology hit |
|---|---:|---|
| Solid and gradient routines | 746 | Clip preparation, stencil, paint, encoder and draw work stay. |
| All `prepareGeometry` calls, including strokes | 190 | Lookup, frame checks and projection stay. This is already inside the draw routines. |
| Ordinary fill branch after cache checks | 25.23 | Includes 130.4 reprojections. This is the entire branch, far above the incremental topology opportunity. |
| Fresh fill triangle lookup plus any actual ear clipping | 0.21 | Avoidable on the 208 variant hits. Fresh flattening also goes away. Its draw-only time was not isolated. |
| Stroke builder | 15.87 | Unchanged by a fill key. Eligible strokes already expand on the GPU. |

The global ear-clip timer also includes masks and clips. The draw-only triangle timer wraps `collectTris`, so even 208 calls do not imply 208 triangulations. The roughly 310 µs solid encoder interval begins **after** ordinary fill preparation. [Host 824–855, 6093–6100, 6115–6144, 6314–6351.]

## 5. CPU projection versus a GPU matrix

**Keep CPU projection by default.** Of the 31,297 local hits, 23,109 changed only translation relative to the first matrix, 7,948 changed its linear part and 240 changed color alone. None of the 23,109 translations were exact multiples of 1/16 pixel on both axes. Adding the offset to already snapped vertices can change edges. A cheaper CPU test is to skip the step walk for an identical path and bit-identical linear coefficients. That could skip about 97 signature checks per frame, **not** 97 tessellations.

**GPU option.** Retain local vertices and indices in Metal, supply the live matrix and paint, and transform in a new fill vertex shader. C++ does this for interior triangles [`rive-cpp/renderer/src/shaders/draw_path_common.glsl:854–868`]. Koru already binds points, work records and constants for `mtlStrokeVert`, including high-precision transform and snapping [Host 2099–2120, `rive/metal/path.metal:645–660,1071–1091`]. Its ordinary fill pipeline needs new bindings and a way to produce the cover and culling bounds without reading vertices back. Float rounding, extra bindings and GPU work may erase the small CPU gain. No new sampling pass is required.

## 6. Cost and minimum probe

**Recommendation — close the topology proposal for Echo.** A second local variant is about 1–2 engineer-days with tests. The census already prices its ceiling. A GPU fill prototype is roughly 5–10 days, with 15–30 total for bounds, pipeline variants, precision and parity. These are planning estimates.

If further evidence is wanted, spend **1–2 days** on the linear-coefficient shortcut first. Keep the same local mesh, projection and draws. Count skipped signatures and compare per-draw vertex bytes, bounds and clip writes. Require exact frames on the four fixtures and extended Echo, including a scale threshold crossing and a mirrored hole. When the machine is free, interleave prebuilt on/off runs without per-verb timers and measure encode CPU and drained wall separately. Stop if only the counter improves. A GPU decision needs independent evidence that projection and upload dominate on another workload.
