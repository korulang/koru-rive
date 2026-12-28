# Two coverage renderers, one component contract

**First task — rebuild and remeasure Echo with the installed compiler. Defer architecture spending until that result.** Keep serial as the shipping default for controls and the pixel oracle for both machines. Offer parallel coverage to individual heavy scenes only where it clears a measured app budget and produces identical bytes.

## 0. Establish what changed before choosing work

The installed `koruc --build-info` and the previous gate both report 0.1.7, revision `87543e15e`, dirty, Zig 0.15.2. That cannot distinguish local builds. Worse, `perf/bench.py:236–261` keys cached executables on renderer revision, driver, environment and fixture, omitting the compiler. A normal rerun could time the old executable twice.

- Preserve the archived `5fc91dd` Echo binary (SHA-256 starts `e592403a0169`). Build the same clean renderer from scratch into a fresh output and isolated cache. Record toolchain inputs, compiler hash (observed prefix `ea31c729a439`), generated code and binary hashes. Verify the installed build actually includes the claimed changes.
- Use `echo_show_demo.riv`, `Main_Artboard`, root state machine, 1024×884, 30 Hz clock, no VM binding, same Metal ReleaseFast settings. Prebuild both arms. Interleave three paired 320-frame runs, reverse order between rounds, omit frames 0–9 from steady statistics, retain startup separately. Log load and rerun blocks with jumps over three points.
- Compare end-to-end wall/frame including final drain, warm render median and p90, advance, and separate diagnostic runs for CPU attribution, Metal counts and GPU duration. Avoid adding overlapping CPU/GPU times. Compare matching frame dumps before crediting a speedup. For C++ use `sm:0` in the same session. Historical 1.95 ms used animation 0 and is unsuitable here.
- The reported 10–15× applies to selected hot paths. Many Metal procedures are embedded Zig (`spike3/index.metal.kz:8529–8553,8735–8745`). Faster generated evaluation may retire scene flattening or submission micro-optimizations. It cannot by itself remove the stencil dependencies. If heavy scenes meet the host budget, archive the baseline and stop there.

## A. Coexistence at the component boundary

Paths below are relative to `/tmp/arc-scratch` at `5fc91dd`. M denotes `spike3/index.metal.kz`. This is a proposed split. The current host has one surface.

1. **Choose once per component.** Bind a scene and a coverage variant when realizing the component. Generate two concrete consumers of the same verbs. A known scene calls its selected entry directly. A runtime choice branches once at the component boundary into one of those static entries. No per-verb dispatch, boxing or renderer decisions in the artboard. Two instances can choose differently.
2. **Keep one traversal.** Reuse decoding, evaluation, transforms, dynamic paint slots, nested artboards and emitted verb order. The current build selects Metal/macOS parts and emits a child verb chain (`spike3/index.kz:12–15,16322–16341`). Specialize the consumer at those boundaries. Route fills, strokes and clips before immediate encoding (M:8529–8553,8629–8657). Enclose the whole scene in its own begin/flush (M:8735–8765,8781–8797).
3. **Own each surface.** Today device, encoder, clip stack and geometry slots are globals (M:119,251,4959,5239). The macOS host waits for one previous reader before reusing one resolve (`spike3/index.canvas.kz:36–46,123–147`). Give each component a persistent context for dimensions, sample count, path/clip state, cache cursors, transient buffers, resolve and reader lifetime. Share device, queue infrastructure, libraries and immutable pipelines keyed by variant, formats and samples. Keep mutable encoder bindings local.
4. **Compose in app order.** Render each isolated surface to the same premultiplied texture contract. Pass its texture and destination rectangle to the host quad (`index.canvas.kz:89–99,123–147`). Protect reuse until that surface’s last reader finishes. Start with sequential encoding. No concurrent CPU execution required. Keep nested content and backdrop-dependent blends inside their owning scene. Never split a live clip stack across machines.
5. **Serial remains independently usable.** Select it up front for controls, MSAA4, unsupported devices and scenes outside the proven feature set. Reject an unsupported explicit parallel request visibly. Runtime edits invalidate specialized plans before encoding. Revalidate at a frame boundary against the scene’s declared capabilities. Never switch halfway through a frame or silently omit an operation.

| Share | Keep separate |
|---|---|
| Path verbs, flattening, triangulation, stroke expansion and exact cache predicates (M:641,5195–5239,5992–6010) | Per-instance cache entries and GPU lifetimes. Reuse compatible triangles, exclude serial cover triangles and repack where per-path IDs are needed. Preserve matrix, paint, stroke and refinement checks. |
| Logical parent chain, deferred preparation, token equality, invalidation and repair recipes (M:4941–4959,5040–5127) | Serial tracks one materialized prefix. Parallel must track the prefix actually resident in submission order. Reissue ancestors after overwrite, pass loss or token reuse. Never share live IDs across surfaces. |
| Metal setup and output contract (M:957–1040,1503–1575) | Serial stencil passes and MSAA4 texture masks stay intact. Parallel owns its coverage attachments, storage budget, shaders, batches and pass breaks. |

## B. What parallel coverage buys

The [merge census](merge-run-census.md) found 1,161.80 draws/frame, zero adjacent savings and 1,102.42 after conservative legal reordering, versus 91.96 for C++. Even all 15 fixed-state pairs per frame changed clip IDs. A shared shader alone cannot combine them. The serial machine marks stencil, paints through it and resets it before the next shape (M:6354–6375,6410–6427,6571–6601).

**Change the unit of submission.** Start with CPU triangles. At each verb append a compact path record and geometry range. Include fill rule, paint/gradient reference, blend, active clip or parent/child pair, conservative bounds and original sequence. Carry the record index per primitive instead of rebinding one constant for each path. Upload tables once per batch window. No GPU tessellator or readback required.

- **First prove a narrow case.** For nonoverlapping triangles within a simple solid shape, paint directly once per covered sample. Preserve primitive order across shapes. Compare shared edges and translucent overlaps against serial. This tests data-driven batching without assuming arbitrary winding is solved.
- **General coverage is the hard part.** Store path tag and signed winding per pixel, plus clip token and coverage. Metal raster ordering serializes conflicts at the same pixel while unrelated pixels proceed independently. Preserve the original destination for repeated hits. Resolve the final nonzero/odd result exactly once before a dependent reader, including cancellation back to zero. A last-hit rule or explicit resolve needs proof. Blending each triangle would darken overlaps.
- **Clip writes are ordered data too.** Preserve parent coverage before overwriting it, reject mismatched IDs, retain idempotent repair and feather inversion. Start with the serial token semantics (`rive/metal/path.metal:358–378`). C++ uses tagged coverage, clip and scratch attachments (`renderer/src/shaders/draw_raster_order_path.frag:38–160`). Its arithmetic and antialiasing are design references, never the byte oracle.
- **Batch in painter order first.** Emit one indexed range per compatible pipeline, attachments, scissor and resource set. Split at incompatible blends, image bindings, blur/materialization, unsafe feedback or capacity limits. Flush pending coverage before a split and restore required clips afterward. Only then price dependency-layer sorting using expanded bounds and explicit clip edges. No unrestricted state sort.
- **Protect tile economics.** Prefer pass-local memoryless scratch where supported. Validate attachment capacity and raster ordering on target devices. Measure spills, extra resolves and GPU drain. More tile storage or serialization at hot pixels can outweigh fewer calls. Keep MSAA4 out of this experiment given the existing multisample feedback failure (M:3386–3392).

**Koru’s advantage is knowing the asset when compiling its consumer.** Emit only reachable paint/clip variants, fixed record layouts and capacity bounds when provable. Precompute compatible run templates for static Koru-authored scenes. Patch transforms, visibility, trim and paint slots each frame. Recompute bounds when transforms change. Treat dynamic topology, scripts and edited content as invalidating evidence. Track build time and binary growth.

C++ can specialize shaders, sort and precompute too. Its generic runtime cannot assume a particular future asset’s topology or exclude unseen features. An equivalent asset compiler could. Koru’s defensible advantage is integrating those proofs into the existing realization step. There is no exclusive GPU technique here.

## C. What a control costs

Historical M2 Pro serial gate, 500×500 offscreen. Times are medians of three warm run percentiles in `results/perf/ledger.jsonl`, tag `arc-5fc91dd-astra3-r1`. The last columns are **separate counter-only runs** on hash-checked archived binaries, forced MSAA1, frames 10–124. Counts stayed constant across those frames.

| Fixture | Default render p50 | p90 | MSAA1 main submissions | Of which clip writes |
|---|---:|---:|---:|---:|
| clip_tests | 0.341 ms | 0.451 ms | 3 | 1 |
| ball_test | 0.357 ms | 0.489 ms | 7 | 1 |
| clip_anim_nodes | 0.349 ms | 0.473 ms | 12 | 4 |
| path_effect_feathers | 0.573 ms | 0.829 ms | 17 | 4 |

At this size the default is **MSAA4**, using texture masks. The submission counter only runs in tile mode (M:729–741,900–905,3386–3392,8789–8793). The counts describe workload scale, not the calls behind those timings. No new timing benchmark was run.

**Serial looks sufficient for a few ordinary controls.** One proxy takes about 2–3.4% of a 60 Hz frame at median render time. These fixtures exclude host composition and contention. Smaller surfaces reduce pixel work but leave preparation, passes and waits. Do not scale by area or multiply standalone medians into an app guarantee. Test 1, 4 and 16 simultaneously animated controls at real device-pixel sizes, including the host reader wait and shadow path. If waits dominate, fix surface reuse first.

## D. Investment gates

Planning ranges in engineer-days for one Metal/Koru engineer, conditional on the preceding evidence. Each row can end the program with a useful result.

| Order | Work and cost | Evidence required to proceed |
|---|---|---|
| 0 | Current-compiler Echo comparison, 0.5–1 day plus builds | Same-scene hashes, matched wall and attribution, identical dumps. Stop if the budget is met. |
| 1 | Embedded control sweep, 1–3 days | Host frame tails, waits, active surfaces and memory. Verify each control against its isolated resolve and browser reference. Establish the actual heavy-scene budget. |
| 2 | Isolate serial component state, 5–10 days | Two scenes alternating sizes, clips, window order and lifetimes match separate serial runs byte for byte. Valuable for embedding alone. |
| 3 | Compile a simple solid-only second consumer, 5–10 days | Demonstrate mixed serial/parallel components. Count draws, bytes and GPU cost on real eligible runs. Stop if savings vanish at the host boundary. |
| 4 | Tagged winding, clip updates and repair, 15–30 days | Exact holes, self-intersections, repeated hits, deep siblings, pop/re-entry and forced pass splits. Reject unresolved precision or tile regressions. |
| 5 | Heavy-scene eligibility, 20–45 additional days | Add gradients, stroke union, images, feathers and blend barriers as fixtures demand. Require full Echo byte parity and a repeatable wall win before opt-in. |
| 6 | Optional static templates and dependency sorting, 5–15 days | Fund only if measured record building or batch breaks still dominate. Compare dynamic edits against the unspecialized consumer every tick. |

For every renderer change preserve the 17-fixture serial gate. Compare raw output with the pinned serial renderer at identical size, sample count, clock and inputs, maxdiff 0 on every supported frame. Include extended Echo, clip_tests, clip_anim_nodes and path_effect_feathers, cold and warm caches and repeated runs. Keep multi-tick browser comparisons and visual review separately. Exact serial agreement inherits any existing browser differences. Unsupported fixtures stay explicitly outside parallel eligibility.

## E. The smallest next action

Spend **1–2 hours of operator time plus a clean build** on one archived-versus-fresh Echo pair. Save the compiler and binary hashes, compare frame bytes and inspect whether generated traversal, CPU submission or GPU drain moved. One pair validates the setup. Complete milestone 0 before funding a second renderer. If only large scenes miss budget, keep controls serial and make the next deliverable a measured list of heavy components that justify the second path.
