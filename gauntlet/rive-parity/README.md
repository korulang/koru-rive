# Rive Parity Gauntlet (`rive-parity`)

Mechanical parity gauntlet closing the gap between Koru-native `kr/spike3` and Rive's official browser runtimes while enforcing `SCENE.md`'s renderer-neutral realization boundary.

## Run parameters

- **Reference**: `@rive-app/canvas-advanced` + `@rive-app/webgl2-advanced` rendered via `oracle/render_browser.mjs` at stepped 1/30s frames (`oracle/manifest_frames.py`, `oracle/scoreboard_manifest.json`).
- **Rung**: **Rung 1** (deterministic mechanical closer, zero model or subjective critic in the loop).
- **Bar**: `1.0` across live `scope.in` gates.
- **Gate pass predicate (`parity`)**:
  - `status == "compared"` (non-flat dual-browser reference),
  - `interior3x3 == 0` (zero 3x3 contiguous interior error patches where Canvas2D and WebGL2 agree within 16/255 and both disagree with Metal by >16/255),
  - `both_against_metal <= 50` and `both_against_metal / (w * h) <= 0.0005` (at most 50 isolated 1px MSAA/Skia contour pixels, <=0.05% of frame area).
  - Blank `flat` (`uniform-fill`) frames and `expected rejection` negative import specs never count as positive raster parity.
- **Realization-boundary guard**: Starting Round 1, `closer.py` compiles both a vector scene and a GPU-shader scene under `--build=recorder` and verifies via `otool -L` that only `/usr/lib/libSystem.B.dylib` is linked (zero Metal, Objective-C, CoreGraphics, or ImageIO symbols). Any violation forces `closer.cantTell = 1.0` (`DO NOT TRUST`).
- **Trust threshold (`cantTell`)**: `0.05` (`missing reference` + `error` fraction across `scope.in`).
- **Budget**: `12` rounds declared.
- **Plateau window**: `3` consecutive rounds without positive `delta`.

## Usage

```bash
uv run gauntlet/rive-parity/closer.py --jobs 2
uv run gauntlet/rive-parity/closer.py --render-only
```
