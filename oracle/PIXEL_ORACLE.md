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
- **Diff**: `oracle/pixdiff.js` — node + pngjs; decodes our BMP snaps
  and ref PNGs, reports `mismatchGt8%`, `meanAbs`, `maxDelta`,
  `alphaMismatchGt8%` per frame pair. For fidelity-tier adjudication
  (registration/ink-mass/edge-phase) use `oracle/pixel_oracle.py`
  (needs numpy+PIL env).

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
| hunter_x_demo | Artboard (idx124) | 0,6,12,18,24,29 | 46.05% flat | layout-fit normalization gap (ref letterboxes y109-390, ours full-frame) — NOT yet renderer truth |
| hunter_x_demo | Main Menu (idx26) | — | BLOCKED | clip atlas 4096 panic |
