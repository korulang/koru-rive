# Echo decision — compile stable paths into reusable runs?

**Authorize a 2–4 day probe. Defer the full architecture.** Koru already compiles the artboard into ordered drawing calls. The opportunity is to hand the renderer a complete local path once per use instead of rebuilding it one point at a time. The 96.92% stability result makes that plausible. It says little about how much frame time will disappear.

## 1. The shape

**Today.** In this build, artboard loading happens at compile time. `load-scene` decodes the file, orders draws, works out clip-stack transitions and emits calls. A cubic becomes six coordinate expressions. Every frame, the Metal host takes those numbers and appends another segment to a mutable path, even when the next draw will hit the geometry cache. [Scene 7951–7958, 8111–8153, 12045–12081, 12774–12782, 13015–13029, 13114–13129. Host 2356–2373, 6432–6461.]

**Example.** A dial moves, its outline stays fixed and its fill fades. Generate one immutable array of local segments for the outline. Each frame, apply the current transform, select that array, evaluate opacity, call the existing fill routine and restore the transform. A second paint can share the outline. A changed scale can still require different curve subdivision.

| When | Proposed work |
|---|---|
| Build | Mark literal coordinates where the emitter already chooses a literal or animation expression. For Metal, replace consecutive complete path-building calls with a reference to a shared segment array. Keep the generated call order and ordinary SVG output. The existing image-literal table shows where to emit shared data before `verbChain`. |
| Create an artboard instance | Bind its own animation inputs, resource handles and writable scratch. Share immutable arrays between instances. Never bake a texture address. |
| Each frame | Advance state and apply inputs as today. Evaluate only live fields at their existing point of use. Slots include transforms, changing control points, color, opacity, gradient stops, stroke width, trim start/end/offset, dash and feather settings. Call the existing paint and clip routines in order. |
| At a boundary | End a run before script output, target changes, an uncertain path reset or a change in ordering. Materialize writable segments before a trim or another operation edits them. Resume only with known path and stack state. |

Integration points — Scene 15026–15055 (inner mask consumes the path), 15067–15096 and 15178–15214 (static and live trim), 15360–15398 (paint), 16328–16385 (child, SVG and Metal output), 16649–16660 and 16673–16721 (scripts and frame loop). Host 7443–7469 composes transforms. Host 7569–7590 processes path effects.

**What the experiment established.** Across 240 Echo frames, 4,997 of 5,156 command positions stayed byte-identical after removing just the inherited transform field. With it, 3,335 stayed fixed. Requiring the active clip chain too leaves 3,303, including only 231 of 415 paints/images. A value that happens to stay fixed through one animation is still dynamic if a binding can change it. Only source-proven constants qualify.

## 2. The priced win

**The direct target is roughly 183 µs of instrumented path building, outside the 746 µs paint total.** Echo issues 2,189 cubics and 1,340 other path verbs per frame. The timers themselves read the clock inside each verb and again inside segment append. Production has less work to save. [Host 824–839, 2356–2363, 6432–6461, 7475–7503.]

| Echo CPU scope | Measured µs/frame | Planning estimate of gross reduction |
|---|---:|---|
| Cubic commands | 113 | 20–55 µs if many complete paths qualify. Animated coordinates still need evaluation. |
| Move, line and close | 70 | 10–30 µs from the same change. Path boundaries and current-point updates remain. |
| Solid and gradient paint before ordinary preparation returns | ~168 | 0–15 µs if immutable identity also avoids repeated segment comparisons. Projection and cache misses remain. |
| Remaining solid and gradient work | ~578 | Budget zero. This includes deferred clip preparation, state binding, stencil marks and covers. The proposed runs issue the same Metal draws. |

The last two rows partition 746 µs. The solid encoder and clip setup interval alone was ~309 µs **inside** the 578. The separate 190 µs geometry timer spans multiple draw types. Adding it would double count. Clip reuse priced at 27.3 µs gross is excluded. [Host 5992–6054, 6314–6377, 6379–6389.]

**Scenario, not a measured forecast.** Discount the instrumented verb totals heavily for nested clocks and unknown whole-path eligibility. Assuming roughly one-sixth to half survives those discounts gives 30–85 µs gross from verbs. Allow 10–30 µs for slot handling, path selection and scratch copies. With optional identity savings, plan for **0–90 µs net CPU**, leaving roughly 0.91–1.00 ms against the separate 1.004 ms encode control. Extra copying or a generic command interpreter could regress it.

**Expected wall if fully realized.** With unchanged GPU work, allow zero to full pass-through of that CPU saving. A 2.40 ms run would land around **2.31–2.40 ms**. Across the supplied 2.3–2.5 ms range that gives 2.21–2.50 ms. At the loaded production gate’s 3.773 ms, the equivalent range is 3.68–3.77 ms. These are separate conditions. GPU drain can absorb the entire gain. This change alone is unlikely to reach the historical C++ 1.95 ms.

## 3. Cost and runtime edits

One experienced renderer engineer, working days including the probe. These are estimates for the existing compiled-artboard model.

| Work | Days |
|---|---:|
| Literal-path probe and matched timing | 2–4 |
| Shared arrays, instance slots, mixed animated paths and ownership | 5–8 |
| Invalidation, cache integration, effects and script boundaries | 4–8 |
| Mutation tests, both sampling routes, parity and production gate | 4–7 |
| **Total** | **15–27** |

**Edits must take effect on the next affected draw.** A changed opacity updates a slot. Replacing a point invalidates that instance’s path and dependent cached geometry. A changed contour count, reordered child or new clip invalidates the affected run and its dependent stack transitions. Use the live traversal where one exists. If the renderer has only baked calls for that structure, it needs a rebuilt artboard before accepting the edit. Replaying stale calls is incorrect. General live editing of arbitrary baked structure is outside this estimate.

A particularly dangerous case is a trim on one instance corrupting a sibling that shares its outline. Keep shared arrays read-only and copy before mutation. Preserve contour start, current point, painted state and the rule that an inner feather consumes the current path. Otherwise the next shape can inherit an extra contour.

## 4. Interactions

- **Clip tokens.** Keep pending snapshots, first-use preparation, parent repairs and fresh IDs. A repeated source path says nothing about which coverage is currently in the attachment. Never store a previous frame’s token in a run. [Host 4862–4944, 5023–5038, 5111–5135.]
- **Geometry caches.** Keep draw and effect indices in the same order. Immutable identity plus revision can prove source equality only. Preserve transform, paint, stroke, precision and subdivision checks. A moving outline may reuse local triangles while requiring new device vertices. [Host 641–690, 5195–5233, 6019–6054, 6116–6140, 7569–7590.]
- **MSAA1 and MSAA4.** Place the new path source above the sampling choice. Probe Echo’s single-sample path first. Keep four-sample texture masks, coverage replay and shifted geometry unchanged. Small fixtures can select four samples automatically, so verify explicitly which route ran. [Host 900–904, 3386–3394, 5267–5321, 6021–6054.]

## 5. Minimum probe

1. At Metal emission, select complete, literal, untrimmed paths with a known reset and a single ordinary fill. Allow moving transforms. Emit one bulk copy into existing scratch, preserving all path state. Keep paint, cache checks, clips and Metal commands unchanged. A single binary should switch between original calls and bulk loading.
2. Count eligible paths and displaced cubics first. For each eligible paint compare segment bytes, transform, paint and clip ancestry. Require byte-exact images on all four fixtures and 181 Echo frames. Exercise a changed point after a long static interval and two instances with different trims. Verify that ineligible paths still execute normally.
3. Prebuild, then alternate OFF/ON/ON/OFF and reverse blocks of 320 frames. Reject blocks with load jumps over three points. Measure encode CPU, drained wall, startup and memory separately. Keep per-verb timers off for timing. Check draw counts and cache hits in a separate diagnostic run.
4. **Proposed decision rule.** Fund the larger design only if a representative probe repeatedly saves at least 50 µs of encode time (about 5%) with no wall regression or pixel change. If eligibility is low, report that coverage limit separately. If eligibility is high but time barely moves, stop.

## 6. Recommendation

Approve the literal-path probe and keep the existing generated traversal. Echo’s strongest signal is that local instructions repeat while their placement changes. A bulk path tests the value of that distinction without committing to a new replay engine. Even the optimistic saving leaves a substantial wall gap, so require a measured CPU return before funding dynamic slots or mutation support.

*Sources — Scene = `/tmp/arc-scratch/spike3/index.kz`, Host = `/tmp/arc-scratch/spike3/index.metal.kz`, revision `5fc91dd`. Existing Echo evidence from `/tmp/astra4/ledger.jsonl`, `/tmp/astra3/tess3b` (frames 60–299), and `results/perf/ledger.jsonl` tag `arc-5fc91dd-astra3-r1`. No new measurements.*
