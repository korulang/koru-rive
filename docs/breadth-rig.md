# Layout targets and skeletal paths after 48cf2c4

The [entry sweep](breadth-entry.md) identified coincident bones in Data Viz. The first failure was upstream of the bones. The constraint compiler treated layout components as ordinary nodes and multiplied their authored transforms. For the chart cells every factor was identity.

## From a box to a weighted point

1. The compiler registers each layout target and its packed ancestors. The generated world function reads that cell's solved rectangle in its owning artboard. It subtracts the artboard origin once. In the mounted LineBars board the measured x coordinates of 1385 and 1416 are 10 and 286.667. In Circles the first two cells are at 100 and 181.714. These are pre-anchor coordinates in artboard units.
2. [TransformConstraint::targetTransform](../rive-cpp/src/constraints/transform_constraint.cpp#L9) selects the normalized point inside the bounds in target space. The compiler emits the [anchor](../rive/packed_layout.zig) before source and destination space conversions. LineBars uses (0.5, 0) for the tops and (0.5, 1) for the bottoms. On the dashboard the x extent moved from missing to 260–388 with layout alone, then to 273–401 with anchors. Canvas and WebGL both give 273–402 at y 97–99.
3. The existing bone emitter places a child at its parent's length and evaluates constrained ancestors before descendants. Each generated world function calls its dependencies directly. A chain shares its solve through the current paint slots. A keyed target can move a bone whose own transform has no keys. The timeline-only path now checks the constraint dependencies of the shape and every tendon bone before choosing a static contour.
4. For path 1197, skin 1202 binds two vertices through tendons 1203 and 1204 to bones 1183 and 1193. The compiler resolves slots within the owning board, preserves file order and inverts the authored binds. A singular bind retains identity as in [Tendon::onAddedDirty](../rive-cpp/src/bones/tendon.cpp). The emitted palette starts with identity. Each remaining entry multiplies the current bone world by its inverse bind. The palette length, packed indices and weights are known to Zig at compile time. The four influences specialize independently for each position and each cubic handle. No playback-time object lookup or graph traversal is needed.

## Discriminating poses

The [rig probes](../bench/check_breadth_rig.py) use Rive Web 2.37.0 on both backends at zero and six subsequent 1/30 s advances. All checks run against each backend separately. The isolated poses do not contribute extra files to the 13-file denominator.

* **LineBars** has six white joint centers at x 57, 134, 211, 288, 365 and 442. The probe checks all six and their vertical extent. The shaded area and labels still differ.
* **Circles** has an empty hug leaf in the label row. Its stored height of 44 used to reserve space beside four-unit text. Measuring only content and padding moved the left arc at x 55 from y 199–266 to 210–282, against 211–282 in both browsers. The mounted chart must clip the resulting geometry to its own solved box. Without clipping the last colored row was 304. Both browsers and the corrected build end at 287. The [dashboard probe](../bench/check_breadth_entry.py) also rejects a leaked clip that erased the last bar of a sibling.
* **complex_ik_dependency** exercises a three-bone hierarchy, two-bone IK and blended weights on a six-vertex elbow. Seven horizontal slices match both browsers within a pixel. The browser uses advanceAndApply for this asset. The census still requires advance.
* **ik_anim_test** animates external targets of an eight-bone banner with six IK constraints and one transform constraint. Its cubic cord blends pairs of tendons. The test removes only the trailing entry machine in a separate copy so the same fall_down timeline also exercises direct autoplay. The old timeline-only build showed a stationary cord with moving flags and had 1,409 outliers at entry and 3,186 at tick seven. Both playback paths now yield 0, 0, 0, 0, 195, 489, 498. The probe checks solid cord and pennant pixels against coverage within one pixel in both directions. The frozen cord fails at entry.

Run in new directories with the browser packages installed as for the census.

```sh
python3 bench/check_breadth_rig.py /tmp/rig-poses
python3 bench/check_breadth.py /tmp/rig-census
python3 bench/check_breadth_entry.py /tmp/rig-census
python3 bench/check_breadth_motion.py /tmp/rig-census
zig test rive/packed_layout.zig
zig test rive/sw_raster.zig --test-filter 'four bone'
```

## Dashboard results and limits

| Data Viz stage | Outliers at each of seven ticks |
|---|---:|
| Previous entry sweep | 70,422 |
| Distinct layout targets | 70,279 |
| Normalized anchors | 69,627 |
| Correct hug height before clipping | 71,532 |
| Solved mount clip with sibling restored | 68,127 |
| Empty inner feather omitted | 49,053 |

The apparent regression from correcting hug height came from the bottom arcs escaping the mounted board. During clip development a version that left the mask active across the next background scored 80,675 and lost the pink bar. The final clip respects the mount boundary. On the Circles board, layout 2415 has a black fill with an unshifted inner feather. With blur disabled the clipped inverse covers no interior. The existing root background rule now applies to that layout fill too. Standalone Circles went from 21,018 outliers with the incorrect hug height to 11,714 with the correct height and 1,353 after clearing the black strip.

The visual count remains **8/13**. The title is high, labels and large digits are missing, the legend has misplaced swatches and the pie still has shading differences. The dashboard probes cover the repaired geometry. They cannot establish complete parity. The new mounted clip covers fixed flex boxes with stationary ancestors. Animated mount clipping, rotated layout ancestors, arbitrary constraint cycles and mesh skinning are outside this verification. The singular tendon fallback follows the runtime source and has no dedicated browser pose here.

All 84 sampled frames of the other 12 census files matched the previous sweep byte for byte. All six source-free software and Metal entry comparisons passed at maxdiff 0 with unchanged RGBA hashes for ball_test, click_event, gradients, hello_world, trim_path_linear and echo_show_demo. The packed layout suite passed 20 tests including the rotated anchor case. The separate four-bone raster test passed.
