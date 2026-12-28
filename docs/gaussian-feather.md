# Gaussian feather on the software and tile paths

Use `RIVE_EXPECT=2.57.0` when compiling to emit positive feather strengths.
The default 2.37.0 compatibility profile still emits hard masks. Changing
that profile would change the reference poses. The selector predates this
implementation. It does not promise visual parity with 2.57.0. In the
[earlier browser probe](rung3-sw-raster-design.md#calibration-results-after-milestone-e)
one player pair produced hard steps and the other omitted both paints.

## Definition

Use the larger transformed basis length to convert strength to device
pixels, matching the existing Metal scale convention. For device strength
S, sigma is S/2 and radius is ceil(3 sigma), following the 1.5 S outset
in Rive's [feather implementation](../rive-cpp/src/shapes/paint/feather.cpp).
Normalize the sampled Gaussian on that finite support. Zero strength
keeps the hard path. Device strengths above 4096 fail explicitly.
Anisotropic transforms still produce a circular kernel.

The [compiler](../rive/tile_lower.zig) tracks literal linear transforms,
ignores translation for sigma, deduplicates exact strengths and emits
Zig comptime weight arrays. A live strength or a different device basis
can miss the table. In that case the same formula builds weights for
the actual device strength without quantization. The production call
specializes [filter](../rive/gaussian.zig) to two 1-D passes. Only tests
and the microbenchmark instantiate the quadratic direct implementation.

The CPU scans 8×8 membership into scalar coverage over a padded viewport,
including off-screen geometry, and convolves in float64. An outer paint
uses this coverage in place of hard membership. Inner feather multiplies
the original hard clip by one minus the blurred shifted silhouette.
Surrounding clips still intersect at sample resolution. Metal consumes
the soft mask via the float-pair upload and applies it to the source
in painter order. The convolution itself runs on CPU for both targets.
This costs full-frame temporary storage per effect and an upload for
Metal. Frames containing soft masks bypass tile retention. This version
does not specialize the region of interest or animate the inner/outer
selector.

## Checks

```sh
zig test rive/tile_lower_test.zig
zig test rive/sw_raster.zig
zig run -OReleaseFast rive/gaussian.zig
python3 bench/check_gaussian.py /tmp/gaussian-check
```

At 256 × 128, both compiled backends matched every RGBA byte for
strengths 4 and 12. The [independent check](../bench/check_gaussian.py)
accumulates a 2-D float64 kernel over translated rectangles on black.
It checks both sides of the outer edge and a four-pixel shifted inner
exclusion. Unit checks cover a nonuniform signal, fractional strength,
a rotated nested scale and an off-screen source behind a hard clip.

M2 Pro, ReleaseFast, median of 21 iterations in microseconds, including
output allocation, excluding rasterization, upload and composition.

| Kernel width | Direct | Separable |
|---|---:|---:|
| 13 | 703 | 189 |
| 37 | 5,455 | 497 |

The check uses a fresh Koru backend cache under its work directory and
checks the emitted kernel. During development a cache hit reused the
previous lowering after only an imported Zig helper changed. To force
a clean compiler check, set `ZIG_GLOBAL_CACHE` to a new scratch directory
before invoking koruc. The Koru cache implementation is unchanged here.

At Data Viz entry (Main, 500 × 500, autoplay, unbound), the positive
profile produced identical software and Metal RGBA. The final generated
table included device strength 132.43323180000002 for authored strength
86. The output matched the earlier run that computed scaled weights
live. This is backend agreement on real content. The mathematical
oracle remains the synthetic test.

The default compatibility run matched all 2,232 archived scored RGBA
poses across 27 cases, plus 95 bound Game Menu poses. All six isolated
fixture pairs retained their archived hashes at maxdiff zero.
