# HANDOFF — the Rive compiler

> **Read this first.** It is written for someone who knows Koru and the Rive
> format but has never touched this repo. It says what the thing *is*, where the
> pieces live, how to build it, and — critically — what is safe for you to do and
> what is not.

## What this is (the North Star)

We stopped reimplementing a Rive *runtime* and made `.riv` a **source language**.
A comptime `[transform]` reads the `.riv` at compile time, decodes it, and emits a
bespoke `Scene` type + a straight-line renderer that monomorphizes to Metal. The
result is indistinguishable from a hand-written Koru leaf node.

Rive is now a **frontend**. The substrate we own is more general than the format:
keyframes, state machines, and the scene contract are all *Koru* abstractions that
happen to be produced by a Rive decoder today and could be produced by any other
source tomorrow.

The demonstrated vertical (all committed, all green):

```
.riv  →  decode  →  walk shapes  →  straight-line Metal renderer
                                 (corners, gradients, clipping, feather, cull)
      →  nominal Scene + create/render/free   (enforced ownership)
      →  typed inputs  (set.* / fire.*)
      →  SM evaluation  (input → transition → active animation)
      →  keyframes-as-data  (every track → __eval_<n>(clock))
```

## File map

| path | what it is |
|---|---|
| `rive/rive_core.zig` | Self-contained comptime decoder: wire format → `Decoded{ objects, artboards }`. Also `extractTracks` (keyframes), `extractSm` + `extractSmInputs` + `smForArtboard` (state machines), `evalKf` (the generic keyframe evaluator). The only thing a transform needs to `@import`. |
| `spike3/index.kz` | **The compiler.** The `~[transform] load-scene` — decode → walk → emit AST. Plus the authored `Scene` surface (create/render/advance/free) and the module-level shape-walk helpers. |
| `spike3/index.metal.kz` | The render vocabulary (`[metal]part` body): `transform.push/pop`, `path.*`, `draw.*`, `clip.*`, `grad.*`. Bodies are no-op stubs — the real Metal bodies are future work. |
| `spike3-gate.kz` | Runnable entry: `create → set.toGreen → advance → render → free`. |
| `repro-segv/` | Minimal repro of a (now fixed) koruc stack overflow. A regression test for the toolchain. |
| `DESIGN-comptime-rive.md` | The settled design doc: decisions, spike history, AST-shape notes. Older than this file; the *current* truth is the code. |
| `oracle/` | The rive-cpp command-stream dump (`./oracle/dump <file.riv>`) — the reference to nudge against. |

There is also a change in the **koru checkout** (`~/src/koru`, commit `f09c78d73`):
the compiler now survives deep straight-line renderers (iterative transform
walker + a 512MB worker thread + a comptime branch-quota bump in the emitter).
Do not touch it; it is not part of this repo.

## Build + test (exact commands)

```bash
cd /Users/larsde/src/koru-rive

# build the demo scene (click_event, input-driven)
~/src/koru/zig-out/bin/koruc build spike3-gate.kz --build=metal -O ReleaseFast -o /tmp/spike3-click

# byte-exact regression anchor (ball_test)
# (temporarily point spike3/index.kz at ball_test and use a bare create->render->free gate)

# trace the emitted path (oracle V-format)
SPIKE3_TRACE=1 ~/src/koru/zig-out/bin/koruc build spike3-gate.kz --build=metal -O ReleaseFast -o /tmp/x

# the oracle (rive-cpp reference) for any asset
./oracle/dump rive-cpp/tests/unit_tests/assets/ball_test.riv 31 0.0333333
```

The regression anchor is **ball_test = 9 emitted verbs, byte-exact**. If you
change anything, rebuild it and confirm the count stays 9 and the geometry
matches the oracle.

## The model, in five bullets

1. **Decode is dumb data.** `rive_core.decode` turns bytes into a flat object list
   with `type_key`, `parent_obj`, `slot`, and `props`. Everything else is built on
   top of that, at compile time.
2. **Keyframes and SMs are data, not code.** A keyframe track is `KfTrack` + one
   generic `evalKf(track, clock)`. An SM is a flat graph + one generic
   `__advanceSm(scene, dt)`. Do not add per-animation codegen — the whole design
   is "Rive is a frontend that produces typed data; Koru owns the evaluator."
3. **Draw order is REVERSE stream order.** rive-cpp builds `m_Drawables` in object
   order then draws last→first. The walker iterates shapes backward; paints within
   a shape stay forward.
4. **The Scene is nominal + owned.** `*Scene<instance!>` grants, `<instance>`
   borrows, `<!instance>` consumes. The compiler enforces it (`KORU030
   use-after-discharge`). A scene is a first-class citizen of the type system.
5. **The transform emits AST, not text.** `load-scene` returns `SiteResult{ .replacement
   = flow, .appended = items }`. The renderer is the `replacement`; the baked data
   (keyframes, gradients, clips, the Scene struct, the setters) is `appended`.

## What is safe for you (the simple stuff, in order)

These are mechanical, well-scoped, and each has a clear oracle check. Do them
one at a time; keep `ball_test` green after each.

1. **More keyframed properties.** The walker already keys `Node.x` (13) and
   `Node.y` (14) through `kfExpr`. Add rotation (15), scaleX (16), scaleY (17),
   opacity (18) the same way — look up the track, emit `__eval_<n>(s.clock)`.
2. **More static shape features.** Text (type 134), Image (100), TrimPath (47),
   DashPath (506) are all in the reference runtime `rive/index.kz` (oracle-checked
   math). Port them into `spike3/index.kz`'s walk the same way corners/gradients
   were ported.
3. **Render vocabulary bodies.** `spike3/index.metal.kz` is all no-op stubs
   (`_ = f;`). Wire the real Metal calls (this is the oshun/canvas-style work).
4. **Artboard bounds clip.** When an artboard has `clip` enabled, rive-cpp emits a
   `clipPath` of the artboard rect before drawing. Add that; it closes a chunk of
   the remaining parity gap.
5. **`start-sm`/`stop-sm`/`get-sm`.** The DESIGN doc specifies `start-sm { s, sm:
   string }` as a comptime `switch` over the authored SM names. This is mechanical
   (the SM graph is already extracted).
6. **Testing / oracle diffing.** Write a script that compares `SPIKE3_TRACE`
   output against `./oracle/dump` for a corpus of assets, and file the deltas.

## What is NOT for you (come back to me for these)

These are design decisions, not grinds. Touching them wrong breaks the whole
shape of the thing.

1. **Active-animation linkage.** Right now the clock advances at a fixed 30/sec
   and *all* tracks evaluate with their own baked speed/loop. The real endgame:
   the SM's active animation drives the clock's speed/loop, and only the active
   animation's tracks are evaluated. This is the animation-blending piece.
2. **Blend states / crossfade** (BlendState 72 and friends).
3. **The distribution story** — themes ship as compiled artifacts (dylibs), not
   `.riv` + a runtime.
4. **The product graduation** — a real `kr/scenes/hunter-x` module with the full
   `MyScene` surface, instead of the spike's inline `Scene`.

## Gotchas (learned the hard way — read before coding)

- **`std` is not implicit in a plain `~proc` transform.** Declare
  `const std = @import("std");` at the module top. (`~[transform]proc` injects it;
  a bare `~proc` does not.)
- **Every emitted slice must be arena-allocated** (`allocator.alloc`/`.create`).
  Stack arrays dangle into the walker and cause `OutOfMemory` garbage.
- **Emitted invocation paths must use `ast.homeModule(program, item)`** (the
  import-derived name, e.g. `kr.spike3`), NOT `flow.module` (file-derived,
  `index`) and not a bare `["move"]`.
- **Void fall-through branch is `""`, not `"_"`.** `"_"` discards a bare-return
  value and is a shape error after a void tor.
- **Rive field stream = 4 keys per u32 word** (`ceil(nkeys/4)` words), not 16.
- **Ellipse origin is `-origin·size`** (originX/Y default 0.5). Getting the sign
  wrong offsets the whole path by `(rx, ry)`.
- **Draw order is reverse stream order** (see "The model").
- **SM input names are prop 138** (`StateMachineComponent.name`), not prop 4.
- **Appended `event_decl`/`proc_decl` route by `path.module_qualifier`**, while
  `inline_code` routes by `.module`. Set the qualifier to `home` for tors.
- **`Field.phantom` holds the phantom, `Field.type` is stripped.** For
  `s: *Scene<instance>` you write `.type = "*Scene", .phantom = "instance"`.
- **Changing `rive_core.zig` alone doesn't invalidate koruc's backend cache.**
  Append a `// (touch)` comment to `spike3/index.kz` to force a rebuild.
- **The Scene struct + create/free are EMITTED** (they depend on the `.riv`'s SM
  inputs). Only the `render`/`advance`/`free` tor *declarations* are authored.

## Done when

- `ball_test` is byte-exact (9 verbs), and
- the demo (`spike3-gate.kz`) builds and runs exit-0, and
- each new feature has an oracle diff that closes a gap.
