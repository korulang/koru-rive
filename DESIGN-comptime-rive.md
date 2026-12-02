# DESIGN: Rive as a compile-time asset

Goal: stop reimplementing a *runtime* and make `.riv` a *source language*.
A comptime `[transform]` reads the `.riv`, decodes it, and emits a bespoke
Koru type + a straight-line renderer. The result is indistinguishable from a
hand-coded leaf node. Rive becomes a compiler; Omni sees only ordinary leaves.

## Architecture

```
[transform] (Zig)  ── read .riv ── decode ── emit AST
    │
    ├─ MyScene  (bespoke type, generated per-file)
    ├─ typed setters  (from SM inputs + ViewModel schema)
    └─ renderer = straight-line calls to the render vocabulary
                  (path.move / draw.fill / …), resolved via [metal]part
```

- Render vocabulary (`path.move`, `path.line`, `path.cubic`, `transform.push`,
  `draw.fill`, `draw.stroke`, …) = flows in `render.metal.kz`, pulled in by
  `[metal]part`. The generated renderer only *names* these flows; it never
  mentions Metal. The part-file system routes them, exactly as for hand code.
- The whole thing monomorphizes to straight-line Metal: zero dispatch, zero
  object graph, zero runtime decoder, no effect branches.
- The decoder's *semantics* are already oracle-checked (rive/index.kz op
  stream). The new work is emission + variant resolution, not decode logic.

## Interface (SETTLED 2026-12-02 — one nominal `Scene`, one obligation)

Each `.riv` compiles to its own module (e.g. `kr/scenes/hunter-x`) declaring its
own `Scene`. The type is **nominal with module affinity** — `hunter-x:Scene` and
`button-y:Scene` are distinct affinities that cannot interchange (the proto
rule: same thing is by NAME ONLY). The only obligation in the file is the scene:

```
~pub tor create { } -> *Scene<instance!>            // mint; default SM active
~pub tor render { s: *Scene<instance>, frame: *Frame<frame>, t: f64 }
~pub tor set.hover { s: *Scene<instance>, value: bool }    // typed SM inputs
~pub tor set.level { s: *Scene<instance>, value: f64 }
~pub tor fire.click { s: *Scene<instance> }                 // trigger input
~pub tor start-sm { s: *Scene<instance>, sm: string }       // SM selection (comptime switch)
~pub tor stop-sm  { s: *Scene<instance> }
~pub tor get-sm   { s: *Scene<instance>, sm: string } -> *Sm  // borrow, added on demand
~pub tor free { s: *Scene<!instance> }
```

- **State machines are NOT first-class** — they are authored (fixed count), live
  inside the scene struct as per-layer state (`{ current_state, elapsed }`), and
  follow the scene's lifecycle. `start-sm`/`stop-sm` select among the authored
  set; inputs route to the active SM. The `sm: string` forms are a comptime
  `switch` over the authored names.
- **`get-sm` is a bare borrow** (`*Sm`, no phantom) — a view into the scene's
  memory; it mints no obligation. Phantom state tracks ownership only, so the
  type-state stays one-dimensional (just `*Scene<instance!>`).
- **The common contract is a thin `tor`** (`render`/`free`), the Koru equivalent
  of an interface but not a first-class concept — it's what lets Omni treat "a
  scene" as one kind of leaf without knowing which `.riv` it came from, while
  the instance obligations stay nominal.
- **Distribution**: a theme/package ships as a compiled artifact (dylib/exe),
  not `.riv` + a runtime — the comptime compiler already produces
  self-contained, monomorphized code, so "a scene" is just a library.

## Decisions

1. **Static vs dynamic split** (comptime decides per property): bake static
   geometry/transforms/colors; leave keyframed/SM-driven values as parameters.
2. **Keyframes-as-data** (RESOLVED): `KfTrack` + one generic `evalKf`. Rive is
   a *frontend* that produces a typed keyframe stream; the substrate outgrows
   Rive. Code is a LATER hot-path specialization, not the default.
3. **Inject, don't global**: `clock` is a `render` arg. Each leaf is its own
   instance (own SM state + bound values). Purity/replay = absolute-time form.
4. **No general expression language** in `.riv` (keyframes + easing + SM
   conditions + finite data-binding converters) — the stream is pure data, so
   the "no expressions" surprise is a feature, not a gap.
5. **Nominal `Scene` types** (module affinity): each `.riv`'s `Scene` is a
   distinct affinity; non-interchangeable by construction. The type system does
   the work the runtime used to.
6. **SMs are scene-internal** (authored, fixed count) — never a first-class
   obligation. `start-sm`/`set.*` route through the scene; `get-sm` is a bare
   borrow.
7. **Common contract = thin `tor`** (`render`/`free`), not a first-class
   interface — Omni's generic "draw any scene" hook, with nominal instances.
   The interface is just a **phantom state** (`*Scene<common/interface>`), and a
   scene publishes it with a zero-cost **borrow re-tag**
   (`as-scene { s: *Scene<instance> } -> *Scene<common/interface>`) — no
   ownership churn, no "un-cast" before `free`. Emerges when Omni needs it.
8. **Distribution = compiled artifact** (dylib/exe), not `.riv` + runtime — a
   theme ships as a self-contained library.

## What goes away

- Runtime object graph → no SoA needed for Rive.
- Op array / tagged union / `kind` dispatch / effect branches.
- Runtime string lookups for inputs (comptime name→id).

Only per-instance animation state survives (clock, SM state, bound values),
and it's a few typed fields, not a graph.

## Spikes (ordered by risk — all small, all about the *new* mechanism)

1. **Gate — variant call from emitted AST.** ✅ DONE — see "Spike 1 — RESULT" below.
   A `[transform]` emits a `tor` whose body calls `path.move(…) |> draw.fill(…)`;
   those flows live in `render.metal.kz` via `[metal]part`. Prove it compiles to
   a straight-line Metal call, no dispatch. *(This is the "call back into the
   variant system" question — make-or-break.)*

2. **Comptime IO + emission.** ✅ DONE — see "Spike 2 — RESULT" below.
   A `[transform]` reads a `.riv` at compile time and emits a `tor` with
   file-derived facts baked in (artboard count, names). Proves comptime-IO +
   AST emission plumbing.

3. **End-to-end static scene.** ✅ DONE (v1) — see "Spike 3 — RESULT" below.
   A static `.riv` → decode → straight-line renderer → Metal. Reuses the
   oracle-checked decode; validates the full pipeline on the degenerate
   (static) case.

4. **Keyframe-as-code.** One animated property → generated `eval_*(clock)`.
   Validates the static/dynamic split and the code-vs-data dial.

## Confirmed syntax (read from source)

- **Gated part files** (oshun/canvas/index.kz):
  `~[build == macos]part macos` — the part body lives in `index.macos.kz`,
  joined only under that build flag; otherwise never parsed, never emitted.
  Decls merge into the module; "the signatures are identical by contract."
- **Comptime transform** (proto.kz / store.stripe.kz):
  `~[comptime|transform]pub tor X { expr, item, program, … } -> SiteResult`
  and `~[transform]proc X|zig { … }` returning `.{ .transformed = .{
  .replacement = ast.Item{ .flow = ast.Flow{ .body = ast.rootSite(inv,
  continuations, loc), … } } } }`, where `inv = ast.Invocation{ .path, .args }`.
- **Type-state** (index.macos.kz): `<state!>` grants an obligation,
  `<!state>` consumes it, `<state>` borrows.

## Spike 1 (gate) — concrete shape

```
render.kz           ~[build == metal]part metal
                    ~[build == recorder]part recorder

render.metal.kz     ~pub tor path.move { f, x, y }   (body → lib/metal …)
                    ~pub tor draw.fill { f, r,g,b,a }

scene-gen.kz        ~[transform]proc load|zig { … }
                      // reads <name>.riv, emits a tor whose body chains:
                      //   path.move(…) |> path.line(…) |> draw.fill(…)
```

Compile with `build == metal`; assert the emitted `render-scene` body is a
straight-line sequence of inlined Metal calls (no dispatch, no interpreter).

## Confirmed AST shape (dumped via `koruc --ast-json`)

A `tor` is an `event_decl` (signature) + a `flow` (body, `impl_of` → the tor
name). A chained body `a(f) | _ |> b(f) | _ |> c(f)` is:

```
flow {
  invocation:  { event: ["a"], args: [{name:"f", value:"f"}], variant: null },
  continuations: [
    { branch: "_", kind: "terminal", binding: null,
      binding_type: "branch_payload", condition: null,
      step: { type: "invocation", invocation: { event: ["b"], … } },
      continuations: [ …nested… ] }
  ],
  impl_of: ["render-scene"]
}
```

- Sequence = `invocation` (first call) + nested `continuations`, each
  `{branch, step: invocation, continuations}`.
- Discard a bare-return value = `branch: "_"`. A **void** event falls through
  on `branch: ""` (empty) — `| _ |>` after a branchless void tor is a shape
  error (`no branch '_'`). The render vocabulary is void, so the emitted chain
  uses `""`.
- This is exactly `ast.rootSite(inv, continuations, loc)` — `store.stripe.kz`
  already builds it, so the transform side is prior art, not new.

Zig constructors (src/ast.zig): `rootSite(invocation, continuations, loc) ->
Continuation`; `Continuation{ branch, binding, condition, node, continuations }`
(`node` = the step; JSON prints it as `step`); `Node = union { invocation:
Invocation, terminal, expression, … }`, so a call step is `.{ .invocation = inv }`;
`Invocation{ .path, .args, .variant }` (`.path` prints as `event` in JSON).

## Open questions (for Lars)

- ~~Default for keyframes-as-data vs keyframes-as-code.~~ **RESOLVED (2026-12-02):
  keyframes as DATA first.** Rive is a stepping stone: the keyframe stream is a
  typed data substrate that outgrows Rive (one generic `(track, clock) → value`
  evaluator, reason-about-able, re-targetable). Code is a LATER specialization
  of hot paths — the two coexist; data is the general default.

## Keyframes-as-data — the substrate (Spike 4)

Rive is a *frontend* that produces a typed keyframe stream; Koru owns the
general evaluator. The `.riv` keyframe structure decodes to:

```
KfKey   = { frame: f64 /* ticks = frame·30/fps */, value: f64|u32|bool, interp: u8, ease: ?{x1,y1,x2,y2} }
KfTrack = { obj_slot: u64, prop_key: u16, keys: []KfKey }   // sorted by frame
```

- Source: flat `KeyedObject(objectId=slot) → KeyedProperty(propertyKey=key) →
  KeyFrame*(frame/interpType/interpolatorId/value)` stream (parentId=-1).
- Interp: `0`=hold (no lerp), `1`=linear, `3`=cubic (ease via `interpolatorId`
  → CubicValueInterpolator/CubicEase, props 63–66 = x1/y1/x2/y2, `kfEaseFactor`
  solves `x(t)=u` then `y(t)`).
- Evaluator: `evalKf(track, clock)` — clamp outside range, binary-search the
  segment, then hold/lerp/cubic. One shared function; tracks are baked data.

This is the "no general expression language" note resolved in our favor: the
stream is pure data, so a future non-Rive keyframe source drops in as the same
`KfTrack` shape. The runtime never sees `.riv`-shaped logic.

### Spike 4 — status: clock wired ✅ (2026-12-02)

[`rive/rive_core.zig`](</Users/larsde/src/koru-rive/rive/rive_core.zig>) carries
`extractTracks` + `evalKf`. [`spike3/index.kz`](</Users/larsde/src/koru-rive/spike3/index.kz>)
now: injects `clock` into `render-scene { f, clock }`, extracts the ball's
`Node.y` track, **bakes it as data** (`var __kf_y_keys = [_]KfKey{…}` + a thin
`fn __eval_y(clock) = evalKf(&__kf_y, clock)`), and emits the animated property
as `transform.push(.g = __eval_y(clock))` — not a baked literal.

The injection seam is the `mark-multiples` prior art: the transform returns
`SiteResult.appended` = an `inline_code` item with `.module = flow.module`, so
the generated track data lands in the SAME module as the renderer and is
directly referenceable. No new compiler mechanism needed.

Remaining clock reconciliation (tick↔host-frame, `frame·30/fps` + speed/loop) is
DONE at the model level: `KfTrack` now bakes `speed`/`loop`/`duration` (from the
owning `LinearAnimation`: props 58/59, duration = last keyframe tick), and
`evalKf` applies `clock·speed` then loop-wraps (`posModF64`, `0`=clamp `1`=wrap
`2`=ping-pong) — the exact `nestedAnimTicks` model. Still out of scope: the
SM-state `speed` (prop 199) and the oracle harness's double-advance
(`advanceAndApply` + `advance` in dump.cpp), both documented parity artifacts.

---

## Spike 1 — RESULT: gate PASSED ✅ (2026-12-01)

Proved end-to-end. Files: [`spike/index.kz`](</Users/larsde/src/koru-rive/spike/index.kz>)
(part dispatcher + `[transform]` `load` + `render-scene`), [`spike/index.metal.kz`](</Users/larsde/src/koru-rive/spike/index.metal.kz>)
(the `[metal]part` bodies), [`spike-gate.kz`](</Users/larsde/src/koru-rive/spike-gate.kz>)
(entry). Build: `koruc build spike-gate.kz --build=metal -O ReleaseFast`.

The emitted `render-scene` body is **straight-line, no dispatch**:

```zig
fn __koru_handler_impl(f: i64) void {
    _ = koru_kr.koru_spike.move_event.handler(.{ .f = f, .x = 10.0, .y = 20.0 });
    _ = koru_kr.koru_spike.fill_event.handler(.{ .f = f, .r = 1.0, .g = 0.0, .b = 0.0, .a = 1.0 });
}
```

`move_event`/`fill_event` resolve to `spike/index.metal.kz` (the `>>> PROC: move
[index.metal.kz:9]` comment proves the part join), all handlers are
`pub inline fn`. Negative control: without `--build=metal` (defaults to
`build=macos`) the part does NOT join → `unknown tor 'kr.spike:move'`. So the
part gate is real, and the emitted subtree resolves through it exactly like a
hand-written body. The make-or-break question is answered: **Rive-as-compiler
is viable.**

### Four non-obvious corrections the spike forced (all now in the code)

1. **`std` is not implicit in a plain `~proc` transform.** `field.kz`/`proto.kz`/
   `constructor.kz` all declare `const std = @import("std");` at module top;
   a plain `~proc` without it dies at backend compile (`use of undeclared
   identifier 'std'`). (`~[transform]proc` — the machine-convention form — does
   inject it; the bare-return `~proc` + `-> SiteResult` form does not.)
2. **Every emitted slice must be ARENA-allocated.** Stack arrays (`&move_args`,
   `&.{fill_cont}`) dangle after the proc returns; the walker reads garbage
   `continuations.len` and overflows into `OutOfMemory`. Allocate args,
   continuations, and the path via `allocator`.
3. **Emitted paths must be module-qualified with the IMPORT-derived name.**
   `flow.module` is FILE-derived (`index`), not the qualifier. Use
   `ast.homeModule(program, item)` (walks the enclosing `module_decl` chain for
   `logical_name`, `kr.spike`) — `orelse flow.module`. A bare `["move"]` is
   never re-canonicalized (grafted subtrees are exempt), and `flow.module`
   gives the wrong name (`index:move`).
4. **Void fall-through branch is `""`, not `"_"`** (see the AST-shape note
   above).

The transform (in `spike/index.kz`) is the minimal template to clone for
Spike 2: read `.riv` at comptime, then emit the same shape with file-derived
verbs + values instead of the hardcoded `move |> fill`.

---

## Spike 2 — RESULT: gate PASSED ✅ (2026-12-01)

Files: [`spike2/index.kz`](</Users/larsde/src/koru-rive/spike2/index.kz>)
(part dispatcher + `[transform]` `load-riv` + inline Rive header/object walk),
[`spike2/index.metal.kz`](</Users/larsde/src/koru-rive/spike2/index.metal.kz>),
[`spike2-gate.kz`](</Users/larsde/src/koru-rive/spike2-gate.kz>).
Build: `koruc build spike2-gate.kz --build=metal -O ReleaseFast`.

The transform reads `hunter_x_demo.riv` **at compile time** (the backend runs
the proc, so `std.fs.cwd().readFileAlloc` in the transform IS the user's
comptime), walks the wire format, and emits **one `fill` per artboard** —
data-dependent, straight-line, no dispatch:

```
spike2 load-riv: 10034 objects, 11 artboards
  artboard 0: Main Menu … 10: Light Effect
```

Emitted `render-scene` body = exactly eleven `fill_event.handler` calls with
`r = 0.0 … 10.0` baked as literals. Proves: comptime IO ✓, file decode ✓,
string capture ✓, variable-length straight-line emission ✓.

The inline decoder is a MINIMAL subset (185-key field map resolved from
`rive/index.kz`'s `prop_entries` + the file's TOC stream), just enough to
count artboards and read `name` — NOT the full decode.

### Spike 2 gotchas

1. **`std.ArrayList(T).init(allocator)` is gone** in the compiler's Zig 0.15 —
   use `std.ArrayList(T).empty` + `.append(allocator, x)` (matches rive/index.kz).
2. **Rive field stream = `ceil(nkeys/4)` u32 words**, not 16-keys-per-word.
   The decoder's `bit: u4` counter reads a fresh word every 4 keys (only bits
   0–7 used). "2-bit field idx per key, u32 LE stream" is misleading; skipping
   `ceil(nkeys*2/32)` words misaligns the object walk.

### Spike 3 fork — RESOLVED ✅ (option A, no compiler change)

Spike 3 needs the FULL decode. The transform runs in the BACKEND, which has a
fixed module set — but the gate experiment proved **a transform can
`@import("path/to/file.zig")` a program-relative Zig file** (resolved relative
to `backend_output_emitted.zig` in the output dir; Zig still honors relative
file paths in the transform context). So option A needs no koruc change:

- Extracted the wire-format decoder (tables + helpers + object-graph walk,
  verbatim from `rive/index.kz`) into [`rive/rive_core.zig`](</Users/larsde/src/koru-rive/rive/rive_core.zig>)
  — self-contained Zig, 363 type-keys + 680 prop-entries + `decode(allocator,
  bytes) → Decoded{ objects, artboards }`, runtime state dropped, caller
  allocator instead of `hotHeap`.
- [`spike2/index.kz`](</Users/larsde/src/koru-rive/spike2/index.kz>) now
  `@import("rive/rive_core.zig")` and decodes via it (11 artboards, correct
  names) — the inline decoder is gone.

`rive_core` is now the comptime decoder infrastructure; the runtime
`rive/index.kz` stays as the oracle-checked reference until the design's
"what goes away" list retires it.

---

## Spike 3 — RESULT: end-to-end static scene ✅ (2026-12-01)

Files: [`spike3/index.kz`](</Users/larsde/src/koru-rive/spike3/index.kz>)
(transform: static shape walk + emit), [`spike3/index.metal.kz`](</Users/larsde/src/koru-rive/spike3/index.metal.kz>)
(render vocabulary), [`spike3-gate.kz`](</Users/larsde/src/koru-rive/spike3-gate.kz>).

The transform decodes `ball_test.riv` via `rive_core`, walks artboard 1's
shape tree (`Shape → Ellipse + Fill → SolidColor`), and emits a straight-line
renderer. **Geometry matches the oracle byte-for-byte** — the ball ellipse:

```
transform.push (a=1 b=0 c=-0 d=1 e=148.66667 g=159.66667)
path.move (0, -78.333336)
path.cubic (43.26231, -78.333336,  78.333336, -43.26231,  78.333336, 0)
path.cubic (78.333336, 43.26231,  43.26231, 78.333336,  0, 78.333336)
path.cubic (-43.26231, 78.333336, -78.333336, 43.26231, -78.333336, 0)
path.cubic (-78.333336, -43.26231, -43.26231, -78.333336, 0, -78.333336)
path.close
draw.fill (r=0.149 g=0.329 b=1.0 a=1.0)   # ff2654ff
transform.pop
```

vs oracle `drawPath color=ff2654ff verbs=6`: `V 0 0 -78.3333`, four `V 4 …`
with `43.2623/78.3333/…`, `V 5` — identical. `transform x=148.6667` matches;
`y=159.667` is the BASE `Node.y` while the oracle's `216.997` is the frame-0
**keyframe** (the ball's `Node.y` has KeyFrameDouble 216.997@0 → 137.98@30 →
216.997@60). That is Spike 4 (keyframe-as-code), not a walk bug.

### Ported helpers (static subset, verbatim math from rive/index.kz)

`Mat2=[a,b,c,d,tx,ty]`, `matMul`, `localMat` (rot/scale/x/y → `[c·sx, s·sx,
-s·sy, c·sy, x, y]`), `worldMat` (compose up parent chain, artboard typeKey 1
excluded), `synthParametric` (Ellipse/Rectangle), `buildPath` (cubic rings →
move + N·cubic + close), `paintColor` (Fill/Stroke → SolidColor child).

### Spike 3 gotchas

1. **Ellipse origin**: `originX`/`originY` (props 123/124) DEFAULT to 0.5 and
   the offset is `-origin·size` (not `+origin·size`). `ecx = -ox·w + w/2`.
   Getting this wrong offsets the whole path by `(rx, ry)`.
2. **Dotted verb paths**: the emitted invocation path for `path.move` etc. must
   be multi-segment (`["path","move"]`), not one literal-dot segment — the
   render vocabulary tors are dotted, so the transform splits on `.`.
3. **Float literals**: `{d}` on `-0.0`/whole floats emits `-0`/`1` (ambiguous
   int literals). `ff()` appends `.0` to whole-number reprs.
4. **SolidColor default**: a SolidColor child WITHOUT a color prop uses Rive's
   `SolidColorBase` default `0xFF747474`, not black.

### Spike 3 scope now covered (all geometry byte-exact vs oracle)

- Ellipse (ball_test) — path + fill exact.
- Rectangle (rotation_constraint) — path + fill exact; the only divergence is
  the rotation CONSTRAINT (26.5°), the animated/constraint pass.
- PointsPath + StraightVertex (coin, diamond) — move + lines + close.
- PointsPath + CubicDetachedVertex (coin, curves) — move + cubics + close.
- Fill (solid color + default) + Stroke (thickness/join/cap).
- Polygon/Star/Triangle (added, not yet oracle-validated).

### Next

- Remaining static: corner radius (rounded corners), gradients, clipping.
- Animated/constraint pass: keyframes (Spike 4) and constraints
  (rotation/translation/scale/IK) — the ball's `Node.y` track and the
  rotation_constraint's rotation are both this.
- Then a genuinely static multi-shape asset rendered end-to-end.



