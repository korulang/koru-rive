# Roadmap — the compiler, not the runtime

**Thesis in one line:** a `.riv` (or `.svg`, `.fig`, `.ai`) is a *source file that
compiles*, not a program that runs. The runtime is a compile-time concern; the
format is just a front-end; the app is the host.

This is the trajectory past "parity with rive-cpp." Parity was the ladder; this
is the wall we're climbing after it. The rungs below are ordered by what they
prove, not by size. Each rung leaves the one below it intact.

---

## Where we are

**Rung 0 — decode → specialize → emit (done).**
`rive_core.zig` decodes the wire format at Koru compile time; the `load-scene`
transform walks one artboard and emits a straight-line, monomorphized render-verb
stream (no op-stream at runtime, no interpreter, no data model that outlives the
build). Proof: `ball_test` = 9 verbs byte-exact; `click_event art-2` = 20 verbs,
compiles and runs exit 0.

**Rung 1 — a visible artifact, backend swappable (done).**
The transform now *also* serializes the exact same verb stream to SVG
(`spike3.svg` / `spike3.png`), written next to the build. This is not a second
renderer — it is the same IR, a second backend. `transform.push → <g transform>`,
`path.* → d=`, `draw.fill/stroke → <path>`. Building the gate drops a viewable
image. That is the "format is a front-end, backend is a front-end too" thesis
made physical: the compiled scene no longer needs Rive to exist.

The first render already surfaced three parity deltas (honest, un-chased):

1. **Shape Y-offset.** art-2's first shape lands at `(200,100)`; the reference
   puts it at `(200,200)`. A parent-transform or y-prop read to audit.
2. **Fill alpha reads as 1.0** where the reference shows `0xCC` (0.8). Likely a
   `SolidColor` color-prop fallback to the `0xFF747474` default.
3. **Background rect missing.** The full-artboard `0xFF313131` clip-fill is not
   emitted yet (the artboard-bounds clip rung).

These are *nudges* — they calibrate the lowering; they do not change the
architecture. The point of Rung 1 is that we can now *see* the lowering instead
of counting verbs.

---

## Rungs ahead

**Rung 2 — active-animation linkage.**
The state machine's active animation drives the clock's speed/loop, and only the
active animation's tracks evaluate. This is the deferred rung: it turns the
static scene into a *moving* one, and it is where the compiler stops resembling
a runtime and starts replacing one. Come back to me for this — it touches
animation blending semantics.

**Rung 3 — a real Metal backend.**
The render vocabulary's `~proc|zig` bodies go from no-op to actual Metal draw
calls (or first, a software raster arm for verification, mirroring the old
`kn_`/`knm_` gallery). Same verbs, third backend. Done when the compiled scene
rasterizes byte-close to the SVG and the reference.

**Rung 4 — front-end #2: SVG in.**
The cheapest possible proof that the *input* side is front-end-neutral: an SVG
parser that emits the same render-verb stream. If an SVG cube and a `.riv` ball
both land as the same verbs, "the format is just a front-end" stops being a
claim and becomes a demonstrated fact. (SVG is a strict subset of what we
already lower — paths, fills, strokes, gradients, clips — so this is mostly a
parser, not new semantics.)

**Rung 5 — Figma / Illustrator front-ends.**
Harder *because of semantics, not format*: Figma drags in layout (constraints,
auto-layout) and text; Illustrator drags in PostScript-level fidelity. Build the
layer-2 semantic library (text shaping, layout, effects) once, below the format
layer, and these become thin front-ends on top of it.

**Rung 6 — distribution as compiled artifacts.**
Themes ship as dylibs, not `.riv` + runtime. The compiler is the product; the
authoring file is a build input. A real `kr/scenes/hunter-x` product module with
the full `MyScene` surface.

---

## The two rules that keep this from sliding back into a runtime

1. **Data dies at compile time.** Anything that could be "walked" at runtime is
   instead emitted as straight-line code. If you find yourself writing an
   interpreter, you're on the wrong rung.
2. **One IR, many backends.** The render-verb stream is the contract. Metal,
   SVG, a software raster — all consumers of the same verbs. A new *output* is a
   backend; a new *input* is a front-end. Neither ever re-implements the other.
