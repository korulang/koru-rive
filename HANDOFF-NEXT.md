# HANDOFF — koru-rive, state as of 2026-12-03

> Written so a fresh model can pick this up without the last session's thrash.
> Read this before touching anything. Then read `HANDOFF-rive-compiler.md` for
> the deeper file/design notes (still accurate; this doc supersedes only its
> "current state" claims).

## 1. TL;DR

A Rive **compiler**: a comptime transform reads a `.riv` and emits a `Scene`
type + a straight-line stream of draw calls, intended to monomorphize to Metal
with **no Rive runtime**. The draw-call stream is **proven correct** against a
real browser render for 3 fixtures. The **Metal consumer is a 40-line stub that
draws nothing.** That is the entire gap.

**Repo:** `/Users/larsde/src/koru-rive`, branch `master`, pushed at `e774544`.
**Toolchain:** koru checkout at `~/src/koru`, compiler binary `~/src/koru/zig-out/bin/koruc`.

## 2. What is real vs. fake (verified this session)

| piece | file | state |
|---|---|---|
| `.riv` wire decoder (comptime) | `rive/rive_core.zig` (1659 l) | **REAL** |
| TrueType glyph-outline parser | `rive/ttf.zig` (232 l) | **REAL** (simple glyphs only; compound/CFF unsupported) |
| The compiler (decode → walk → emit) | `spike3/index.kz` (1947 l) | **REAL** |
| SVG writer (a *verification* output) | inside `index.kz` → `spike3.svg` | **REAL, but it is a ruler, not the product** |
| **Metal render backend** | `spike3/index.metal.kz` (40 l) | **STUB — every body is `_ = f;`** |

**Consequence:** the only pixels that exist come from `spike3.svg` rasterized by
`rsvg-convert`. A compiled `bench-gate` binary emits all the right calls and
throws them away. "Run the scene natively" is **not** possible today.

## 3. Current scoreboard (from `bench/bench.py`, last full run)

3 / 8 fixtures pass (pixel-perfect vs a real `@rive-app/canvas` browser render):

- **PASS** `click_event` (28 verbs), `ball_test` (17), `hello_world` (277)
- **FAIL** `trim_path_linear`, `gradients`, `jellyfish_test`, `car_widgets_v01`, `echo_show_demo`

The 9 commits added this session (all additive, all pushed):

```
5bb5eaf nested artboards          e968036 multi-contour paths
7f91509 bind-pose animation      5203a8c bench natural-size + retry
31401e5 embedded images          4916ea7 trim-path re-parameterization
6af4988 text (TTF)                6b46179 TrueType contour fix  (hello_world PASS)
2e1526e stream-adjacent SolidColors
```

## 4. What went wrong last session — READ THIS

The session spent ~8 rounds on the **SVG verification harness** instead of the
Metal renderer. Symptoms, so you can recognise and refuse them:

1. **Optimising the measuring stick.** It tuned `rsvg-convert` quirks, then
   proposed driving **headless Chrome** to rasterize conic gradients *for the
   SVG path*. That is a dead end: SVG is the check, not the deliverable.
2. **Declaring things "out of scope."** The user pushed back hard: any C
   library may be linked (koru supports `compiler:requires` →
   `exe.linkSystemLibrary("...")`). Do not declare features out of scope.
3. **Over-explaining.** It produced long status walls and answered adjacent
   questions instead of building. The user's summary complaint: *"Every time I
   ask you for something, you do something else."*
4. **Conflating channels.** It described the last-mile *SVG* rendering
   (rsvg/Chrome) in terms that sounded like product work.

**Rule for the next model:** the deliverable is the compiled renderer. If a
change does not move pixels through `index.metal.kz`, it is not the task.

## 5. The next task (concrete)

Make `spike3/index.metal.kz` **actually draw**, then drive the 3 passing
fixtures through it and compare to their SVG renders.

Order (each step independently verifiable):

1. **Offscreen Metal target.** A `.k`/Zig entry that creates a `MTLDevice`,
   a texture, a command queue, and reads it back to a PNG. No window yet.
2. **Path filling.** Implement `path.move/line/cubic/close` into a flattened
   polygon, then a scanline fill into the texture. Start with **one flat
   colour** (`draw.fill`) — that alone proves the pipeline.
3. **Transforms.** `transform.push/pop` compose a 2D matrix; apply at fill time.
4. **Strokes** (`draw.stroke`) — flatten + expand to a polygon.
5. **Gradients** (`draw.fillGradient`) — linear/radial in the fragment stage.
6. **Clip** (`clip.push/pop`), **images** (`draw.image`), then land the 3
   passing fixtures.

**Acceptance:** for `hello_world` (simplest: one background fill + one text
path), the Metal-rendered PNG matches `bench/renders/hello_world.png` (produced
via the SVG path) within the pixel oracle's tolerance.

Known-good inputs to consume: the draw-call stream. It is correct — 3 fixtures
prove it. If Metal output disagrees, the bug is in Metal, not in the compiler.

## 6. File map (only what is live)

```
rive/rive_core.zig          comptime .riv decoder (+ keyframes, state machines, evalKf)
rive/ttf.zig                TrueType glyph outlines (cmap/loca/glyf/hmtx/hhea)
spike3/index.kz             the transform: decode → walk → emit verbs + SVG output
spike3/index.metal.kz       THE STUB — this is what must become a real renderer
bench-gate.kz               generic entry: create |> render |> free (env-selected fixture)
spike3-gate.kz              click_event-specific entry (set.toGreen |> advance)
bench/bench.py              8-fixture correctness + speed board
bench/visual.py             3-panel ours|reference|diff gallery
oracle/setup-fixtures.sh    clone rive-cpp fixtures (NOT tracked — run this first)
oracle/setup.sh             restore pixel-oracle node deps (rive_canvas, playwright)
oracle/chase.sh             pixel-oracle loop for click_event/art-2
oracle/render_browser.mjs   reference render via real @rive-app/canvas in Chrome
oracle/pixel_oracle.py      structural comparison (needs bundled python w/ numpy+PIL)
bench/renders/              the 3 verified PNGs + index.html (open in a browser)
```

## 7. Getting set up, then build / verify

### First: the fixtures are NOT in this repo

`rive-cpp/` (a separate upstream repo, `rive-app/rive-cpp`) holds the `.riv`
fixtures the bench compiles and is **not tracked**. A fresh clone therefore
compiles nothing. Fetch it once:

```bash
cd /Users/larsde/src/koru-rive
./oracle/setup-fixtures.sh          # clones rive-cpp, pinned to d078677
```

Only `rive-cpp/tests/unit_tests/assets/*.riv` (433 files) is actually needed.
`fixtures/gradients/gradients.riv` and the `fixtures/emptybind/*` sets *are*
tracked.

The bench's *reference* side also needs node deps (rive_canvas + playwright),
installed once per machine into `/tmp/rive_oracle`:

```bash
./oracle/setup.sh
```

### Then: build / verify

```bash
cd /Users/larsde/src/koru-rive
K=~/src/koru/zig-out/bin/koruc

# compile one fixture (writes spike3.svg as a side output)
SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/click_event.riv" \
SPIKE3_AB="art-2" \
$K build bench-gate.kz --build=metal -O ReleaseFast -o /tmp/bench-gate

# SVG → PNG (the only current pixel path)
rsvg-convert -w 500 -h 500 -o /tmp/ours.png spike3.svg

# full 8-fixture board (needs bundled python for numpy/PIL)
/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3 bench/bench.py

# reference render for any fixture
(cd oracle && RIVE_FIXTURE="$PWD/../rive-cpp/tests/unit_tests/assets/hello_world.riv" \
 node render_browser.mjs rive_canvas 0 /tmp/ref.png 500x500 "New Artboard")
```

Fixture manifest lives in `bench/bench.py` (`MANIFEST`). `SPIKE3_RIV`/`SPIKE3_AB`
override the baked fixture at compile time.

## 8. Gotchas (hard-won; do not rediscover)

- **Zig 0.15:** `std.ArrayList.init` is gone → `.empty` + `.append(alloc, x)`;
  `pop()` returns `?T`.
- **koru codegen:** emitted paths must use `ast.homeModule(...)`; void
  fallthrough is `branch: ""`; `~` only on the first call of a chain;
  no-arg binding is `create(): s`.
- **Eval budget:** handler bodies need `@setEvalBranchQuota(100_000_000)` as the
  first statement (hit ~1000 inline calls).
- **koru stack overflow** was fixed (iterative `walkNode`, 512 MB worker thread)
  — committed in `~/src/koru` (`f09c78d73`). The local `repro-segv/` dir is
  443 MB of untracked scratch from that fix; it is **not** committed and not
  needed — don't treat it as a test.
- **Untracked leftovers:** several `*.k` probes and a generated `spike3.svg` /
  `spike3.png` sit in the working tree uncommitted. They are regenerable; ignore
  or delete them. The 22 top-level `*.md` files include legacy pre-pivot parity
  docs (`PARITY*.md`, `L1_CENSUS.md`, …) that are *not* about this compiler —
  the live docs are `HANDOFF-NEXT.md` (this file), `HANDOFF-rive-compiler.md`,
  `ROADMAP-compiler.md`, `DESIGN-comptime-rive.md`.
- **`.riv` quirks:** some files store `SolidColor` children *stream-adjacent*
  rather than parent-child (`paintColor` handles both); `FileAssetContents` is
  parentless and follows its asset; draw order is **reverse** stream order.
- **Don't chase AA.** The pixel oracle's `alpha`/`anti-aliasing` fails are
  rsvg-vs-browser artefacts, not compiler bugs.
- **History:** the repo's 883 MB `oracle/corpus_ops/*.txt` dumps were stripped
  from history and force-pushed (they are gitignored by the repo's own ruling).
  `filter-repo` backup refs are in `.git/filter-repo/original-refs`.

## 9. Non-goals / do not do

- Do **not** treat the SVG output or the pixel oracle as the deliverable.
- Do **not** add headless-Chrome/rsvg plumbing to make the oracle prettier.
- Do **not** re-add the large `corpus_ops` dumps as blobs.
- Text/HarfBuzz is **deliberately postponed** (user's call): the native TTF
  path is what ships for now.
