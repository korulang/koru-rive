# Entry fidelity after 459c9d5

The [previous motion sweep](breadth-motion.md) counted 7/13 visually correct. Scoreboard now passes visual review across the same seven unbound poses at 500 × 500, taking the count to **8/13**. Data Viz still fails. The [original consensus rule](breadth-census.md) measures outliers where Canvas and WebGL agree within four levels and tiles differs from both by more than eight.

| File | Before, entry / last / worst | After, entry / last / worst |
|---|---:|---:|
| superbowl | 656 / 683 / 684 | 563 / 592 / 592 |
| data_viz_demo | 179,447 / 179,447 / 179,447 | 70,422 / 70,422 / 70,422 |

## Scoreboard

The table row is 405 units wide. The blank leading cell (3417) has fractional width 2, followed by five cells of weight 1. Equal division put the first digit at x 232. [Static layout](../spike3/index.kz#L2691) and [packed layout](../rive/packed_layout.zig) now share remaining space by fractional width or height. The five visible column centers are 240, 249.5, 259.5, 269.5 and 279. Both browsers have 239.5 for the first and agree on the other four. This change alone reduced the worst pose to 603 outliers.

The score marker (3335) measures 24 × 20 with 12-unit corner radii. [Live background emission](../spike3/index.kz#L13504) had discarded all radii on unit quads. Fixed point boxes now build the rounded path in local units and normalize the points before applying the live transform. This does not address animated dimensions. Small font and edge coverage differences remain. The final outlier series is 563, 556, 556, 563, 581, 591, 592.

## Data Viz

* The absolute root child (316) has auto dimensions and four zero insets. It was excluded from flex flow, then looked up as a flex child. [Resolving the pinned box](../rive/packed_layout.zig#L314) gives its descendants 772 × 1058 instead of the editor's 369 × 109. This moved the chart rows into place but left the vertical bars squeezed into a strip. Outliers fell to 159,652.
* A [unique fill mount](../spike3/index.kz#L3947) in a top-level owner now uses its solved parent content box. The previous pass treated the parent width of 50 percent as 50 points. The visible vertical bars span x 84–240 against 83–240 in both browsers. The horizontal bar strip spans x 111–388 in all three renders.
* A second root paint (380) carries a zero-offset inner feather. Under the sampled 2.37.0 unblurred behavior, clipping the inverse path to the same bounds leaves no area. [The solid background path](../spike3/index.kz#L12412) now skips this empty fill. The backdrop at (250,15) reads RGB (25,14,37) in all three renders. The intermediate render gave (17,17,27).

### Where the entry pass stopped

The [skeletal follow-up](breadth-rig.md) resolves the target collapse and tests both charts.

The line chart is missing and the overlapping circles collapse into the corner of a black strip. The title, labels, number overlays and pie also retain differences. The next general change would need to pass solved layout bounds and target origins through [constraint evaluation](../spike3/index.kz#L7216) into [skinned paths](../spike3/index.kz#L7681). The two chart boards contain 46 transform constraints, 34 root bones, 22 skins and 64 tendons.

In LineBars, path 1197 uses skin 1202. Tendons 1203 and 1204 read bones 1183 and 1193, constrained to layout objects 1385 and 1416 at normalized origin (0.5, 1). The generated world functions for both targets multiply only identity matrices. Both bones receive the same target at full strength. In Circles the same loss occurs at layout targets 2419 and 2421. Rive's [targetTransform](../rive-cpp/src/constraints/transform_constraint.cpp#L9) composes the target world with the point selected within its constraint bounds. [LayoutComponent](../rive-cpp/include/rive/layout_component.hpp) supplies its local box. The current emitter assumes empty bounds. Restoring separate line endpoints and the six overlapping circles is the next discriminating check. This diagnosis does not establish the cause of every remaining difference.

## Verification

All 13 files were rebuilt against the saved 2.37.0 Canvas and WebGL series. The other 11 files matched all 77 previous RGBA frames byte for byte. The software-versus-Metal entry comparison passed at maxdiff 0 with unchanged hashes for ball_test, click_event, gradients, hello_world, trim_path_linear and echo_show_demo. All 19 packed layout and imported core tests passed.

The [entry probes](../bench/check_breadth_entry.py) measure the table columns, marker coverage, bar bounds and backdrop on every pose against each browser independently. All four reject the old captures. The bar and backdrop checks cover repaired regions only. The [motion checks](../bench/check_breadth_motion.py) still cover road travel, nested opacity and both celebrations.

```sh
python3 bench/check_breadth.py /tmp/entry-sweep
python3 bench/check_breadth_entry.py /tmp/entry-sweep
python3 bench/check_breadth_motion.py /tmp/entry-sweep
zig test rive/packed_layout.zig
```
