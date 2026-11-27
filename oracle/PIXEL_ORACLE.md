# Pixel-scrubbing oracle — frame-indexed pixel divergence

Per-frame bitmap comparison: our renderer vs the Rive reference runtime,
same fixture, same frame index, pixel diff per frame -> divergence curve.

## Components

- **Ours**: `render_frames.k` pattern (koru-rive root) —
  `libs/canvas:offscreen.open(500x500)` -> `kr/rive:open` ->
  per-frame `kr/rive:ops(r, ab:<idx>, frame:N)` -> `kr/probe:step` ->
  `libs/canvas:offscreen.snap(path.bmp)`. Probe files are generated
  per-fixture (frames/ab hardcoded) — argv int parsing not yet wired.
  GOTCHA: `offscreen.snap` requires a COMMITTED frame — the
  `offscreen.frame(s)` block's `| done _` must align with `! frame f`,
  not nest inside the ops-done arm.
- **Reference**: `oracle/render_browser.mjs` — headless Chrome +
  `@rive-app/canvas` (Canvas2D) or `rive_webgl`, pinned 2.37.0,
  `requestAnimationFrame`/`performance.now` shimmed -> `tick` is an
  exact count of 1/30s steps (deterministic, no wall-clock).
  `RIVE_FIXTURE=<path> node render_browser.mjs <mod> <tick> <out.png>
  [size] [artboard-name] [sm-name]`.
- **Diff**: `oracle/pixdiff2.js` — node + pngjs; decodes our BMP snaps
  and ref PNGs, composites the ref's alpha onto opaque white (matching
  our `clear.color` backdrop), reports `mismatchGt8%`, `meanAbs`,
  `maxDelta`, `inkOverlapPx` per frame pair. (`pixdiff.js` is the
  raw alpha-sensitive variant — use pixdiff2 for cross-backend diffs.)
  For fidelity-tier adjudication (registration/ink-mass/edge-phase)
  use `oracle/pixel_oracle.py` (needs numpy+PIL env).
- **Fit.Contain normalization (REQUIRED for non-square artboards)**:
  the ref applies `Layout(Fit.Contain, Center)` into the square canvas;
  ours draws native coords. Wrap each frame's ops in
  `libs/canvas:transform.push(f, a: S, b: 0, c: 0, d: S, e: TX, g: TY)`
  ... `transform.pop(f)` where `S = min(canvasW/artW, canvasH/artH)`,
  `TX = (canvasW - artW*S)/2`, `TY = (canvasH - artH*S)/2`, and
  artW/artH come from the artboard's LayoutComponent width/height
  props (inspect dump). Without this, letterboxed artboards show
  ~46% phantom divergence (measured hunter_x 'Artboard' 1920x1080).

## Caveats (honest)

- **Reference is the JS Rive runtime, not rive-cpp.** rive-cpp's
  renderers are GPU-only (gl/vulkan/dawn/metal) — no CPU rasterizer —
  so reference pixels come from `@rive-app/canvas` (same Rive engine,
  Canvas2D/Skia backend). Semantic equivalence is expected but backend
  rasterization differs; sub-pixel/AA deltas are rasterizer noise,
  not renderer divergence. A rasterizer-controlled variant (golden
  op-stream through our canvas) remains possible.
- **Timebase**: our `ops(frame:N)` evaluates the SM at frame N;
  ref `tick` counts 33ms pumps. Pairing fN<->tN is approximate —
  per-fixture tick-pairing rules may apply (see render_ref.mjs note:
  "reference tick T <-> koru frame 2*(T-1)" for at least one fixture).
- **Layout fit**: ref applies `Layout(Fit.Contain, Center)` into the
  square canvas; ours draws ops at native artboard coords. Artboards
  whose bounds != canvas get letterboxed on the ref side only —
  normalize (native-size ref render or ours-side transform) before
  reading divergence as renderer truth.
- **Static fixtures**: without SM inputs (RIVE_INPUTS / clicks) many
  fixtures hold idle state — flat curves are correct, not a pass.

## Known blockers

- **hunter_x Main Menu (ab idx=26)**: our canvas clip-mask path atlas
  caps at 4096px (`atlas_max` in oshun/canvas/index.macos.kz) —
  `draw.clip.push.path mask doesn't fit the path atlas` panic on
  frame 0. Sub-artboards render fine.
- **argv**: probes are generated per-fixture; no runtime arg parsing
  for ab/frame-list yet.

## Measured (2026-11-27)

| fixture | artboard | frames | mismatchGt8 | verdict |
|---|---|---|---|---|
| hello_world | New Artboard (idx3) | 0,5,10,15,20 | 1.129% flat | static; AA-level delta |
| click_event | art-1 (idx1) | 0..25 step5 | 0.002% flat | pixel-perfect idle state |
| hunter_x_demo | Artboard (idx124) | 0,6,12,18,24,29 | 46.05% flat | PRE-normalization artifact |
| hunter_x_demo | Artboard (idx124) + contain transform | 0,6,12,18,24,29 | 0.618% flat, inkOverlap 141000px exact | PIXEL-TRUTHFUL — phantom divergence was harness artifact |
| hunter_x_demo | Main Menu (idx26) | — | BLOCKED | clip atlas 4096 panic |
