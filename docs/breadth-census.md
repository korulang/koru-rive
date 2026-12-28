# Breadth census · Metal tiles

[Follow-up fixes and seven-frame verification](breadth-fixes.md)

**13 of 13 compiled, 12 rendered, 4 looked correct in the sampled poses.** Two more were close at entry and diverged in motion, six had visible errors at entry and one trapped before the first frame. No missing verb or compile rejection surfaced. None of the 12 was pixel-identical to either browser throughout.

The strongest evidence for new decoder work is **car_widgets_v01**. For visible fidelity, **data_viz_demo** loses most of a dashboard, and **electrified_button_simple** isolates a severe geometry error on one artboard without nested boards or data binding. **bankcard** would be easy to misclassify from a still.

[Corpus manifest and raw counts](breadth-corpus.json) · Koru Rive `e3f33ab` · Apple M2 Pro · 2026-12-28

## What appeared on screen

All rows passed `load-scene` and built a ReleaseFast tiles executable. Verbs are the transform's reported count before tile lowering. The three pixel counts are **entry / last / worst** across seven 500 × 500 frames. A pixel counts when Canvas and WebGL agree within 4 levels and tiles differs from both by more than 8. Smaller objects deserve a close look even at low counts.

| # | File stem · selected artboard | Verbs | Outlier pixels | Verdict and observed behavior |
|---|---|---:|---:|---|
| 1 | light_switch · New Artboard | 27 | 62 / 62 / 62 | **Visually correct.** Gray square and amber circle in place. Small circle-edge differences. No switch input. |
| 2 | lock_icon_demo · Artboard | 42 | 84 / 84 / 84 | **Visually correct.** Closed lock and keyhole centered. Residual confined to the small icon. |
| 3 | rocket · New Artboard | 188 | 224 / 224 / 224 | **Visually correct.** Both browsers also show a stationary up-arrow button. No launch exercised. |
| 4 | juice · New Artboard | 268 | 700 / 597 / 700 | **Visually correct in motion.** Glass, straw, feet and shadow move together. From entry to last, 22,307 / 22,283 / 22,219 pixels change substantially in Canvas / WebGL / tiles. |
| 5 | off_road_car · New Artboard | 1,429 | 1,621 / 5,791 / 5,791 | **Motion drift.** Vehicle and duck present. The road contour under the wheels diverges progressively. At the end most outliers lie in rows 350–449. |
| 6 | bankcard · main | 7,958 | 43 / 9,795 / 10,066 | **Fade mismatch.** Card appears too dim on alternating samples. At the last frame, pixel (210,205) is RGB (54,42,101) / (53,41,101) / (51,35,87). |
| 7 | electrified_button_simple · Button | 901 | 11,132 / 11,132 / 11,132 | **Wrong geometry.** Blue pill disappears. The electric outline bunches behind the center of the full-width label. |
| 8 | spotify_kids_demo · Main Artboard | 1,684 | 36,797 / 38,511 / 38,511 | **Wrong composition and motion.** Enlarged cover art spills below its slot, the character is shifted and its arm and body poses differ. |
| 9 | superbowl · Scoreboard | 3,713 | 933 / 971 / 976 | **Wrong placement.** Center scores and team labels disappear from the white strip. Fragments land at the ends. Browsers show small changes while tiles stays still. |
| 10 | car_widgets_v01 · Main_Artboard | 11,474 | No frame | **Runtime crash.** 923 static slots, then `sw: image decode UnsupportedPng`, SIGTRAP (5). Both browsers drew the dashboard. |
| 11 | data_viz_demo · Main | 6,823 | 179,447 / 179,447 / 179,447 | **Wrong layout and background.** Panels pile up at the top with a black band across them. Most of the lower dashboard is empty. |
| 12 | game_menu_ad_police_files · ListMain | 568 | 2,994 / 2,994 / 2,994 | **Missing text.** English heading survives. Japanese line has gaps and the small copy below is absent. Both unbound browsers also leave the list area empty. |
| 13 | zombie_skins · Zombie_test 4 | 3,894 | 7,664 / 7,664 / 7,664 | **Extra and misplaced parts.** Two detached green drops at lower right and displaced hand details. Main silhouette survives. |

## Which missing capabilities recur?

Counts are distinct files out of 13, across **all** boards, including dormant content. These are specific gaps checked against the source. Only the crash has a demonstrated link to a decoder guard. The other rows identify demand without assigning a cause to a screenshot.

| Files | Capability absent or partial | Evidence and scope |
|---:|---|---|
| 4 | Font axes beyond weight | 64 `slnt` records in #7, #9, #10, #11. [Text setup](../spike3/index.kz#L4160) applies only `wght`. All 64 omit the axis value. Weak demand for actual slant changes. |
| 3 | PNGs with embedded ICC profiles | #9 (1), #10 (7), #13 (4) contain `iCCP`. [Decoder](../rive/sw_image.zig#L44) rejects that chunk. #9 and #13 completed, so presence alone predicts no failure on the chosen path. |
| 2 | String padding in live bindings | #8 and #9 each have one length-2 `DataConverterStringPad` (530). [Planner](../rive/binding_plan.zig#L140) indexes it, but [flatten](../rive/binding_plan.zig#L453) has no case and returns false. |
| 2 | Cubic easing on binding converters | #9 and #11 reference interpolator 0 from converter 534. In each, the sole backboard interpolator is CubicEase (28). [Planner](../rive/binding_plan.zig#L513) accepts only scripted type 972 for an explicit ID. This is separate from animation easing. |
| 2 | Keyed layout style changes | #9 keys direction (598) and alignment (632) twice each. #12 keys left margin (508) twice. These keys are outside the [live layout property set](../spike3/index.kz#L5056). |
| 1 | 16-bit PNG input | #10 has seven 16-bit RGBA PNGs and four 8-bit PNGs. All seven 16-bit images also carry ICC profiles. The four 8-bit images have no rejected chunks. |
| 1 | WebP image decoding | #12 contains eight RIFF/WEBP images. [Image.decode](../rive/sw_image.zig#L19) requires PNG. No image decode trap in the unbound list pose. |
| 1 | Keyed font size | #12 has 15 tracks for property 274. [Glyph setup](../spike3/index.kz#L4149) reads the authored size. This count concerns animation tracks, independent of numeric binding support. |
| 1 | Keyed inner/outer feather selection | #10 keys 752 ten times. [Feather selection](../spike3/index.kz#L14914) uses the authored Boolean while strength and offsets have live expressions. |
| 1 | Audio event playback | #12 has five AudioAssets and five AudioEvents. The headless tiles gate has no audio playback path. No event was triggered. |

**Crash trace.** The tiles branch of [image drawing](../rive/sw_raster.zig#L776) calls [tileImage](../rive/tile_plan.zig#L16), which calls the shared PNG decoder. The [bit-depth guard](../rive/sw_image.zig#L30) runs before chunk parsing. Of the 11 PNGs in #10, only the seven 16-bit assets can produce the reported error here. The log does not identify which of those seven came first. The `sw:` prefix comes from the shared panic site.

**Common features with mixed outcomes.** State machines occur in 11 files, text, clipping shapes and nested state machines in seven each, skins, trim paths and binding contexts in six each, images, layout components and feather in five each. A skin appears in both the successful lock and the broken button. Counting every skin as unsupported would misdirect the next investigation. #12 also contains one unnamed decoder type (526), retained in the manifest without inferring its behavior.

## Reproducing the sample

Twelve originals are in [rive-app/rive-cpp at ab31250](https://github.com/rive-app/rive-cpp/tree/ab3125064f8e0c81c3c4096c6781f94343745d4a/tests/unit_tests/assets), available locally through `rive-cpp/`. #13 is [the tracked ladder file](../ladder/zombie_skins.riv). All bytes were checked against those Git revisions. The sample deliberately spans small icons through multi-board demos outside the six [tile checks](../bench/check_tiles.py). This is a purposive sample of shipped test and demo assets, with no estimate of community-wide prevalence.

1. Use each manifest path and exact board name. With `bench/` on Python's import path, call [check_sw.build](../bench/check_sw.py#L24) with a fresh directory, `fixture=Path(path).resolve(), board=artboard, viewport=(500,500), motion=True, autoplay=True, target="tiles"`. This runs `koruc build bench-gate.kz --build=tiles -O ReleaseFast` with the series driver, `SPIKE3_NOVMC=1` and `SPIKE3_ROOT_PLAYBACK=autoplay`. The sweep reused two build directories for compiler caching after the first pair, with separate run outputs and verified object counts and board indices.
2. Run each executable in its own directory with `SPIKE3_FRAME_COUNT=6 SPIKE3_FRAME_DT=0.03333333333333333 SPIKE3_FRAME_DIR=$PWD/steps SPIKE3_TRACE=1` after creating `steps`. Compare entry `spike3-frame-0.rgba` and steps 0–5 with browser ticks 1–7. Clocks advanced from zero to six. No bound VM, pointer input or explicit machine. The 200 ms window says nothing about later loops or interactions.
3. For each of `rive_canvas` and `rive_webgl` at 2.37.0, use a fresh existing series directory and run the following with the oracle dependencies installed. Both backends reported seven single callbacks, zero initial delta, six 1/30 s advances and no errors.

```sh
RIVE_FIXTURE="$file" RIVE_BROWSER_SERIES="$dir" RIVE_TRACE_CLOCK=1 \
  node oracle/render_browser.mjs "$backend" 7 "$dir/last.png" 500 "$board"
```

For scoring, premultiply RGB by alpha with nearest-integer rounding and retain alpha. Use the largest absolute channel difference per pixel. The manifest records browser disagreements above 4 (`browser_split`), consensus outliers (`tile_outliers`) in time order, and entry-to-last changes above 32 (`changed_at_end`, Canvas / WebGL / tiles). I inspected entry and last frames side by side. These thresholds describe residuals and do not define a pass gate.

Object histograms come from [feature_probe](../oracle/feature_probe.zig) using [rive_core.decode](../rive/rive_core.zig#L1313). Additional counts use KeyedProperty.propertyKey, axis tag 289, converter properties and embedded image headers. Object IDs are zero-based decoded indices. The compiler binary SHA-256 was `d1b8c298743f2b8eab65d57455a73dc6fbb38b80d850fcd5cb2686590239f8dc`.
