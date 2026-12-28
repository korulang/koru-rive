# Should Koru move curve sampling to the GPU?

**Decision requested — defer the fork.** On Echo, moving the arithmetic alone targets about **3 µs/frame of fill flattening**. Getting rid of the CPU triangles as well requires changing how Koru fills shapes and clips. The larger opportunity is how often Koru prepares and submits work.

**Which gap?** The supplied 2.3–2.5 ms versus 1.95 ms implies 350–550 µs to recover. Those figures come from different runs. In the interleaved production gate, Koru `5fc91dd` took 3.773 ms versus C++ 1.638 ms (2.30×). C++ alone ranged from 1.559 to 3.400 ms. Background load was present. Neither comparison isolates the cost of curve sampling.

## 1. What C++ actually does

Think of a curve as a recipe for points. C++ decides **how many points and how they connect** before asking Metal to calculate their positions.

1. **CPU plans the shape.** It walks contours, splits difficult stroke curves near cusps and inflections, uses transformed curvature to choose segment counts, and budgets extra steps for turning, joins and caps. It assigns output ranges and directions. Most fills use triangles radiating from a contour midpoint. Selected large plain fills also get CPU interior triangulation, which can be cached. The curved boundary still needs work. [C++ `draw.cpp:597–669,879–931,1369–1515,1586–1810,1912–1942,2463–2555`, `rive_render_path.cpp:165–235`]
2. **GPU samples the curve.** For each flush with curve records, Metal issues one indexed instanced draw into a private data texture. Each 64-byte input record describes a horizontal span, with four control points, join tangent, segment counts, destination and contour flags. The shader combines evenly spaced steps along the curve parameter with steps chosen by turning angle, evaluates the cubic by repeated interpolation and writes a 16-byte sample. It stores position, packed tangent and join information, and contour identity. Feather joins use special step data. [`gpu.hpp:292–318,386`, `metal/render_context_metal_impl.mm:1258–1267,1910–1964`, `shaders/tessellate.glsl:305–325,410–448,570–622`]
3. **GPU connects and shades.** Reusable indexed triangle patterns fetch the samples and contour records. The vertex shader places fan centers, expands strokes and computes edge coverage. The CPU never reads the samples back. Batching many paths into a draw is a separate feature. [`metal/render_context_metal_impl.mm:1616–1618,2432–2448`, `shaders/draw_path_common.glsl:316–405,538–637,792–814`, `render_context.cpp:1967–2005,2193–2210`]

C++ citations start at `rive-cpp/renderer/src/`, except `gpu.hpp` under `renderer/include/rive/renderer/`. Koru host citations below refer to `/tmp/arc-scratch/spike3/index.metal.kz` at `5fc91dd`.

## 2. What would move in Koru?

**The 746 µs is two whole draw routines.** Solid and gradient paths took 554 and 192 µs/frame. Their timers *after* ordinary geometry preparation account for 439 and 139 µs respectively. That leaves about 168 µs before those timers, including cache checks. Even the later 578 µs contains geometry work because a draw can trigger pending clips. The solid encoder and clip setup interval alone was 309 µs. [Host 6314–6355,6379–6389,5111–5135]

The following are measured scopes across Echo, rounded to µs/frame. They overlap the draw routines. The savings column estimates gross CPU time exposed before paying for new work.

| Work | Measured | What a fork could remove |
|---|---:|---|
| Construct cubic commands | 113 | About zero. The host still supplies controls. This is `pathCubic`, before sampling. |
| Flatten fills, including clip paths | 3 | At most 3 from this loop. Ordinary paint alone was not separately timed. Cached paths often skip it. |
| Ear clipping, which cuts polygons into triangles | 41 | Zero from sampling alone. Up to 41 across all routes if fans replace that topology everywhere. Ordinary fresh paint’s entire triangle lookup/build interval was only 0.2. |
| Project fill points, copy vertices and build cover bounds | 62 | A fraction of 62 if the vertex shader takes over. CPU culling and clip bounds still need a solution. |
| Build stroke geometry | 16 | Less than 16. Eligible strokes already expand on Metal, about 16 new GPU stroke records/frame. CPU still flattens centerlines and handles exceptions. |

Sources — host 2409–2430,2561–2566,2608–2637,2653–2655,2929–2956,2966–3010,3654–3667,3870–3878,6077–6145,6449–6457,7136–7145 and `rive/metal/path.metal:495–502,645–712`. The earlier ~300 µs tessellation estimate includes broader work. Even `prepareGeometry` at 190 µs includes reuse decisions. Counting it again would double count.

**The dependency that forces the fork.** Today the CPU needs the sampled points to choose triangles, detect uniform winding, compute bounds and save clip recipes for replay. A GPU sampler feeding that same code would force a GPU-to-CPU wait. To avoid it, compile stable contour layouts and reusable index patterns with the scene, then supply live controls, transforms and counts each frame. Keep conservative bounds on the CPU and change clip replay to reference persistent ranges. Preserve the existing stencil mark and cover sequence initially. [`spike3/index.kz:7951–7958,8111–8153,12471`, host 3438–3462,3664–3719,4870–4950,5046–5110,6353–6377]

**What Metal pays.** A C++-style design adds a render pass per populated flush, span uploads, sample writes and vertex fetches. At 10,000 samples that is 160 KB of output before padding and reads, an illustration rather than an Echo count. A compute version would dispatch before drawing and write a buffer instead. Neither needs readback. Both need safe storage until the last replay. Discovering clips mid-pass risks repeated encoder breaks or preparing unused clips up front.

**Tile impact.** Echo’s clip coverage and ID live together on color attachment 1. The texture uses shared storage and a store action at one sample. Tile-local use does **not** mean Metal memoryless storage. A prepass can preserve the main tile pass. Interrupting it can force stores and reloads. C++ analytic coverage is a further change and would alter edge pixels. [Host 1503–1533,2226–2235,5111–5135]

## 3. Cost and reasons it could lose

Planning estimate for one engineer familiar with the renderer, in working days. These are judgments, not measured delivery times.

| Increment | Days |
|---|---:|
| Plain-fill prototype with control records, GPU sampling and reusable triangle patterns | 5–8 |
| Animated inputs, bounds, clip replay, buffer lifetimes and pass scheduling | 8–15 |
| Stroke and feather exceptions, parity fixes, four-fixture byte checks and full production gate | 10–20 |
| **Total for a supported hybrid** | **23–43** |

This preserves scene compilation, existing paints and the small-surface MSAA4 route. It adds a second geometry representation and runtime scheduling to a renderer that can currently emit and consume geometry immediately. A full C++ coverage port is outside the estimate.

**Byte equality is a real stop condition.** A cubic close to a 1/16-pixel rounding boundary can land on the opposite side when GPU floats replace CPU doubles. Changing triangle connectivity can change winding at crossings, holes or mirrored contours. Test those cases plus animated scale, sharp joins and nested inverted feather clips. A passing aggregate image distance can hide changed pixels. [Host 2628–2637,2960–2990,3670–3678,3900–3958]

**The GPU may already set the pace.** In the diagnostic window, frame-end drain averaged 3.025 ms and GPU busy time 2.387 ms. They overlap. Drain includes waiting and does not prove tile compute saturation. Extra sampling, texture traffic and fan overdraw can lengthen the critical path even if CPU time falls. No evidence here supports recovering 350–550 µs from sampling alone.

## 4. Alternatives ranked by expected value

1. **Reuse clip work across adjacent paints.** Check how often identical parent chains are restored after a pop. Echo averaged 310 clip writes including 59 repairs per frame. Preserve a still-valid clip only when parent, geometry, transform and coverage agree. First price the avoidable subset of the 309 µs setup interval. It includes encoder work too. [Host 4870–4950,5111–5168,6342–6350]
2. **Compile stable scene runs.** Emit immutable path commands and clip-stack changes once, with slots for animated values. Keep dynamic order, trimming and deformation live. This targets command rebuilding and repeated state checks, including the separate 113 µs cubic-command term. Existing geometry reuse limits the upside. [`spike3/index.kz:7951–7958,12471`, host 5992–6066,6449–6457]
3. **Batch compatible draws, then consider SortKey.** Start with adjacent paint records sharing clip, blend and stencil state. Echo issued about 1,148 main draw commands/frame, including clip work. Count mergeable runs first. A global sort needs overlap and clip dependencies. Combining two stencil marks before their covers can mix the shapes. C++ can vary paint by path ID within a batch. Koru must first make that possible. [Host 6353–6377,6379–6448, C++ `render_context.cpp:1967–2005,2193–2210`]

## 5. Recommendation

**Defer GPU tessellation and price clip reuse first.** The strongest evidence points to work triggered by submitting a paint, while curve sampling itself is small. Confirm the CPU versus GPU limit in a quieter matched run before committing engineering weeks. Reopen the fork if a representative scene shows substantial uncached geometry on the critical path and GPU headroom. Require a byte-exact prototype that improves drained wall time before expanding scope.

*Evidence — existing Phase 3b ledger tags `arc-5fc91dd-astra3-r1`, `cppmetal-v2-astra3-r1` and historical `cppmetal-v2` in `results/perf/ledger.jsonl`. CPU estimates use the separate saved `/tmp/astra3/tess3b` cumulative counters at frames 60 and 300 divided by 240. Instrumentation adds overhead. Host 824–870 shows inclusive timers. No new measurements.*
