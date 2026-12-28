# Dashboard and dance poses after aad0b47

**9/13 visually correct in the sampled poses, up from 8/13.** Spotify
Kids now has the right composition and dance. Data Viz is close enough
to read as the same dashboard but still shows a contrast difference
across the numbered bars. It stays outside the count.

The census uses the same 13 pinned assets and stored 2.37.0 Canvas and WebGL
frames as [the skeletal sweep](breadth-rig.md). Each case starts at entry
and advances six more times at 30 Hz. A pixel counts when the browsers agree
within 4 and our premultiplied color differs from both by more than 8.
That rule measures progress. The visual decision also considers the content
of the mismatches.

## Data Viz

| Change | Outliers per tick |
|---|---:|
| Skeletal baseline | 49,053 |
| Pinned root measurement | 46,960 |
| Contain fit and local label placement | 18,097 |
| Grouped swatches | 17,551 |
| Gradient text blending | 14,956 |
| Clockwise compound fills alone | 15,603 |
| Inverse feather winding | 12,032 |
| Measured parametric path size | 8,828 |

* The heading measured against the authored 369 × 109 box even though
  the pinned root occupies 772 × 1058. Using the solved size moved the
  ink from x 70–181, y 6–27 to x 81–192, y 30–51.
* Static leaf mounts 349 and 353 omitted the centered contain transform
  used by the live path. See `rive-cpp/src/nested_artboard_leaf.cpp`.
  The saturated ring now spans x 224–368, y 316–459 in the browser and
  the candidate. Changing arc angles would not fix the mount.
* Labels inherited editor offsets a second time after layout. For example,
  object 932 already has a solved position and carried (85.84, 398.42).
  Apply the text's local transform and align the runs together within
  the auto-height content width.
* The first swatch (1552) has two grouping nodes between it and cell
  1549. Resolve the enclosing measured cell through those nodes. The
  six chip centers now agree within one pixel.
* Gradient text previously bypassed the blend mode honored by solid
  paint. Paint 614 uses overlay (747 = 15). The browser's bar digits
  retain the bar color. See `rive-cpp/src/text/text_style_paint.cpp`.

The pie center exposed two coupled problems. Shape 1923 has a
counterclockwise inner contour. Flag 128 bit 2 describes orientation.
It does not designate a hole. The clockwise fills 2042 and 2043 require
normalizing that contour, as in `rive-cpp/src/shapes/path_composer.cpp`.
The compiler now reverses the necessary packed contours for static,
untrimmed compound shapes whose paints all request clockwise fill.

The overlap then has winding two. The prior mask subtraction erased it.
`Feather::rebuildInnerPath` in `rive-cpp/src/shapes/paint/feather.cpp`
surrounds reversed offset contours with a rectangle. Negating all
windings gives the same nonzero test and lets the renderer retain
the original cubics. The second tile operand is now an intersection.
Four color samples from the rim through the center match both browsers
within two channel units. The original center was flat RGB (63,41,88).
This covers the unblurred inner path. Blur remains disabled.

LineBars clips gradient rectangle 1421 to the skinned graph. The layout
solver without intrinsic measurements gave the rectangle a height of
83.94 units. The measured flex box gives it 182.46. The gradient itself
ends at 186. This follows `Shape::controlSize` in
`rive-cpp/src/shapes/shape.cpp`. The new path reaches the bottom
of the chart. Red samples down column 309 are 33, 35, 38, 43 and 48,
matching both browsers. The previous path reached 48 by the third sample.

The numbered strip at y 171–230 accounts for 3,982 of the 8,828
remaining consensus outliers. The highlights and tint across the digits
still differ, particularly on the purple bar. The overlay check proves
that gradient text no longer paints plain white. It cannot establish all
paint contributions. Smaller text and bar edges also differ. All seven
sampled dashboard frames are stationary.

## Spotify Kids

The album cover lost its viewport base when an ancestor transform was
keyed. Composing that base around the local chain restores x 176–323
and top y 64. The character still hid its hands.

In Artboard CH, Dance keys two different Y axes (slots 621 and 622).
Each is inverted. The joystick applies normalized time even if the
scrub animation has no active state of its own. See
`rive-cpp/src/joystick.cpp`. Bind a lone destination track to the
axis evaluator at compile time and pass the child's animation mask to
the draw-rule evaluator. Recursive scrubs and competing destinations
retain the existing path.

The hands follow an additional dependency. Rule 538 attaches the cuff
and fingers to drawable 540, whose own rule 551 can move the forearm.
The runtime orders these dependencies in `rive-cpp/src/artboard.cpp`
before splicing. Previously the compiler attached the cuff only to the
fallback copy. Attach static followers to an unambiguous switching
anchor before expanding its variants. This covers one level and leaves
ambiguous repeated anchors and independently switching runs unresolved.
Both cuff centers track both browsers within a quarter pixel in all
seven frames. The intermediate forearms-only build fails this check.

The embedded Inter Tight face builds “i” from dotlessi and dotaccent,
and “:” from two periods separated by 809 font units. The outline
reader skipped both while preserving their advances. It now flattens
translated simple components, excluding nested components, point
attachments, component deltas and transforms. Browser ink probes catch
both omissions even though the consensus outlier count did not move.

Clockwise normalization also removes red seams inside the hands.
In an 8 × 13 strip just inside each moving cuff the old build covered
77–81 pixels. Both browsers and the new build cover 103–104.

| Spotify Kids | Entry | Seventh tick |
|---|---:|---:|
| Skeletal baseline | 36,797 | 38,511 |
| Image base | 7,801 | 11,347 |
| Keyed joystick | 3,975 | 4,354 |
| Dependent targets and text | 3,211 | 3,637 |
| Clockwise fills | 3,112 | 3,536 |

At 500 × 500 the full dance, control layout and text agree visually.
The hair tip and red-area vertical centroid are within one pixel of each
browser in every pose. At tick seven the earlier image-only fix placed
the tip at y 189. The candidate and both browsers now put it at y 166.
The cover is sharper than the browser images and the lower silhouette
ends two pixels higher on the seventh tick. This is a visual pass with
residual raster and pose differences.

## Open investigations

* **Animated mount clipping remains unverified.** Across the decoded
  corpus, five type-452 mounts in Scoreboard and four in Data Viz had
  no direct animation keys for overrides 663/664. An animated ancestor
  can still resize or move a mount. The compiler's fixed clip excludes
  runtime origins, animated chains and constrained mount paths. A useful
  discriminating pose changes a parent width across overflowing child
  geometry with an unclipped sibling immediately after it. Check the
  clip after mount placement and before child content against
  `rive-cpp/src/artboard.cpp` around line 3366.
* **Arbitrary constraint cycles remain unverified.** The decoded parent
  graph plus 97 explicit target edges (property 173 on types 81, 82,
  83, 87, 88, 89, 165 and 625) was acyclic. Four edges came from
  Electrified Button, six from Spotify Kids, 52 from Data Viz and 35
  from Zombie Skins. This omits implicit dependencies and IK peers.
  `rive-cpp/src/dependency_sorter.cpp` detects a revisit while visiting
  and returns false. The compiler guards selected self and descendant
  cases. It has no equivalent general cycle check.

## Verification

The two changed scenes were captured afresh with `oracle/render_browser.mjs`.
All 28 fresh frames (two scenes, two backends, seven ticks) matched
the stored premultiplied pixels exactly. The remaining census checks
use the saved series. The visual scope is the unbound default artboard
at 500 × 500 over this interval. No interaction or later timeline is
implied.

The tests compare each probe to each backend separately. The old captures
fail the swatch, label, cover, wrist, dance, compound text, finger, pie
and chart-fade checks. The gradient overlay and finger checks also reject
intermediate builds that already fixed layout and draw order respectively.

With the pinned browser packages installed, run in a new directory.

```sh
python3 bench/check_breadth.py /tmp/dashboard-census
python3 bench/check_breadth_entry.py /tmp/dashboard-census
python3 bench/check_breadth_motion.py /tmp/dashboard-census
for name in clockwise draw_dependencies packed_layout sw_raster ttf
do
    zig test "rive/$name.zig"
done
```

For the source-free gates, build each target and compare both isolated
runs. All six software and Metal pairs passed with maxdiff 0. Both
hashes per pair also matched the archived baseline.

```sh
for name in echo_show_demo ball_test click_event gradients hello_world trim_path_linear
do
    python3 bench/check_tiles.py "$name" "/tmp/dashboard-$name"
done
```

The spike source is close to the compiler's 1 MiB input limit. The
joystick map, static draw followers and contour reversal are separate
compiler helpers in `rive/`. Further large additions should also live
outside the main source file.

The final sweep rebuilt all 13 files and checked all 91 frames. Nine
files matched the previous sweep byte for byte on all seven frames.
Outside the two target scenes, Car Widgets moved from 2,545 to 2,530
outliers and Game Menu from 2,994 to 2,973 at each tick. Their visual
grades did not change. Game Menu still lacks body copy. Electrified
Button and Zombie Skins remain unresolved alongside Game Menu and
Data Viz. All 14 entry probes and four motion probes passed.
