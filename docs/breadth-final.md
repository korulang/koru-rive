# Game Menu and Zombie Skins after a4191ca

The [previous sweep](breadth-contrast.md) left two visible failures. They
had separate causes. Counts below use [the same consensus metric](../bench/check_breadth.py)
at 500 × 500. Each count held for all seven samples of its scene.

| Scene | Accepted build | Keyed path transforms alone | Final |
|---|---:|---:|---:|
| Game Menu | 2,973 | — | 2,814 |
| Zombie Skins | 7,664 | 5,513 | 4,022 |

## Game Menu

In ListMain, text 173 uses style 174 for run 177. The style omits property
274. [TextStyleBase](../rive-cpp/include/rive/generated/text/text_style_base.hpp#L28)
initializes the size to 12. The compiler used zero and skipped the run
before shaping. Using 12 for an absent value restores the four lines of
body copy. An explicit zero still suppresses the run.

This is a poor place to grade by outliers alone. At this scale the glyphs
are only about 5.6 pixels high. The [paragraph check](../bench/check_breadth_entry.py)
measures each line's dark ink extent and mean row. All four lines begin at
x 65 and end at 306, 300, 310 and 133 in both browsers and the candidate.
The previous render fails on missing ink. Fine type coverage still varies.

## Zombie Skins

Two different groups of ellipses in Death account for the stray and
missing green drops.

* Floor_Drops (6167) owns three ellipses (6168–6170). Their first scale
  keys at frame 23 hold both axes at zero during the sample. The compiler
  had kept the authored scale because it only checked for keyed size or
  origin. Keyed translation, rotation or scale now also makes an eligible
  ellipse or rectangle use the existing animated path builder.
* Blood_Drops (5892) owns six ellipses through intervening nodes. The
  compiler required direct children. [Path::onAddedClean](../rive-cpp/src/shapes/path.cpp#L80)
  walks up to the owning shape. The compiler now follows ordinary grouping
  nodes and includes their transforms. For live grouped paths it emits
  inverse shape world times path world, as in
  [PathComposer](../rive-cpp/src/shapes/path_composer.cpp#L195). This
  reuses the generated world transforms for the groups' translation
  constraints. Ownership is resolved at compile time.

The drops check rejects detached green ink at lower right and measures
six individual regions on the torso. The accepted build fails the first
check. The scale-only build fails the second. The fifth droplet overlaps
a larger disk, so its check isolates the tip below the disk.

The [original census](breadth-census.md) also reported displaced hand
details. On reinspection I could not reproduce a separate displacement.
The hand regions are unchanged by these fixes. Across the whole entry
frame, 3,275 consensus outliers previously lay on flat browser interiors.
Now zero do. Here flat means every pixel in a 3 × 3 neighborhood is within
four premultiplied levels of its center in each browser. Edge coverage
still differs. This diagnostic alone cannot detect missing fine type or
subpixel offsets.

## Verification

Fresh Rive 2.37.0 Canvas and WebGL captures for these two files matched
the saved references at maxdiff 0 after premultiplication across all 28
frames. Both scenes were stationary in all three renderers from the
initial advance through six advances at 1/30 s. The droplet bounds agree
within one pixel. This tests the unbound entry pose. It leaves later
scale interpolation, skin selection and menu interaction unverified.

The [reproduction commands](breadth-dashboard.md#verification) still apply.
The compiler emits parametric vertices via [a separate helper](../rive/parametric_emit.zig)
to keep the spike source under its 1 MiB limit. Group traversal here covers
ordinary nodes. Existing limits on animated rounded rectangles and paths
sized by layout still apply.

**13/13 visually correct in the sampled poses, up from 11/13.** All
77 frames of the other eleven files remained byte-identical to a4191ca.
All 18 entry probes, four motion probes and 82 Zig tests passed. All six
software and Metal fixture pairs retained their archived hashes and
passed at maxdiff 0.
