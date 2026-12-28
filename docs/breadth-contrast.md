# Numbered bars and text-driven constraints after 2e34b6d

The [previous dashboard sweep](breadth-dashboard.md) left the numbered
strip visibly different. The largest remaining error by entry outliers
was Electrified Button. Both are stationary in these seven unbound
500 × 500 browser poses. They exercise initialization and rendering.
This sample says nothing about an interactive button press.

| Change | Data Viz | Numbered strip only | Electrified Button |
|---|---:|---:|---:|
| Previous sweep | 8,828 | 3,982 | 11,132 |
| Preserve the zero-strength gradient | 7,487 | 2,641 | |
| Resolve point margins on single fill children | 4,536 | 626 | |
| Anchor the four constraints to measured text | | | 661 |

Counts use the existing premultiplied consensus rule for every tick.
The strip covers rows 171 through 230. It excludes the overlapping circles.

## Data Viz

[LayoutComponent::drawProxy](../rive-cpp/src/layout_component.cpp#L771)
visits the visible paints in order. For the purple bar, child 534 has
two overlay fills, 636 and 637. The second has a short gradient (540)
at 25% opacity. Its outer feather (543) has strength zero. The compiler
discarded the entire second paint simply because it had an outer feather.
The fix retains the gradient in its authored order. The stop colors
and blend equation are unchanged. This does not add support for blur.

The digits were also displaced left on all six bars. The container's
style (535) has 2.5 points on every side. The static flex solver omitted
those margins when returning the border box. Follow the edge mapping in
[LayoutComponentStyle](../rive-cpp/src/layout/layout_component_style.cpp#L89).
For a sole child filling both axes, inset its allocated outer rectangle.
This moves the text right by 1.18 pixels at the sampled scale, keeps
its vertical center and insets the highlight. Multiple siblings, wrapping,
percentage margins and animated margins are outside this change.

The [contrast probe](../bench/check_breadth_entry.py) samples the highlight
and both digits of the purple 30. At row 185, columns 300–309, mean red
moved from 139 through 162 to 167. Canvas gives 167.5. On the zero at
(316,193), red moved from 186 through 190 to 234. Canvas gives 235.
The probe rejects both earlier versions. Some edge coverage, soft shading
and small glyph raster differences remain.

## Electrified Button

Transform constraints 7, 10, 13 and 16 target slot 90, the text
“LONGER BUTTON”. The old code used the same target origin four times.
[TransformConstraint::targetTransform](../rive-cpp/src/constraints/transform_constraint.cpp)
applies the normalized origin inside constraintBounds before changing spaces.
[Text::localBounds](../rive-cpp/src/text/text.cpp) subtracts the text's
own origin from the measured rectangle.

The compiler specializes the auto-sized line to 169.4043 × 24.208984
units and composes each constraint's local offset into the target world
matrix. The four root bones then drive the existing skins and tendons.
The left upper constraint keeps its authored 0.001 horizontal fraction.
The body now spans x 125–371 at mid-height, compared with 208–288
before and 127–371 in Canvas, 125–371 in WebGL. The probe independently
checks the pink and blue lightning bounds. Fine glow and edge differences
remain. The measurement is static and assumes ordinary single-line text.
Changing the string at runtime, baseline-origin text and wrapped or fixed
text targets have no verification here.

## Verification

Fresh Rive 2.37.0 Canvas and WebGL captures for both scenes matched the
saved references across all 28 frames. The [entry probes](../bench/check_breadth_entry.py)
compare each backend separately. The previous captures fail both new
checks, and the gradient-only build fails the contrast check.
The [reproduction commands](breadth-dashboard.md#verification) are
unchanged. All six source-free software and Metal pairs retained the
accepted hashes and passed at maxdiff 0.

**11/13 visually correct in the sampled poses, up from 9/13.** Both
target files pass visual review at this size. The other 11 files retained
all 77 RGBA frames byte for byte. Game Menu and Zombie Skins remain
incorrect. All 16 entry and four motion probes passed.
