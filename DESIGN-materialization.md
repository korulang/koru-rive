# Retained drawable materialisation — the rewrite that would reach 1×

Status: **not started, not recommended**, written up so it can be picked up later.
Written against `51ae36b`. Companion record: `PERF.md`.

## Why this exists

Measured state at `51ae36b`: `component_list_follow_path` artboard `Main`,
607 ops/frame, **0.067 ms/frame** eval+emit (raster excluded).
rive-cpp's advance+draw+materialised-op-list on the same machine: **7.31 µs**.
That is ~9×.

Every micro-optimisation has been tried and measured; the campaign record in
`PERF.md` lists what paid and what did not. What remains is not a missing memo.
It is a difference in posture:

- **rive-cpp** builds each instance's drawable list and its geometry at load.
  A frame only updates transforms and paints, then appends already-resolved ops.
- **this runtime** re-enumerates the scene and re-derives every drawable's
  inputs per frame, per instance.

## Current cost model (measured, `PERF.md`)

| | share of frame |
|---|---|
| op records (607 × 192 B = 116 KB) | ~14% |
| geometry + op emission | ~46% |
| per-cao resolution (pre-writes, shadow fill) | ~18% |
| advance | ~5% |
| other bookkeeping | ~17% |

Per op: ~110 ns. Reference: ~11 ns.

Two findings bound what this rewrite can win:

- The **dispatch** the plan would hoist is cheap. Five separate per-frame
  lookups were indexed during the campaign (proxy scan, image O(n²), VM-value
  scan, row→artboard map, per-paint colour scan); all but the first measured 0.
- **Geometry caching does not pay** where it was tried: shape contours across
  rows earned 1%, text glyph geometry across frames earned 5% (already
  committed as `51ae36b`). Shapes are 4–13 points; text's residual cost is the
  op-emission loop, not the glyph build (`txE` measures 0 with the memo in).

## What "materialised" would mean here

Today, per frame: `collectOps` → `buildInstanceTree` → `advanceInstanceTree` →
`smResolveEmit` → `collectArtboardOps` walks the artboard's owned objects
(`ownedBy`), dispatching on `type_key`, resolving paints/clips/geometry inline,
and appending `OpRec`s. The row loop calls `collectArtboardOps` once per
component-list row.

Target: at load, per artboard **definition**, build a plan. Per frame, per
**instance**, update state into the slot and replay the plan.

### 1. Plan builder (load time, per artboard definition)

A record per drawable, in emission order, carrying everything that does not
vary per instance:

- emission order: today's reverse file order, with nested-mount splice points
  (`emitNestedMountOps`) and layout-proxy injection positions (the
  `proxyAt`/`proxyTrig` construction in `collectArtboardOps`) resolved into
  explicit positions;
- drawable kind (`Shape` 3 / `Text` 134 / mounts 92,451,452 / text-input
  571,572) and object index;
- paint objects already located: for a shape, its fill/stroke children and for
  each, its `SolidColor`(18)/gradient(17,22) child, feather(533), trim(47);
  today these are found by `childrenOf` scans per paint per frame;
- the clip set for the drawable (`csListForObj`) and where its push/pop sits;
- for text: the ordered run list, so `emitTextDrawableOps`'s run scan goes away;
- a **static/dynamic flag** per drawable: whether any of its own or its
  ancestors' props are keyframed or bound (`hasKeyframed`, `boundStaticProp`).
  Static shapes are the only ones whose geometry may be materialised at load.

### 2. Per-instance state

What exists: `InstanceState` with a `slab` of `ObjState`
(`local`, `world`, `opacity`, `render_opacity`, `child_opacity`, `ik_rot`,
`flags`), plus the write store.

What is missing:

- **paint colour slots** — today resolved at emit by `propColorAnimAmbient`;
  materialisation wants one slot per drawable per paint, written in the apply
  pass and read by the replay;
- **clip bookkeeping** — the push/pop structure is currently derived during the
  walk from `clipStack`/`clipPops`/`wantCs`; it should become plan structure
  plus instance state (which clips are open for this instance);
- **text geometry handle** — the cache in `51ae36b` keyed on a hash of resolved
  inputs should become a per-instance handle invalidated by epoch (see 3).

### 3. Dirty / epoch tracking

`51ae36b` keys text geometry on a hash of resolved inputs — the one cache in
the runtime whose key is not an identity or an epoch, and the one that could go
stale silently. The materialised design should replace it with a per-object
epoch: bump `epoch[obj]` in `writeStoreWriteEx` and wherever keyframe values
are applied, and key per-instance products on that. This is a prerequisite for
any further retention, and it would also let `51ae36b`'s risk be retired.

### 4. Replay loop

Iterate the plan; for each record read the instance slot and append ops. No
`type_key` dispatch, no scene scans, no paint/clip search. This is the only
part that changes the hot loop, and it is the smallest part of the work.

## Ordering and parity hazards

These are where the bugs will be. The op stream is byte-compared against
rive-cpp, so any of these being wrong is a hard failure, not a visual one:

- draw order is reverse file order with proxy injection and mount splicing;
- clip push/pop bracketing — CS ancestors, layout clips, and the
  `emptyClips` suppression that truncates a clip section when a drawable
  emitted no `drawPath` (`drewAny` in `collectArtboardOps`);
- text emits one path per run, runs in child order;
- rows are instances of a shared definition: the plan is per definition, so it
  must contain nothing instance-specific;
- `op0()` writes all 22 fields, so a stale or uninitialised field changes the
  hash even when rendering would look identical.

## Verification strategy

**Shadow emitter.** Build plan-based emission alongside the current path, in
the same binary, behind a flag, and compare op hashes per frame per artboard on
every fixture (`oracle/tier1_compare.py` over the 433-fixture corpus). Ship
only when they agree across the corpus repeatedly. Keep the old path as a
reference mode until then.

Instruments that already exist and should be reused:

- `perf_bench_clfp.k` + `PERF_EVAL=1` — the measured axis;
- op-hash equality over all 70 frames — the per-change gate;
- `oracle/authored_parity.py` over a fixture spread — behavioural fingerprint;
- `oracle/check.sh` — joystick op-identical, cl1 golden, 33 gates, leaf
  self-test, input gates;
- `perf_sustain.k` + `sample(1)` — profiling, filtered to the `collectOps`
  subtree (`PERF.md` explains why whole-process percentages mislead here).

## Expected payoff — and the honest ceiling

Materialisation removes the per-cao resolution and the emit-time dispatch:
measured ~6% plus part of the geometry re-derivation.

It does **not** remove the op records (~14%) or the op-emission loop, which is
the dominant remaining term. Realistic outcome on this workload:
**~1.2–1.4×, i.e. 9× → roughly 7×.**

Reaching 1× needs the stronger form: materialise path geometry and text glyph
runs per **instance** at instance creation, and per frame apply only the
transform and paint values. That is the reference's structure. Its cost is not
the lines of code — it is that the semantic decisions (paint resolution, clip
structure, text layout, ordering) currently live in one emit-time walk that is
verified against the corpus. Moving them into a build phase means either two
paths that must stay byte-identical, or one path re-derived and re-verified.

## Recommendation

Do not start unless "match the reference on this benchmark" is a stated goal in
itself. At 67 µs/frame the runtime is ~0.4% of one core at 60 fps; the
byte-exact parity apparatus is the more valuable asset, and it is what makes
adopting a platform or a new consumer cheap.

If it is wanted anyway: start with §3 (epochs), because it retires the one
risky cache and is useful on its own; then §1 (plan builder) as a measurement
behind the shadow emitter; only then §4.
