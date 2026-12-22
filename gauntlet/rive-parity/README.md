# Rive Parity Gauntlet (`rive-parity`)

Mechanical parity gauntlet closing the gap between Koru-native `kr/spike3` and Rive's official browser runtimes while enforcing `SCENE.md`'s renderer-neutral realization boundary.

## Run parameters

- **Reference**: `@rive-app/canvas` + `@rive-app/webgl` (2.37) or `@rive-app/webgl2` (2.57) rendered via `oracle/render_browser.mjs` at stepped 1/30s frames (`oracle/manifest_frames.py`, `oracle/scoreboard_manifest.json`).
- **Rung**: **Rung 1** (deterministic mechanical closer, zero model or subjective critic in the loop).
- **Bar**: `1.0` across live `scope.in` gates.
- **Gate pass predicate (`parity`)**:
  - `status == "compared"` (non-flat dual-browser reference),
  - `interior3x3 == 0` (zero 3x3 contiguous interior error patches where Canvas2D and WebGL2 agree within 16/255 and both disagree with Metal by >16/255),
  - `both_against_metal <= 50` and `both_against_metal / (w * h) <= 0.0005` (at most 50 isolated 1px MSAA/Skia contour pixels, <=0.05% of frame area).
  - Blank `flat` (`uniform-fill`) frames and `expected rejection` negative import specs never count as positive raster parity.
- **Realization-boundary guard**: Starting Round 1, `closer.py` compiles both a vector scene and a GPU-shader scene under `--build=recorder` and verifies via `otool -L` that only `/usr/lib/libSystem.B.dylib` is linked. Both recorder ticks must draw the moving ball and the reviewed split shader in their respective canaries. The shader grant is confined to the recorder check. The ordinary raster gate remains unprivileged. Any violation forces `closer.cantTell = 1.0` (`DO NOT TRUST`).
- **Trust threshold (`cantTell`)**: `0.05` (`missing reference` + `error` fraction across `scope.in`).
- **Budget**: `12` rounds declared.
- **Plateau window**: `3` consecutive rounds without positive `delta`.

## Usage

```bash
uv run gauntlet/rive-parity/closer.py --jobs 2
uv run gauntlet/rive-parity/closer.py --render-only
```


## Interpreting a round

From Round 1, the closer checks the complete manifest against the asset and
capture input hashes, verifies the PNG receipts and recomputes the comparison
before appending. Use `--from-results oracle/live/manifest-frames/results.json`
to verify a saved sweep. A missing reference remains visible in the denominator.

The historical `exact0Gates` field counts compared gates with zero consensus
errors above threshold. Only the capture's `exact` flag establishes identical
premultiplied pixels across all three players. Each gate scores its requested
tick only. A change to the player selection can move the score without any
change to Metal.
