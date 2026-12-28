# Motion follow-up on Metal tiles

[Later entry fixes and remaining Data Viz constraints](breadth-entry.md)

The [previous sweep](breadth-fixes.md) reached 5/13 visually correct. The same unbound 500 × 500 sample now reaches **7/13**. Both motion cases pass visual review across the seven poses. The three changed rows are below. Counts use the [original browser consensus rule](breadth-census.md).

| File | Previous worst | Outliers by pose, beginning at entry | Verdict |
|---|---:|---|---|
| off_road_car | 5,791 | 1,621 · 1,641 · 1,566 · 1,611 · 1,601 · 1,674 · 1,644 | Road follows browser motion. Small wheel and axle rendering differences remain. |
| bankcard | 10,066 | 43 · 43 · 43 · 45 · 128 · 122 · 262 | Nested fade follows both browsers. Minor shading differences remain. |
| superbowl | 817 | 656 · 649 · 649 · 656 · 674 · 684 · 683 | Celebration placement fixed. Still excluded for visible center-table spacing and marker differences. |

## What changed

**Road translation.** The [transform emitter](../spike3/index.kz#L14856) now composes translation keys through the same parent affine matrix used for keyed rotation and scale. A singular authored local matrix takes the explicit ancestor chain. At half scale, matching the entry road patch over successive poses gives leftward displacements of 0, 8, 16, 24, 32, 40, 47 pixels. Canvas agrees exactly and WebGL measures 39 at the penultimate pose. The previous path moved 16 pixels at the first advance.

**Nested opacity.** Before changing evaluation order, I compared the blue channel at (210,205) in both browser series. Both read 54, 55, 70, 71, 85, 86, 101. That alternating pattern agrees with the existing [pending update rule](../rive/rive_core.zig#L3148). A clean child retains its paint on the first host change and commits the newest value on the next eligible advance. A forced flush every frame would lose that behavior. While the scene is advancing, [evaluators](../spike3/index.kz#L8017) now bypass both reads and writes of paint memo entries. Rendering retains its own epoch and the normal memoization path. Tiles now reads 53, 54, 69, 70, 85, 86, 100 instead of 53, 54, 55, 70, 71, 86, 87.

**Celebration placement.** In Summary, the absolute overlay (3315) has 100% width, zero height and a bottom pin. The fixed child (3317) overflows upward. Omitting the overlay from the flex row was correct, but looking it up as an ordinary flex item lost the box. The [packed solver](../rive/packed_layout.zig) now resolves the absolute edges separately, permits overflow from a zero-height axis and applies the [leaf's contain fit](../spike3/index.kz#L6115) under the parent occurrence mask. The 200 × 200 board fits in 171.82422 × 134.83203 at scale 0.67416. This path covers contain-fit leaves with static node transforms in live packed layouts.

The first correction alone superimposed both bursts because the dynamic chain rebuilt outer mounts 142 and 188 from ordinary node coordinates. The [crossing](../spike3/index.kz#L15916) now preserves the solved instance matrix for static layout boxes. The distinction matters in data_viz_demo, where an unsolved fallback introduced a white patch during development. At the last sample, the two bursts span x 188–205 and 344–360 in tiles, compared with 188–205 and 344–361 in Canvas and 188–205 and 344–360 in WebGL.

## Verification scope

I rebuilt all 13 rows during the sweep against the existing Rive 2.37.0 Canvas and WebGL captures. After narrowing static mount reuse to solved boxes, I rebuilt the affected Scoreboard and Data Viz cases again. The latter recovered its previous bytes. All 70 poses in the ten rows outside the table matched the previous sweep byte for byte. The visual count covers the sampled board and autoplay only.

The independent software-versus-Metal entry check passed at maxdiff 0 on ball_test, click_event, gradients, hello_world, trim_path_linear and echo_show_demo. Each isolated RGBA hash also matched its previous result. All 18 packed layout and imported core tests passed, including the zero-height overlay regression and the existing nested-opacity commit test.

## Reproduction

Use the [census prerequisites](breadth-fixes.md#reproduction). The [motion checks](../bench/check_breadth_motion.py) compare displacement, channel levels and expanding red bounds against each browser independently. All three checks reject their respective previous renders. These checks complement visual review and the separate exact software-versus-Metal entry comparisons.

```sh
python3 bench/check_breadth.py /tmp/motion-check 5 6 9
python3 bench/check_breadth_motion.py /tmp/motion-check
zig test rive/packed_layout.zig
```
