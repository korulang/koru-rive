# SVG input spike

The 500×500 entry frame of `ball_test.riv` compiles to **identical RGBA bytes**
via two inputs. One build starts from Rive. The other starts from the 832-byte
`spike3.svg` written by that build. Both use `koruc build --build=sw`.

## Reproduce

Use the macOS environment for [check_sw.py](../bench/check_sw.py) with
`koruc`, Zig, Python 3.10+ with NumPy and Pillow, `rsvg-convert`, Node,
Chrome and the pinned packages in `oracle/comparison` (`npm ci` there).
The sibling paths in `koru.json` and the rive-cpp fixture must resolve.
Pass a **new** directory.

```sh
python3 bench/check_svg_input.py /tmp/svg-proof
python3 tools/svg2k.py /tmp/svg-proof/riv/spike3.svg
cmp /tmp/svg-proof/{riv/isolated-0,svg/isolated}/spike3.rgba
```

The second command prints the flow for inspection. The first already runs
the front-end and leaves the complete program in `svg/index.kz`, generated
Zig in `svg/output_emitted.zig` and both renders in `{riv,svg}/sw_t0.png`.

## Where the inputs meet

[svg2k.py](../tools/svg2k.py) walks XML in paint order and emits straight-line
Koru source. Koru parses these calls into the verb invocations that
[load-scene](../spike3/index.kz) constructs directly. The
[gate](../bench/check_svg_input.py) supplies the existing
[headless handlers](../spike3/index.headless.kz) and [SW part](../spike3/index.sw.kz)
as symlinks in a fresh build directory. This avoids importing the Rive
scene loader. No XML, scene graph or verb interpreter runs at paint time.
The gate runs the SVG executable with reads of .svg and .riv files denied.

All three shapes are paths. Two rectangles use M/L/Z and the blue ball uses
M, four C commands and Z. Each group pushes an affine matrix, paints its
path and pops. SVG's last translation parameter becomes Koru's `g` because
`f` names the frame. The ball's first local point (0, −78.333336) lands
near (239.66669, 238.66364). Its fill is (38/255, 84/255, 1, 1).
The gate also counts geometry and paints because the mounted rectangle
matches the background exactly.

The SVG flow has 27 calls including begin and flush. The Rive build also
pushes a temporary transform, captures a local clip, pops the transform
and later pops the clip. Those four calls have no counterpart in this
SVG. The ball fits inside the clip at entry. Pixel equality here establishes
neither clip equivalence nor motion. The SVG freezes an animated Y value.

## Measurements

Both software frames contain 1,000,000 bytes with SHA-256
`e4286cb554e2fbbfc8665b0bdeee9ef59c2a486dc92bb864e20a852255930327`.
The gate grades the Rive software frame against the independent references
and requires byte equality for the SVG software frame, so the same deltas
apply to both.

| Reference | Unequal pixels of 250,000 | Max absolute R/G/B/A difference |
| --- | ---: | --- |
| librsvg on the exported SVG | 561 | 1 / 3 / 14 / 0 |
| Rive Canvas 2.37.0, callback 1 | 550 | 4 / 12 / 71 / 0 |
| Rive WebGL 2.37.0, callback 1 | 541 | 3 / 12 / 71 / 0 |

All three passed the existing pixel oracle. All differences fall within
one pixel of the circumference. Interior, exterior and alpha match exactly.

## What a real front-end still needs

* **Syntax and geometry.** This accepts trusted exporter XML, integer
  dimensions, a matching zero-origin viewBox, whitespace-separated decimal
  operands, explicit uppercase M/L/C/Z and matrix groups. Add a path lexer
  for separators, exponents, relative and implicit commands, smooth curves,
  quadratics and arcs. Lower rect, circle and other primitives to paths.
  Implement units, nested viewports, preserveAspectRatio and transform lists.
* **Paint and composition.** Only explicit integer rgb() fills with optional
  fill-opacity are covered. The root stroke-miterlimit has no effect on
  fills. Add CSS cascade and inheritance, fill rules, strokes, paint servers,
  references, clips, masks, group opacity, filters, text and images.
  Test clip crossings and translucent overlaps against independent SVGs.
* **Integration.** The Python build step emits source. A native importer
  could construct the same invocation nodes directly. Factor shared verb
  declarations out of the scene module, add source locations, input limits,
  hardened XML and resource handling, and test other targets separately.
  The gate covers one static SW frame. It makes no animation or tiles claim.
