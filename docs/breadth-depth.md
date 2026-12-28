# Beyond the seven entry poses

The [previous grade](breadth-final.md) describes the initial unbound
poses. This sweep tests the same 13 selected boards at 500 × 500. It
adds 13 full default playback runs and 14 explicit state machine runs.
The extra bound Game Menu test below is blocked before its first
compiled frame. It is excluded from the 27 completed comparisons.

## What ran

Each row covers the first animation selected by Rive autoplay, including
the endpoint and one additional pump. A loop runs for one work area.
The first pump advances by zero, then each callback advances 1/30 s.
The browser can stop scheduling callbacks after a one-shot finishes.
All times below are seconds. Counts in the last column include the
initial pose. Every tick was compared except where specified.

| File | Default timeline | Explicit machine runs |
|---|---|---|
| Light Switch | Off, 1 | 36 ticks. Two pointer presses turn it off and back on. |
| Lock | IdleClosed, 1 | 80 ticks. Open at tick 6, closed at 44. |
| Rocket | idle, 1 | 112 ticks. Hover, press, release, finish press, leave. |
| Juice | walk, 1 | Work area 30–90 of 180 authored frames. No root machine. |
| Off Road Car | idle, 3 | One complete road loop. No root machine. |
| Bankcard | Timeline 1, 2 | 92 ticks through the reveal and settled card. |
| Electrified Button | hoverOn, 1 | 132 ticks. Enter at 11, leave at 71. Trim, sparks and hover layers. |
| Spotify Kids | Lyrics_Joystick, 212 | 70 ticks of pointer drag and release, 48 ticks of direct Drag ON true/false. |
| Scoreboard | timer-event, 1 | 92 ticks including the entry celebration. No simulated game updates. |
| Car Widgets | Timeline 1, 1 | 92 ticks, stationary without bound data. |
| Data Viz | Timeline 1, 2 | 92 ticks, stationary without bound data. |
| Game Menu | Timeline 1, 1 | ListMain, 92 ticks, stationary without bound data. |
| Zombie Skins | Death_140, 1 | Motion, 330 + 125 + 205 ticks in three independent runs. |

The Spotify run pumped 6,362 ticks. It scored 130 frames including the
neighbors of all 42 noninitial lyric keys and the endpoint. This tests
the visible scene at those times. With the model unbound the lyrics
are hidden. The pointer went from (22,742) through (190,742) to (360,742).
Both runtimes entered Drag ON at tick 6 and stayed there after pointer
up at tick 45. The direct Boolean run verifies Drag OFF independently.
Neither run establishes continuous bound scrubber position or lyric
selection. The final extra pump after 212 s is also a host scheduling
difference. Rive stopped its callbacks while the compiled harness still
advanced the nested character. This sample is outside the authored span.

Zombie Motion covered a full two-second cycle of each of the four walking
poses, hit values 0–4, all three bullet triggers, Z1 and Z2, death and
death blend inputs 0, 50 and 100. A write of numSkins 2 produced no
transition in either browser. The skins layer has transitions for 0 and
1 only. Z3 is not counted as exercised.

The evidence is for the selected timelines and input sequences. It
does not exhaust independently selectable clips such as Juice color
changes, alternate car actions, nested boards or bound view models.
Pointer schedules enter at the artboard-coordinate API after browser
coordinate conversion. They do not exercise DOM event routing.

## Repaired differences

* Rocket Press leaves some parts at zero opacity. Idle and Roll_over
  leave those properties unkeyed. Falling back to the authored value
  brought pink parts back. Hold outgoing opacity on a layer change, as
  for transforms. The final frame fell from 2,032 consensus outliers to
  238. The same defect exposed a spare arm in Zombie Pose_3. Pose_2
  hides slots 920, 1009 and 1086, then Pose_3 leaves them unkeyed.
  The previous build reached 7,580 outliers at tick 158.
* The Rocket exit gate originally changed state at 93. Both browser
  players returned to Roll_over at 94. Rive compares
  [accumulated float seconds](../rive-cpp/src/animation/linear_animation_instance.cpp#L309)
  to [the exit time](../rive-cpp/src/animation/state_transition.cpp#L205).
  Sixty float additions of 1/30 fall just short of two seconds.
  The compiled root machine now keeps that separate clock for exit
  comparisons. The tested state runs at unit speed.
* Even with the right state trace the arrow turned white at tick 93.
  Color tracks alone defaulted missing loop mode to repeat. The
  [generated default](../rive-cpp/include/rive/generated/animation/linear_animation_base.hpp)
  is zero, a one-shot. The new check reads the arrow at (249,264) on
  ticks 93 and 94. The old render gave 255 twice. Both references and
  the corrected render give 205 then 255.
* Zombie's NumDeath blend drives property 202 of the Skin remap in
  Death. The compiler read the old time before updating root blends,
  so the previous head appeared for another frame. Apply the blend
  before [nested remapping](../rive-cpp/src/animation/nested_remap_animation.cpp#L7).
  At tick 159 the outlier count fell from 8,924 to 1,165. Small floor
  drops and shading still differ during the effect.

## Game Menu limit

ListMain does not expose the individual item hover listeners. On the
separate ListItem board, bound to its ListItem view model instance 0,
both players enter hover_ON at tick 6 and return to idle at 71. The
click did not open the item in this standalone setup. The compiled
renderer fails before drawing with `sw: image decode UnsupportedFormat`.
All eight portrait assets are RIFF/WEBP VP8X. The [image decoder](../rive/sw_image.zig)
expects PNG. Adding a WebP codec is outside this verification pass.
Further behavior after decode remains unknown.

## Reproduction

Use a fresh output path for each run. Install the pinned browser packages
with `npm ci --prefix oracle/comparison` and use the same macOS environment
as [the entry census](breadth-dashboard.md#verification).

```sh
python3 bench/check_breadth_depth.py /tmp/depth
python3 bench/check_breadth_depth.py /tmp/focused rocket zombie variants
# Known failure on the extra bound artboard
python3 bench/check_breadth_depth.py /tmp/bound item
```

The [harness](../bench/check_breadth_depth.py) checks the fixture hashes,
input receipts, browser version, callbacks, advance clocks and compiled
frame sequence. It compares changes of active animation index against
browser state names on each driven tick. At electric tick 71 Rive also
reports sparks 2 again. The index stays the same, so this one restart
is covered by pixels only. Each scores.json row records tick, consensus
outliers, changed Canvas pixels and changed compiled pixels relative to
the preceding capture. Pixel ceilings guard against regression. They
allow raster differences and are not evidence of pixel identity.

## Results

All 27 default cases passed their regression checks after the final
rebuild. They span 8,464 scheduled ticks and 2,232 scored poses per
backend. The initial Rocket color check rejects the pre-fix capture at
tick 93. The final arrow is gray there and white at tick 94. The Zombie
arm check now sees 2,433 outliers at tick 158. The six software and
Metal pairs retained the archived hashes at maxdiff zero. All 82 Zig
tests passed.

The long Spotify and first Zombie browser processes stalled in teardown
after writing the frames and final player reports. I stopped those
processes, verified their complete captures and clocks, and repeated
the driven cases with browser state tracing. The repeated Zombie PNGs
matched the initial captures. For the rebuilds I reused compiler caches
and browser series, then validated the per-case logs and scores.
