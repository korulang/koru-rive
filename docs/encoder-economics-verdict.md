# Echo Metal census — a structural submission gap

**Verdict: Koru has a working renderer with a structural limit on batching.** On the same Echo state machine, it sends **12.63× the draws, 12.49× the pipeline sets and about 9.66× the dynamic vertex-stage bytes** of Rive C++. Both commit one command buffer per frame. The gap is inside the main render pass, where Koru alternates stencil and color work almost every draw. Caching more triangles or grouping command buffers will not remove that sequence.

**Decision:** fund a narrow experiment that changes how multiple paints share coverage and state. Budget weeks for a credible prototype and months for a general replacement. These are API counts, not time ratios. They establish a submission problem, not that fixing it will recover a particular number of milliseconds.

## Same content and limits of the comparison

- Apple M2 Pro, same `echo_show_demo.riv`, `Main_Artboard`, 1024×884 offscreen, 1/30 s per step, no bound view model. Production Koru `5fc91dd` selects the root state machine. C++ `ab31250` ran `sm:0` (State Machine 1, the only machine), native Metal raster ordering. Koru uses MSAA1 and tile clipping. No forced feature parity. [Koru `spike3/index.kz:8457–8474`, perfmeasure `bench/cpp_metal.mm:96–146,172–236`]
- Two 320-frame runs per configuration in forward then reverse order, Koru / C++ machine / C++ animation 0 / animation 0 / machine / Koru. Arithmetic means of frames 10–319, zero-based. All counters repeated exactly frame by frame. No timing claims. Koru total draws ranged 1,155–1,224, C++ machine 86–92.
- **Correction to the earlier wall comparison.** The historical C++ `oracle` setting selects animation 0, MoonClearSky-Kids. That produced **166.07 draws, 161.07 main, 1,074.22 counted calls**, versus 91.96, 87.96 and 587.77 on the machine. Even against animation 0 the total draw ratio is 7.00×. Do not pair this census with the historical 1.95 ms as if playback were identical.
- Separate pixel check at frames 0, 10, 30, 60, 90 and 120: RGB mean absolute difference on a 0–255 scale was 3.92–4.38 against the machine and 13.69–17.90 against animation 0. The machine is the closer comparison. Only 84–88% of pixels matched within 16 on all RGB channels. Same input and playback selection do not guarantee identical visible work. Koru emitted one image draw per frame, C++ no separate image-rectangle or image-mesh draws. The census cannot assign all differences to batching.

## Metal calls per frame

Each setter counts an actual API invocation, including redundant sets. A pipeline set need not switch to a distinct pipeline. Ratios use unrounded means. A dash indicates a zero denominator. Subtotals overlap their component rows.

| Metric | Koru | C++ machine | Koru/C++ |
|---|---:|---:|---:|
| **All draws** | **1,161.80** | **91.96** | **12.63×** |
| Main framebuffer draws | 1,148.20 | 87.96 | 13.05× |
| Auxiliary draws | 13.60 | 4.00 | 3.40× |
| drawPrimitives | 1,161.80 | 29.98 | 38.75× |
| drawIndexedPrimitives | 0 | 61.98 | 0× |
| **Render encoders created** | **18.16** | **4.00** | **4.54×** |
| Main framebuffer encoders | 8.03 | 1.00 | 8.03× |
| Auxiliary encoders | 10.13 | 3.00 | 3.38× |
| setRenderPipelineState | 1,135.70 | 90.96 | 12.49× |
| setDepthStencilState | 1,138.14 | 0 | — |
| setStencilReferenceValue | 155.22 | 0 | — |
| setScissorRect | 369.04 | 35.99 | 10.25× |
| setCullMode | 191.88 | 90.96 | 2.11× |
| setViewport | 0 | 4.00 | 0× |
| **All state sets above** | **2,989.98** | **217.91** | **13.72×** |
| setVertexBytes | 612.73 | 60.98 | 10.05× |
| setVertexBuffer | 227.00 | 102.96 | 2.20× |
| Vertex bytes + buffer calls | 839.73 | 163.94 | 5.12× |
| setFragmentBytes | 843.95 | 0 | — |
| setFragmentBuffer | 0 | 2.00 | 0× |
| setFragmentTexture | 32.03 | 7.00 | 4.58× |
| setVertexTexture | 0 | 5.00 | 0× |
| setFragmentSamplerState | 1.00 | 87.96 | 0.01× |
| endEncoding | 18.16 | 4.00 | 4.54× |
| **Counted render API calls** | **5,904.81** | **587.77** | **10.05×** |
| Command buffer commits, separate | 1 | 1 | 1× |

Counted calls = draws + listed state sets + binding calls + encoder creation and end. No blit or compute encoder creations observed in the measured window. This is a host API subtotal. Metal's internal command stream, resource creation, descriptor edits, debug calls, queue submission and waits are outside it. Main includes every reopening of the final target and its clip attachment. Auxiliary means a different target, even though both harnesses are headless.

## Dynamic payload per frame

| Bytes | Koru | C++ machine | Koru/C++ |
|---|---:|---:|---:|
| Inline vertex bytes | 632,908 | 244 | 2,594.71× |
| Vertex-stage buffer payload | 840,852 | 152,247 | 5.52× |
| **Combined vertex-stage payload** | **1,473,760** | **152,491** | **9.66×** |
| Inline fragment bytes | 13,838 | 0 | — |

Koru counts bytes passed inline plus actual requested vertex uploads, including the stroke point/work blob once despite two binds. C++ counts inline bytes plus each submitted ring's mapped range once when first bound to the vertex stage. That includes shared uniforms, path, paint, contour and span records, and may include padding. No mapped ring bytes remained unattributed in this window. Rebinding static buffers costs a call but adds no upload bytes. These are **logical CPU payloads**, not measured DRAM traffic or GPU fetch bytes. C++ also generates a tessellation texture on GPU. Zero inline fragment bytes does not mean zero fragment data.

## Where the difference lives, ranked by excess calls

1. **State churn, +2,772/frame.** Depth/stencil sets alone add 1,138 and pipelines add 1,045. Koru already suppresses repeated identical state. Its typical fill marks winding without color, changes state, then covers and resets. Each next shape starts over. C++ raster ordering handles coverage in shader-visible pixel state. Its depth/stencil branch is inactive. [Host 1916–1945,1983–2002,6358–6377,6410–6428. Metal 2372–2391,2428–2467.]
2. **Binding traffic, +1,451/frame across both stages.** Fragment bindings alone add 780 and vertex-stage bindings including textures add 671. Koru sends clip tokens and paint parameters inline. C++ selects records by ID from shared buffers and reuses patch geometry. It actually sets samplers more frequently. [Host 1935–1945,2072–2120,2861–2912,5040–5044. Metal 1605–1658,2395–2411,2433–2448.]
3. **Draw granularity, +1,070/frame.** Main accounts for +1,060. Koru's main draws reconcile to **562** solid/gradient mark and cover calls (281 pairs), **440.20** clip/feather calls, **145** triangle-path calls and **1** image. The 440.20 include 310.29 coverage writes, of which 58.76 are repairs, plus 129.91 stencil marks. Even removing every clip draw leaves 708 main calls. C++ main is **58.98 indexed patch batches + 28.98 triangle batches**. One indexed call can handle many curve patches. [Host 3760–3787,3913–3954,5060–5105,6363–6427,6579–6600,8301. Metal 2432–2467.]
4. **Pass fragmentation, +14.16 starts/frame.** Koru interrupts the framebuffer for mask generation, materialization and blur. C++ averages one gradient draw, one tessellation draw and two atlas draws in three auxiliary passes. Extra starts are fewer calls but may still carry substantial attachment costs. [Host 1636–1671,3129–3171,4012–4054,4461–4500. Metal 1887–1906,1934–1964,2000–2085.]

## What a fix would take

**A sort alone cannot merge overlapping stencil marks.** A second shape could consume the first shape's winding or clip result. Start with a 3–5 day count of adjacent compatible, non-overlapping paints under the same clip, blend and scissor. Price how many marks, covers and state sets can legally disappear. Preserve order wherever pixels interact.

A restricted shared paint table and grouped mark/cover prototype is roughly **2–4 engineer-weeks**. A general solution for overlapping shapes needs independent coverage or path IDs, ordering rules, clip and feather integration, and edge-parity work. Budget **2–4 engineer-months** as a planning range. It is a coverage architecture change. A simple state cache already exists.

The null outcome did not occur for call counts. It remains possible for GPU work or scheduling to dominate wall time. Measure uninstrumented CPU encode, GPU duration and frame drain on matched state-machine playback, interleaved against the prototype. Require a wall improvement as well as fewer calls before expanding scope.

## Audit trail

- Host = `/tmp/arc-scratch/spike3/index.metal.kz`. Temporary `SPIKE3_ENCODER_COUNTS=1` instrumentation counted selector evaluations at actual render sends, draw sites and framebuffer receiver, byte lengths in the three-argument send wrapper, large uploads and frame boundaries. Main draws agreed on every measured frame with TESSSUBMIT. Turning TESS_STATS off reproduced all counts. Host source and generated SVG restored.
- Metal = `rive-cpp/renderer/src/metal/render_context_metal_impl.mm`. In a temporary copy I added counters to Objective-C message receivers, draw-site IDs, inline lengths and a submitted-size table at BufferRingMetalImpl unmap, consumed once on vertex binding. A temporary `bench/cpp_metal.mm` copy reset and dumped counters around each frame and counted its one explicit commit. Recompiled the Metal object with cppbench's generated release flags, replaced it in a private archive copy and linked the existing decoder-enabled harness. No renderer algorithm or reference checkout changes.
- Raw per-frame counters and build scripts in `/tmp/astra-enc/`: k1/k2, c1/c2, o1/o2, k0 control, names, stats, k.py, cpp.py, cb, link, run and pixels. Original line references precede instrumentation.
