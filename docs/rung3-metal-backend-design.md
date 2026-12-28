# Rung 3 · Compiling a scene for Metal

**Design baseline f283c62 · experimental implementation selected by `--build=tiles`**

I recommend testing **independent sample masks followed by ordered compute compositing**. The compiler assigns every paint its position and every silhouette its own storage identity. A GPU worker can calculate a cloud edge while another calculates the moon behind it. Only the worker writing their common pixel needs to know which comes first.

The first milestones are a census and a small GPU experiment. Stop there if exact coverage, memory or measured cost rules this out. The biggest risk is trading a CPU submission bottleneck for GPU bandwidth and repeated work on partial pixels.

## What the compiler can change

[Roadmap rung 3](../ROADMAP-compiler.md#L54) calls for the same render vocabulary to produce real pixels. [Metal already runs](../spike3/index.metal.kz#L8734). Even the measured baseline decodes and orders the scene at compile time. Today that knowledge mostly survives as a sequence of calls. A known cubic still enters a mutable path. A cached mesh still participates in stencil operations. The proposed compiler also emits the **dependencies, memory layout and submission groups** for those calls. Preserve the current renderer as an independently selectable control.

The following evidence comes from the four studies in `~/src/koru-rive-perfbench/docs/`. The figures describe older revisions. All counts proposed below for the new path are models to test.

| Study | Observation | Consequence |
|---|---|---|
| Encoder economics · `encoder-economics-verdict.md` | M2 Pro, Echo Main_Artboard, 1024×884, unbound root machine, 1/30 s, frames 10–319. Koru 5fc91dd MSAA1 averaged 1,161.80 draws, 1,135.70 pipeline sets, 18.16 render encoders and 1,473,760 logical vertex-stage bytes. C++ ab31250 machine averaged 91.96, 90.96, 4 and 152,491. Both committed once. | Attack work inside the command buffer. Keep payload, bandwidth and time separate. C++ animation 0 averaged 166.07 draws. Its historical 1.95 ms cannot price this machine run. Even the machine images disagreed materially. |
| Merge census · `merge-run-census.md` | Zero adjacent savings across 360,157 draws. All 4,650 tempting pairs were parent→child. The optimum under conservative overlap rules saved 5.11%. Dropping fragment binding differences still required at least 1,053.63 groups/frame. | Moving constants to buffers alone leaves the forced alternation. Remove shared winding and destructive clip writes from the submission contract. |
| C++ economics · `cpp-submission-economics.md` | Raster ordering tags winding by path ID, packs paint records, tightens clip bounds backwards, groups disjoint work and emits contiguous patch ranges. One tessellation draw serves many spans. A replaced ancestor can still require another clip update. Nested scalar coverage uses minimum. | Borrow indexed records, reader bounds and contiguous emission. Sample intersections and retained ancestors need a different representation. The study’s 200/184/108 scenario is illustrative. Use measured counts for sizing. |
| Stable runs · `compile-stable-runs-decision.md` | 4,997/5,156 positions stable over 240 frames **after removing inherited transform** (96.92%). Including placement leaves 3,335 and including clips leaves 3,303, only 231/415 paints or images. Estimated net saving from bulk paths alone was 0–90 µs. | Intern local geometry aggressively. Prove device invariance from source dependencies. A quiet animation interval proves no constant. |

### Echo submission sketch

The measured 1,148.20 main draws reconcile to 281 mark/cover pairs (198 solid, 83 gradient), 440.20 clip/feather calls, 145 triangle-path calls and one image. The 310.29 clip writes already include 58.76 repairs. There were 292 logical pushes. These counts describe different units.

For a single target with hard clips and no dependent reads, aim for **two compute dispatches per nonempty spatial strip** with host-prepared edges. One dispatch covers all required shape and clip tiles. The second processes all destination tiles, including clear pixels. A strip spans the whole viewport when memory permits. No per-paint encoder, scissor, draw, stencil state or repair. The 281 pairs become ordered paint references to independent coverage jobs. Strokes contribute one union per stroke. The photo becomes an indexed texture read at its original ordinal. Clip pushes contribute operands only where readers survive. A paint may require many tile jobs, and several paints may share one job. Count these before forecasting speed.

Total dispatches are the sum of nonempty coverage and composite grids over strips and targets, plus any dynamic binning, effect, source, format conversion and presentation work. Separate dependent grids with tracked encoder boundaries in one command buffer. A fully static mask set can omit the coverage dispatch after initialization. This model excludes positive blur. The historical machine did auxiliary mask, blur and resolve work. Reconcile actual emitted effects on matched builds before comparing timings. Two dispatches for an idealized region say nothing about full Echo latency.

## Compile a plan alongside the verbs

Use the [part selection](../spike3/index.kz#L12) and the [child and root chain construction](../spike3/index.kz#L16373). Collect typed facts while the emitter still distinguishes literals from expressions. Finish each plan after all balancing operations, including the root pop and flush. Link child summaries at call sites. Preserve SVG projection, recorder and software calls. The recorder loses operands and precision. It cannot supply this plan.

Simulate path versions, painted state, contour starts, transform and clip stacks, target scopes and effect consumption at specialization. A second paint can reuse a path. A move after paint resets it. An inner mask consumes it. Copy before trim or dash, even when the result is empty. Emit direct typed slot writers at the original evaluation points and fixed submission calls per region. Discard compiler analysis structures. The GPU reads indexed paint data in order. No frame-time Rive decoder, general verb interpreter or per-asset MSL source compiler.

| Artifact | Frozen at build | Bound or updated later |
|---|---|---|
| Geometry buffers | Intern local controls, contour offsets, closure and fill rules, glyph outlines, mesh indices, bind vertices, UVs and influences. For proven fixed device paths emit quantized edge vertices and row ranges. Pre-expand invariant stroke outlines in their width basis. | Upload immutable buffers once per device. Allocate addresses at creation. Recompute live geometry into disjoint ranges. A static local curve under variable scale retains controls and may require new subdivision. |
| Coverage table | Assign shape IDs by path version, placement expression, rule, stroke/effect recipe, target and sampling profile. Intern equal immutable operands. Record clip parents, inversion, captured matrices and last readers. | Key evaluated reuse by instance and actual input revisions. Equal expressions on different mounts can diverge. Hold dynamic results for one epoch initially. |
| Tile lists | Project constant bounds outward, including stroke joins, caps and AA. Propagate reader unions backwards through clips. Store ordered paint IDs as offsets and counts per tile. Intern repeated lists and represent large full interiors as runs. | Bin live bounds after evaluation. Merge sorted live and static lists by original ordinal. For proven animation envelopes preassign candidate slots and test live bounds. Unknown bounds span the target. Never cull from entry alone. |
| Paint and pipeline tables | Pack constant colors, stops, gradient kinds, blend flags, image descriptors and source links. Emit a manifest of reachable kernel families and buffer layouts. | Create compute pipeline states from embedded libraries once. Start with one winding kernel and one compositor per reachable feature set, e.g. solid-only or mixed gradient/image/blend. Specialize by target region, never split overlapping paint order to group materials. |
| Lifetimes | Compute region dependencies, last use, conservative capacities and alignment. Check host and MSL field sizes and offsets. | Reserve per-flight writable ranges, validate offsets and lengths before submission. Recycle after GPU completion. Retain immutable assets across instances and source versions through their last GPU read. |

Partition at source production/consumption, unknown script effects, target changes and neighbor reads. Schedule independent prerequisites before the main compositor when proven safe. Otherwise preserve partially covered destination samples across the boundary or reject the region until that storage exists. A flush or explicit source resolve defines an image boundary. A change of paint does not. Reject cycles, unbalanced scopes, unknown reachable verbs or capacity overflow with target, frame and ordinal. Never drop a paint.

## GPU coverage and composition

### 1. Produce raw sample masks

Match the [software implementation](../rive/sw_raster.zig#L166) first. Use 16×16 logical tiles and 8×8 sample centers per pixel, stored as two 32-bit words with bit index 8·sy + sx. These are compute work partitions in buffers, independent of hardware tile dimensions. No hardware MSAA, framebuffer fetch, tile attachment residency or replay phases are required.

For the first proof, share Zig geometry preparation. Transform and flatten in f64 using the software finite-chord test at 1/64 pixel, then round endpoints to 1/4096 pixel with ties to even. Precompute static edges during specialization. Generate changed edges on CPU initially. CPU work stops before determining sample membership. Check that compile-time and runtime evaluation produce identical edge bytes.

Assign one workgroup per requested (shape, tile). A simple first mapping gives one lane a pixel. For each subrow, inspect all edges in the shape’s y band, including edges left of the tile. Ignore horizontals and use lower-inclusive, upper-exclusive y. For a rising normalized edge with positive dy, count its signed delta when

> (sampleX − ax) × dy ≥ (sampleY − ay) × (bx − ax)

This is the first-center rule of the software scan without division. Sum before testing nonzero or parity. Include implicit fill closure and union consistently oriented stroke components before painting once. Verify winding range and product width. For example, bounding all fixed coordinates and samples to magnitude below 2²⁹ keeps each product below 2⁶⁰. Use verified signed wide operations or exact split-word products. The CPU scan uses i128 and accepts much larger offscreen values. Reject unsupported ranges explicitly until a checked wider path exists. Clamping vertices changes winding.

Optimize only after measuring edge tests. A row prefix can supply winding entering each tile, with local crossings handled once. A tile with no local edges can be completely inside. Encode empty and full as constants only with proof. Keep boundary bits. Static masks may be generated once on GPU and retained. Cache keys include viewport and sample grid.

### 2. Read immutable clips

Flatten each hard clip chain into a list of raw mask references with polarity. The compositor intersects paint bits with all positive operands and complements of negative operands. A local push captures its matrix at push, even after a transform pop. A world push bypasses it. An empty clip still occupies its place. A zero-strength inner feather uses parent AND silhouette AND NOT translated silhouette. Transform local offsets as vectors. Majority requests use the software intersection profile here.

For A → X,Y → push B → Z → pop B → W, emit X[A], Y[A], Z[A,B], W[A]. A and B can rasterize concurrently. Z reads both. W reads the original A. In the [current shader](../rive/metal/path.metal#L358), B checks A’s token and overwrites it, which can force a fresh A write. Here no shape reads another shape while producing its raw coverage. Repeated ANDs may cost bandwidth. If measured, materialize heavily reused chains into separate immutable output slots in one additional grid reading raw leaves. No pass per depth is necessary.

### 3. Give each destination pixel one writer

The compositor traverses the tile’s ordered paint IDs. Intersect the masks first. Skip empty results. Sample paint at pixel center, compose in encoded color space into premultiplied f32 and retain transparency. Use the [software blend rules](../rive/sw_blend.zig#L55). The only unavoidable local sequence is the ordered set of paints affecting each sample.

A proof kernel can scan for the first effective partial paint, keeping a uniform prefix color. If none occurs, output that color directly. Otherwise, for samples 0 through 63, start from the prefix and traverse the suffix in order for that bit. Accumulate each resulting color divided by 64 in index order. Keep the expanded path once a nontransparent partial paint occurred, even when a later opaque layer makes all samples equal. [Software resolve](../rive/sw_raster.zig#L87) can round differently after expansion. Unpremultiply once, zero RGB at zero alpha and round clamped channels to nearest even after scaling by 255. Write straight RGBA8 bytes for comparison. Preserve a separate premultiplied presentation path.

This deliberately slow boundary algorithm bounds registers and avoids 64 resident float4 values per pixel. Measure suffix length, repeated gradient evaluations and lane divergence. A later compacted queue can assign one group to a divergent pixel, compute 64 samples concurrently and sum in the same order. A parallel reduction tree can change bytes. Keep that experiment separately gated.

### 4. Bound the cost

Echo occupies 64×56 = 3,584 tiles, with four valid rows in the last band. A dense mask tile costs 2 KiB. One padded full-screen mask costs 7 MiB. Even 281 of those would require 1,967 MiB. Fully expanded destination samples alone would take 884 MiB. Neither is a viable default. A 32-bit paint ID per tile for all 415 observed paint/image positions would cost about 5.7 MiB before clipping or sharing.

For M allocated mask tiles and R tile/paint references, budget 2048M + 4R bytes plus directories, edge ranges, slots, textures, output and any retained surfaces. Multiply mutable allocations by actual flight depth. Count reads separately from allocation. Start with a proposed 32 MiB transient mask budget per flight (16,384 tiles), partitioning disjoint destination tile rows, then columns, to fit. Every strip executes its entire paint sequence before recycling memory. A single tile exceeding capacity fails explicitly. Track max and p95 readers, edge visits, strip count, bytes read/written, GPU occupancy and spills. A small allocation with many rereads can still lose.

## Animation and execution

Keep [advance and render](../spike3/index.kz#L16704) authoritative. At creation bind the scene’s own slot storage, resource IDs, scratch and animation state. At each tick process scheduled inputs, bindings, machine transitions and mixes in existing order. Evaluate live operands once per use in the paint epoch. Snapshot borrowed point and stop slices before mutation. Distinguish instance, mount, target and invocation when a child repeats. A time stamp alone cannot identify inputs.

* A color, opacity, stop or visibility change updates paint slots. Preserve ordinals even when a draw is inactive. A revived draw needs valid geometry and current ancestors. Moving a gradient independently changes its inverse mapping.
* A moving rigid cloud keeps its local outline. Update world placement, device edges, tile membership and the matrix captured by its inner clip. Echo previously passed entry while a baked clip drifted by pose 17. A displaced clip invalidates its readers’ intersections, leaving their independent raw masks usable.
* A point, bone, width, trim, dash or number change rebuilds the affected ranges and bounds. Measure world strokes under inverse(base) × CTM and expand in the supplied width basis. Keep glyph templates and bind vertices immutable. Two instances trimming one outline must remain independent.
* Split generated plans at variable topology. A known alternative can select a precompiled branch. Unbounded scripted output needs a separately designed typed producer. Structural edits outside the compiled alternatives require recompilation. Never replay stale order.
* During initial verification rewrite every live slot each epoch. Add revision-based skipping only against forced recomputation. Initialize each flight independently and wait for its completion before reuse. A retained source gets a new version on redraw. Release logical IDs at the specified use and defer physical reuse until readers retire.

## Reuse boundary

| Existing machinery | Proposed treatment |
|---|---|
| [Host Metal build](../rive/metal_build.zig), [device and queue](../spike3/index.metal.kz#L1043), [compute pipeline and dispatch](../spike3/index.metal.kz#L5887) | Extract the Objective-C sends, library loading, command lifecycle, resource allocation and error reporting. Extend the host metallib list. Create only reachable compute states. Existing initialization also builds render/stencil variants and owns global frame state, so sharing requires factoring. |
| [Canvas](../rive/metal/canvas.metal), [frame handling](../spike3/index.metal.kz#L8734) | Reuse presentation quad, target sizing and completion plumbing. Separate capture from tint, crop, filtering, BGRA conversion and BMP export. Test empty transparent frames. |
| [Path shaders](../rive/metal/path.metal), [texture shaders](../rive/metal/texture.metal) | Carry over gradient conventions, straight-source blend functions and UV placement after arithmetic tests. Path mode 12 uses binary attenuation, texture mode 12 uses continuous amount. SW uses binary. Test fractional amount over translucent color. Bilinear premultiplied PNG sampling needs explicit texel/rounding checks. Mesh mip bias −0.5 and implicit derivatives require a separate compute LOD design. |
| [Flattening](../spike3/index.metal.kz#L2560), [stroke shader](../rive/metal/path.metal#L493), [draft](../rive/metal/stroke_expand_draft.metal) | Reuse trim, tangent sampling, skinning math and eligible geometry inputs. The active shader expands padded vertices using float pairs, tangent records and optional 1/16 snapping. The draft has a different work layout and is absent from the library build. Neither emits the oracle’s fixed edges. Validate any port against intermediate edge bytes. |
| [Regional replay](../rive/metal/path.metal#L382), [blur](../rive/metal/blur.metal) | Borrow sparse addressing ideas. Resolved 32×32 RG tiles, packed depth channels, token repairs, 32-phase byte averaging and parent alpha products lose the sample information this plan needs. Keep them on the control path. Positive blur needs independent calibration before sharing even the separable kernel. |

New work includes dependency analysis, generated slot writers, buffer ABI validation, ordered binning, mask allocation, exact GPU edge tests, sample compositing and differential capture. Existing Metal infrastructure reduces platform work. It does little to establish numerical equality.

## Decisions for Lars

Lars authorized the recommended options. The existing Metal path remains the production control.

| When | Decision | Recommendation and reason to reconsider |
|---|---|---|
| Before any build | Separate experimental Metal part or replace the current part in place | Keep a sibling selected at specialization. Preserve the production Metal and macOS routes for interleaved controls. Decide adoption only after matched results. |
| Before the first GPU probe | Buffered compute masks or raster-order path IDs and patch batches | Probe compute first for exact sample ownership and immutable ancestors. Raster ordering offers hardware locality and the C++ precedent, but requires a new patch pipeline and a solution for ancestor preservation and sample correlation. If mask bandwidth dominates, return with a comparison against a fused tile-local compute version and raster ordering. |
| Before pricing performance | Exact 8×8 as the shipping profile or a separate lower-cost sampling profile | Keep 8×8 mandatory for verification. Price it first. Hardware 4× and single-sample results need separate labels and approval. Four-sample compatibility must test all 16 patterns, majority gradients and ordinary consumers. Existing MSAA1 timing cannot establish equal quality. |
| After the census | Host preparation and static tables or GPU subdivision and dynamic binning | Begin with host preparation for exact geometry. Move the measured dominant live stage only if CPU cost or uploads warrant it. Decide retained static mask size versus executable size and startup cost from actual eligibility and peak memory. Approve a device/flight budget before scaling. |
| At first arithmetic mismatch | Exact numerical emulation or a separately specified production arithmetic contract | Keep exact comparison blocking. SW evaluates gradient coordinates, atan2 and source products in f64 before f32 storage. Ordinary MSL float math, fused operations and hardware filters can differ. Try explicit operation order, integer rounding and verified higher precision. Return with first differing operands and measured cost before changing any contract. |
| Before adoption | Required scope and performance target | Recommend six fixtures plus matched Echo machine and autoplay, with a repeatable drained-wall gain at comparable quality. Decide separately whether positive blur, mesh mipmaps, script shaders or additional devices are release requirements. Each needs evidence and its own budget. |

## Verification and stop points

For each stage build the same fixture, artboard, viewport, player profile, playback, VM state, inputs and clock on SW and experimental Metal. Record revisions, asset digest, compiler and shader flags, device, grid and timings. Remove the build copy of the asset and deny all .riv reads at execution as in [check_sw.py](../bench/check_sw.py). Run twice in fresh directories. Require complete frame counts, successful GPU completion and matching time tokens. Compare raw straight RGBA8 byte for byte to SW. Require exact masks, forced-recompute parity and identical outputs under different strip sizes and job permutations. No visual threshold can waive a failed exact gate.

On failure record the first differing ordinal and pixel, slots, quantized edges, raw and clipped bits, source values, destination sample history and resolve. Disable fast math and check contraction and tie cases. A diagnostic run with identical supplied paint samples can isolate compositing. It cannot certify end-to-end paint evaluation. Keep both failures and controls.

Independently use the unchanged browser oracle, paired visual inspection and same-build librsvg at representable entry poses. Report exact unequal counts, channel deltas, alpha, region errors and browser disagreement separately. Preserve known external differences including the missing angular panel, trim sampling and miter residual, and Echo SVG backdrop dithering. An SW match establishes fidelity to SW. It cannot turn a browser discrepancy into a pass.

| Stage | Evidence required before proceeding |
|---|---|
| 0 · Plan census | Reconcile every Echo paint, path version, clip ancestry and effect against full-precision calls on autoplay and machine. Count proven static paths, device edges, dynamic slots, tile references, depth, fan-out, mask bytes and estimated strip counts. Exercise two instances with different trims and one late point edit. Stop if ordering or capacity is unaccounted for. |
| 1 · Coverage experiment | Direct solid verbs, hole, reversed translucent overlap, repeated and complementary half clips, A/B/pop/A, offscreen enclosing contour and partial last tile. Require exact SW bytes and raw bits. A wrong scalar product must fail both half tests. Price an Echo-derived overlap workload with actual geometry distributions. **Review cost and memory before funding the rest.** |
| 2 · First compiled animation | Source-free ball entry and 32 poses with [motion checks](../bench/check_sw_motion.py), both browsers, wrap and centroid. Force a contour across a captured clip after transform pop. Entry alone misses this defect. |
| 3 · Geometry and paints | click_event art-2 fill/stroke overlap, parity, cubic strokes, gradients including the mathematical angular sweep, fractional additive amounts, trim_path_linear, dash, hello_world outlines and a bound number run. Compare all bytes and isolate precision failures before proceeding. |
| 4 · Echo | PNG, shifted inner exclusion and live mounts. Repeat [Echo’s 32 poses](../bench/check_sw_echo.py) against SW and both browsers, including phase, clock, grille, moon, rain and sky. Reject a delayed series and a frozen clip. Grade unbound machine separately at matching ticks. |
| 5 · Submission and adoption review | Repeat all gates with caches on/off and multiple flights. Compare CPU, GPU, wall, startup, memory and build costs under matched conditions. Keep the experimental path isolated if the gain is absent. |
| Separate extension | Verify four-weight deformation, UV flip, single diagonal ownership, source redraw and release against SW. Encoded mesh mip selection, arbitrary scripts and positive blur lack equivalent full SW proof. |

[Positive blur calibration](rung3-sw-raster-design.md#calibration-results-after-milestone-e) still needs a measurable nonzero step response. Keep the explicit unsupported result until then.

### Timing discipline

Rebuild the current control at the same revision. Run Echo Main_Artboard at 1024×884, 1/30 s, unbound machine 0, separately from animation 0. Confirm visible work, inputs and tick alignment before pricing. Prebuild and alternate control/candidate/candidate/control and reverse blocks of 320 frames, summarize frames 10–319, repeat and report paired distributions, load and thermal drift. Reject blocks with load jumps over three points. Keep readback and detailed instrumentation out of timing. Drain both paths identically. Report legacy MSAA1 separately if no quality-matched control exists.

Count actual API sends in diagnostic runs, including compute dispatches, bindings, barriers, encoder starts, uploads, masks, repairs and commits. Measure preparation, encode, GPU duration, drained wall, peak resident and transient bytes, cold creation, binary size and compiler time separately. Require repeatable wall improvement beyond run variability with intact correctness before promotion. Fewer draws alone cannot carry that decision.

## Experimental backend verification

Select `--build=tiles` for the headless Metal path. [Compiler lowering](../rive/tile_lower.zig) packs literal contours and emits fixed paint and mask ancestry. [Host preparation](../rive/tile_plan.zig) evaluates live edges and builds bounded tile lists. [Metal](../rive/metal/tiles.metal) produces the membership bits and consumes them in order. The [synchronous host](../rive/metal/tiles.m) uses one command buffer per strip and copies back straight RGBA8. This first implementation still rebuilds device geometry and bins each frame. It has no resident static mask cache or multi-flight scheduling.

Run from the repository root on a Metal Mac. Give each fixture a fresh evidence directory.

- `bash bench/check_tile_probe.sh` verifies raw membership bits and resolved bytes.
- `python3 bench/check_tiles.py ball_test NEW_DIRECTORY --motion` builds both arms and compares two isolated runs per arm. Repeat for `echo_show_demo` with `--motion`, then with `--motion --machine`.
- Run the same command without motion for `click_event`, `hello_world`, `gradients` and `trim_path_linear`.
- `bash bench/check_tile_effects.sh TRIM_DIRECTORY/tiles` runs independent dash, trim and bound-digit cases with the generated handlers. These direct tests supply their own geometry outside the fixture’s fixed layout.

The 8×8 sample profile and exact SW gate apply throughout. Current limits include positive blur, dynamic child and script topology, offscreen sources and encoded texture meshes. Keep production Metal selected for existing consumers pending a separate adoption decision.
