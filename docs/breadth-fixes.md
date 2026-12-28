# Breadth follow-up on Metal tiles

See the [later motion fixes and updated count](breadth-motion.md).

The [original census](breadth-census.md) is the baseline. Its 13 files span all boards, while the visual sample selects one board per file, unbound autoplay, ticks 1–7. A new converter can repair a real binding without changing any pixel of that sample.

## Seven-frame sample

| Change | Files rendering | Visually correct | Browser-consensus result |
|---|---:|---:|---|
| Original census | 12/13 | 4/13 | One decode trap |
| PNG and RGBA16 | 13/13 | 5/13 | car_widgets_v01 now shows the dashboard |
| String padding | 13/13 | 5/13 | Unbound scoreboard and player unchanged |
| Cubic easing | 13/13 | 5/13 | Unbound scoreboard and charts unchanged |
| Formula operands | 13/13 | 5/13 | Spotify unbound output unchanged |
| Keyed layout and mount measurement | 13/13 | 5/13 | Scoreboard team names, scores and center table restored |

Scoreboard outliers went from **933 / 971 / 976** to **656 / 814 / 817** (entry / last / worst). The new series is 656, 655, 669, 736, 796, 817, 814. Entry alone would overstate the result. At the last sample both browsers place small red marks over the scores. Tiles places them above the strip. The animated Celebration leaf sits under an absolute layout child. This remains a visible failure. The PNG dashboard has small rendering differences and passes the visual criterion only. The visual counts do not imply exact equality to either browser.

## Evidence by change

* **PNG.** [Image.decode](../rive/sw_image.zig#L19) checks the chunk length and CRC and skips the ancillary iCCP payload. No profile decompression, ICC conversion or display color management is attempted. The first guard hit in car_widgets_v01 was actually sample depth. The decoder must undo filters on the original big-endian bytes, then round each channel to 8 bits. Running the shared decoder directly on all 12 profiled images gave exact agreement with Pillow on the five RGBA8s and at most one channel level on the seven RGBA16s. The latter comparison uses Pillow's 8-bit output. The dashboard now renders at all seven ticks, with 2,545 consensus outliers at each tick. The other two PNG-bearing rows retained their prior scores.
* **Padding.** [Converter 530](../rive/binding.zig#L198) repeats and cuts the authored byte pattern, left by default, right for pad type 1. It leaves reverse input unchanged. The existing 80-byte value limit applies. Both Scoreboard clock runs (161, 164) now have pad operations. Spotify additionally required [numeric formula operands](../rive/binding_plan.zig#L300) bound to the view model. Its current and remaining seconds (1589, 1599) use different edge sources. With song duration 206, setting current seconds to 7 produces 07 and 19. Changing only current seconds to 21 produces 21 and 05.
* **Cubic.** The [planner](../rive/binding_plan.zig#L462) resolves converter 534's explicit backboard index and emits type 28 control points. The motion sampler uses the same easing solver as the animation evaluator. Four Scoreboard total operations and six Main percentage operations in data_viz_demo now resolve. The file-backed test isolates each actual operation and checks that a unit step reaches 0.129162 at one quarter of its duration and 1 at the end. Both pad and cubic reruns left all seven unbound poses unchanged.
* **Keyed styles.** The [packed solver](../rive/packed_layout.zig) reads direction and alignment under the occurrence mask. Summary uses row/row-reverse (2/3) and middle-left/middle-right (3/5). Its outer mounts need [intrinsic dimensions](../spike3/index.kz#L2841) too. Otherwise both team labels sit outside the viewport. ListItem keys left margin in points (0/20) alongside display. The unbound ListMain has no rows. The solver test feeds the decoded idle and click tracks into the same packed solve with a controlled child rectangle. No click or populated list is claimed. Wrapping, general percent margins, and arbitrary content remeasurement during animation remain outside this check.
* **Skipped.** All 64 slnt records omit a value. There is no demonstrated nonzero slant change and weight support alone does not supply general multi-axis variation. No new font axis path, WebP decoder, keyed font size, feather mode switching or audio playback was added.

## Motion diagnoses

**off_road_car** doubles the road translation at half scale. In idle, road_front (slot 6) and road_back (1143) move left by 1,423.093 local units over 90 ticks. At 500 × 500 the 1,000-unit board scales by 0.5. The [translation-only emission](../spike3/index.kz#L14928) subtracts the authored local x from the world offset and adds the live local x directly. The emitted front transform has scale 0.5 and x equal to 735.8624 plus the track sample. A minimum mean absolute RGB difference search against the entry road patch (columns 380–429, rows 386–419) gives leftward travel of 8, 16, 24, 32 pixels in both browsers versus 16, 32, 47, 63 in tiles. The input clocks agree.

**bankcard** samples a stale opacity before the nested paint commit. The [timeline advance](../spike3/index.kz#L11730) precedes the [mount update](../spike3/index.kz#L10271), while the [evaluation cache](../spike3/index.kz#L8033) still has the last render's paint epoch. A temporary trace of the generated evaluator and its uncached implementation at that call gave cached values 0, 0, 1/17.5, 2/17.5 through tick 3, against fresh 0, 1/17.5, 2/17.5, 3/17.5. That shifts [pending child updates](../rive/rive_core.zig#L3148) by a tick. The blue channel at (210,205) rises to 70 at tick 2 in both browsers and tick 3 in tiles. These two diagnoses leave motion code unchanged.

## Verification scope

For each fix I rebuilt affected rows and rescored the corpus against the original Canvas and WebGL 2.37.0 captures, reusing unaffected renders. I also rebuilt all 13 rows and reran Scoreboard after the final content-height adjustment. Outside Scoreboard and the previously trapped dashboard, all 77 tiles frames matched the original census bytes.

The separate software-versus-Metal entry check passed at **maxdiff 0** for ball_test, click_event, echo_show_demo, gradients, hello_world and trim_path_linear. This check covers one pose per fixture. The seven-frame browser comparisons above measure motion.

## Reproduction

Use the same browser package versions and fixture revisions as the census. The runner checks fixture hashes and browser clock logs and writes per-tick counts plus entry and last images. Use a new output directory. With no row numbers it rebuilds all 13. Supplying an existing captures directory reuses its browser series.

```sh
python3 bench/check_breadth.py /tmp/breadth-all
python3 bench/check_breadth.py /tmp/breadth-affected 8 9 10 11 12 13 --refs /tmp/breadth-all
zig test rive/sw_image.zig
zig test rive/binding_plan.zig
zig test rive/packed_layout.zig
for name in ball_test click_event echo_show_demo gradients hello_world trim_path_linear
do
    python3 bench/check_tiles.py "$name" "/tmp/gate-$name"
done
```
