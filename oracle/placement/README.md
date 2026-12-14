# Check a placement hypothesis against Rive observations

## Check the current layout

Run `python3 oracle/reset_phase_probe.py --check-layout --cache DIR` on
matched browser and Metal samples from the scoreboard. Check the capture
revision first. The default shared cache can still contain older renders.
The command checks horizontal bounds at ticks 1, 3, 5, 7 and 9. The first
pose must match exactly. Later edges allow one pixel of raster variation.
Exit 1 reports a placement mismatch. Keep the full color comparison too.

The independent layout check is `oracle/probe_yoga.cpp` on
`reset_phase.riv`, artboard `main`. Layout component 3 fills 62 × 116.
Using the authored width of 109 centers the nested list item at 54.5
instead of 31. The three slots start at x = 0, 62 and 124.

## Check the frame clock

With the local rive-cpp debug archives and scoreboard dependencies, run

```sh
work=$(mktemp -d)
bash oracle/build-dump.sh "$work/dump_vmbound" --vm-bound
python3 oracle/placement/check_clock.py "$work/dump_vmbound" --cache DIR
```

For a live browser check, run the same command with `--live-browser` in
place of `--cache DIR`. It captures Canvas and WebGL in a temporary directory
and checks each against the same C++ clock. It needs Chrome and the pinned
web runtimes. To keep the packages separate from `/tmp/rive_oracle`, use

```sh
export RIVE_ORACLE_ROOT="$(mktemp -d)"
npm install --prefix "$RIVE_ORACLE_ROOT" --ignore-scripts playwright-core@1.65.2 pngjs@7.0.0 \
  rive_canvas@npm:@rive-app/canvas@2.37.0 rive_webgl@npm:@rive-app/webgl@2.37.0
python3 oracle/placement/check_clock.py "$work/dump_vmbound" --live-browser
```

Calling `draw()` without the simulated timestamp repeated the first WebGL
pose at all five ticks on this fixture. The tick 9 vertical error was 64.6
pixels. Passing the last pumped timestamp kept the five Canvas PNGs
byte-identical and brought both browsers within 0.6 pixels at every tick.

This compares the vertical edges of all three reset_phase circles at ticks
1, 3, 5, 7 and 9. The C++ recorder binds the default view model. With
`--single-advance` it advances the state machine once per frame. The saved
browser and Metal bounds must each be within one pixel of those clipped
bounds. The digest rounds translations to tenths of a pixel.

Each capture also has to agree with the C++ horizontal center in each slot.
Clipping the top narrows the visible circle symmetrically. At tick 9 the
browser covers columns 17 through 43 in the first slot. Its midpoint is
30.5 using pixel edges, within half a pixel of the recorded 31. Metal covers
17 through 44. Checking the centers catches a shared horizontal shift.
Keep the layout check above to catch width errors that preserve the center.

The default dump also advances the artboard after the state machine, as
required to reproduce historical recordings. That second advance moves
nested rows again on this fixture. The check requires this control to miss
at every sampled tick. It measures timing and leaves subpixel coverage open.

## Check clipping independently

Build a copy of `input.kz` in a temporary directory with `koruc input.kz`.
With a sibling Koru checkout, Lean 4.25.0 and its C compiler, run

```sh
python3 oracle/placement/check_model.py "$work/a.out"
python3 oracle/placement/check_model.py "$work/a.out" --cache DIR
```

The first command runs the 2,472 generated intervals. The second adds the
1,800 reference spans at both dx = 0 and dx = 23. It needs NumPy and Pillow.
The runner sends the same JSON objects to the Koru probe, a pixel loop and
the [Lean model](Clipping.lean). Lean proves that bit x is set exactly when
x is inside the cell and x minus the shift belongs to the source interval.
The proof uses mathematical integers. Replay checks the compiled Koru
calculation for the requested inputs with widths up to 63.

To compare with the actual Metal foreground after checking the arithmetic, run

```sh
python3 oracle/placement/check_model.py "$work/a.out" --cache DIR --metal
```

This uses the same decoded rows and the current unshifted layout. Exit 1
indicates a differing mask. The report counts changed rows and pixels and
gives the first tick, row, cell and differing local x coordinates. A one-pixel
shift can preserve the count while changing both ends. The mask uses
red minus green greater than 16. Check full RGBA separately with
`oracle/replay_samples.py` because two colors can share a mask bit.
The model check alone makes no claim about Metal or capture provenance.

For a negative control, return `bits` instead of `bits << @intCast(left)`
in a scratch build. The reducer isolates a width-two cell, source [0, 1),
shift +1. The wrong mask is 1. Both independent checks return 2.
Each answer contains one pixel.

These checks cover the geometry of the model. The actual Metal observations
enter the TSV comparison below. For newly scored rows, use
`python3 oracle/replay_samples.py reset_phase --cache DIR --require-pinned`
to require the same ten PNGs that supplied the score. A digest pins bytes,
so check the rendering revision separately.

## Replay the historical 23-pixel shift

The TSV experiment below keeps its original hypothesis so it can explain
the old captures. A fixed renderer should disagree with that hypothesis.

Run from koru-rive with a sibling Koru checkout and the saved reset_phase
captures. Use a Python environment with Pillow and NumPy. The first command
should report a mismatch (exit 1) on the December 13 samples. Exit 2 means
the capture check failed. Confirm it before interpreting the transcript.

```sh
python3 oracle/replay_samples.py reset_phase
work=$(mktemp -d)
cp oracle/placement/input.kz "$work/"
python3 oracle/reset_phase_probe.py --tsv > "$work/rows.tsv" &&
  (cd "$work" && koruc input.kz && ./a.out < rows.tsv)
```

Run the synthetic controls independently of the saved captures after building.

```sh
python3 oracle/placement/selftest.py "$work/a.out"
```

Both producers in the Koru program ask the same resumable effect
`! probe Span -> u64` which pixels survive a horizontal translation
inside a cell. The consumer clips the interval and returns a bit mask.
Bit x represents local pixel x, with bit zero at the left edge.

* The generated cases enumerate all half-open intervals for widths 1–8
  and shifts from −(width+1) to width+1. Pixel enumeration gives an independent
  answer. Of 2,472 cases, 330 distinguish an inclusive right edge and
  630 catch a run placed flush left with the correct length.
* Replay compares that answer with measured Metal foreground masks.
  Each row contains tick, y, cell, local begin and exclusive end of the
  reference run, visible width, horizontal shift, Metal count, and
  decimal Metal mask. Both masks use red minus green above 16. A split
  reference run invalidates the input. Metal can have disjoint runs.
  Replay checks the mask against the width and count before comparing it.
  Missing, duplicated, or reordered samples invalidate replay.

For the saved samples reviewed against Rive 94a2f9a, tick 1 suggested a
23-pixel shift and 62-pixel cell spacing. The third cell has 56 visible
pixels. Summed absolute count error fell from 2,255 to 125. Of 1,800 rows
including empty rows, 125 still differed by one pixel. The first was tick 1,
y 44, cell 0, with 14 predicted and 15 measured.

Another 10 rows matched in count but differed in position. At tick 1,
y 72, cell 0, the model predicted [49, 59) and Metal showed [50, 60).
In total, 135 rows differed at 145 foreground pixel positions across five
frames. This is a diagnostic, so
the program returns 1 for any remaining mismatch and 0 for agreement.
Malformed input or a failed property check stops the program with a diagnostic.

Equal foreground masks can hide different colors. Keep the original
pixel comparison. The model fits saved data and does not identify the
renderer code responsible for the difference.

## Compare Metal sampling modes

On macOS with Metal, build once from the repo root. The check uses fresh
directories for each run. It compares the same ten advances with one and
four samples per pixel. The default render is the control for this test.
The browser comparison above remains a separate check.

```sh
work=$(mktemp -d)
SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/reset_phase.riv" \
SPIKE3_AB=multi-main SPIKE3_VM_NAME=multi-main SPIKE3_LIST_ROWS=1 \
SPIKE3_FB_W=180 SPIKE3_FB_H=120 SPIKE3_FRAME_COUNT=10 SPIKE3_FRAME_DT=0.0333333 \
SPIKE3_FRAME_DIR="$work" koruc build bench-frames.kz --build=metal \
  -O ReleaseFast -o "$work/frames" &&
  python3 oracle/placement/check_sampling.py "$work/frames"
```

The red channel at one sample must contain background, fill and bars.
The modes must differ at edges and agree exactly elsewhere. An edge pixel
has both foreground and background in its clipped 3×3 neighborhood in
the four-sample image. This test catches a blank single-sample readback
and a switch that leaves four-sample rendering enabled in both runs.

## Check trigger delivery and opacity

Use the same browser packages as the live clock check, a sibling Koru
checkout for `scripts/differential.py`, and Metal. Run from the Rive root.

```sh
python3 oracle/backend_consensus_selftest.py
work=$(mktemp -d)
SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/reverse_state_freeze.riv" \
SPIKE3_AB=Artboard SPIKE3_VM_NAME=Panel SPIKE3_FB_W=200 SPIKE3_FB_H=200 \
SPIKE3_FRAME_COUNT=10 SPIKE3_FRAME_DT=0.0333333 SPIKE3_FRAME_DIR="$work" \
  koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames" &&
  python3 oracle/placement/check_trigger.py "$work/frames"
```

The first check fires `show` after advance 1, removes it, then names a
missing trigger. Both browser backends must distinguish a rendered fade, a
transparent frame and a failed delivery. A failed delivery cannot be cached
as a blank reference.

The second check reads the fourth byte of each Metal pixel as alpha, using
the layout of `writeBmp` in `spike3/index.metal.kz`. It compares visible
colors over black and white at every tick with zero tolerance. Advancing
the state machine consumes the trigger at tick 2. The first visible step
at tick 3 has alpha 34. A second Metal run fires one tick late. Its first
difference should cover the 100 × 100 panel at tick 3. At tick 4 the two
runs have identical straight RGB but different opacity. Selecting a saved
frame isolates the evidence. Reproducing the state requires replay from
the beginning.

## Check text opacity, trim and spacing

Run from the repository root with the browser oracle installed. Each browser
renders a fresh frame. The Metal capture must come from the same fixture.

```sh
work=$(mktemp -d)
export SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/text_effect_opacity_buckets.riv"
export SPIKE3_AB=Main SPIKE3_FB_W=400 SPIKE3_FB_H=200 SPIKE3_NOVMC=1
export SPIKE3_FRAME_DIR="$work" SPIKE3_FRAME_COUNT=1 SPIKE3_FRAME_DT=0.0333333
export SPIKE3_READBACK=frame SPIKE3_OUT_BMP="$work/out.bmp"
koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames" &&
  "$work/frames" &&
  python3 oracle/placement/check_text.py "$work/spike3-frame-0.bmp"
```

All three renders have an opaque white background. Measure the darkest
ink in each separated glyph. The lower line must give four 128s followed
by four 255s. The upper line has a trim effect, so every surviving letter
must use the maximum opacity. The seventh letter is a partial repeat
of the fifth. Its ink mass relative to the fifth measured 0.56 in both
browsers and Metal. Check a broad interval to distinguish a partial letter
from a complete or missing one. The check compares each glyph’s horizontal bounds against
each browser. The unkerned build first diverged on the third letter.
Keep the full frame comparison alongside this check. Raster coverage
can differ inside matching bounds.

Run `zig test rive/ttf.zig` from the repository root to check the advances
of three embedded faces against HarfBuzz samples. The parser reads the
default Latin GPOS kern feature for printable ASCII, including extension
lookups and explicit and class-based pairs. Legacy kern tables, variation
deltas, substitutions and general text shaping remain outside this check.
The new opacity path handles one static printable ASCII run, one plain
solid fill and a single percentage range without falloff. Files with
keyframes or bindings keep their existing rendering path.

### Compare live text operations before rasterization

Run the live Koru probe twice on the same loaded scene to exercise the
geometry cache. Build the C++ reference recorder and run the check from
the repository root with the sibling Koru compiler on PATH.

```sh
work=$(mktemp -d)
bash oracle/build-dump.sh "$work/ref" &&
  python3 oracle/placement/check_text_ops.py "$work/ref"
```

On this fixture the recorder selects Main by ordinal 0. The live probe
uses its object index 3. Both produce the white background, the opaque
and half-opacity parts of the lower row, then the trimmed upper row.
Compare every path verb in order, the fill colors, winding mode, translations
and each coordinate within a quarter pixel. The probe requests
`RIVE_RECORD_FULL_POINTS=1` so the recorder includes each final endpoint.
Archived captures omit that endpoint. The largest observed difference
was 0.2004 pixels at the trim cut. Use the browser check above for pixels.

The original live path merged both lower draws and left the upper row
untrimmed. Its first mismatch was draw 1, verb 0, displaced by 72.723
pixels. The supported case is a static, single-run solid fill with either
a trim or one printable ASCII opacity range. Animated ranges and more
complex modifier stacks remain outside this comparison.

### Replay the trim handlers across phases

Run from the repository root with a built Koru compiler on PATH.

```sh
work=$(mktemp -d)
koruc build oracle/placement/trim_phase.kz -o "$work/trim-phase" &&
  "$work/trim-phase"
```

The transform calls the retained `bake` handler and embeds the ordered
paths. The executable calls the retained `trim` handler on the same 22
requests. A line from (0, 4) to (8, 4) trimmed to its middle half must
run from (2, 4) to (6, 4). A fill closes that segment. A stroke leaves it
open. Equal start and end fractions must produce no path in either mode.
Two synchronized overshoot cases start with an empty tail. The wrapped
head must still run from (0, 4) to (2, 4), even with no previous point.

Both handlers share the curve algorithm. Comparing them alone missed a
synchronized fill that emitted a close with no contour. The independent
line expectation catches that shared error. For a one-sided control, force
only the runtime handler to use stroke semantics in a scratch copy.

### Compare trim frames with Canvas and WebGL

Use the browser setup for backend_consensus.py and Python with numpy and
Pillow. Run from the repo root with a fresh output directory per asset.

```sh
check_trim_frames() (
  set -e
  work=$(mktemp -d)
  export SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/$1.riv"
  export SPIKE3_AB="$2" SPIKE3_FB_W="$3" SPIKE3_FB_H="$4" SPIKE3_NOVMC=1
  export SPIKE3_FRAME_DIR="$work" SPIKE3_FRAME_COUNT="$5" SPIKE3_FRAME_DT=0.0333333
  export SPIKE3_READBACK=frame SPIKE3_OUT_BMP="$work/out.bmp"
  koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames"
  "$work/frames"
  python3 oracle/placement/check_trim.py "$1" "$work"
)
check_trim_frames fill_trim_path main 1000 500 31
check_trim_frames trim_path_linear 'New Artboard' 384 330 1
check_trim_frames trim_path artboard-1 500 500 1
check_trim_frames trim work 1920 1080 1
```

Frame zero follows the first advance. The fill check samples ten ticks,
including seam crossings at 7, 13, 22 and 28. It checks the rendered RGB
result. A nearly zero-length segment can change the recorded command count
without changing coverage. The two stroke examples exercise multiple
contours and curved cuts. The last asset has an empty range and must stay
white. The limits count pixels whose largest channel difference exceeds
16 against each browser separately. Browser disagreement is printed for
context and never widens a limit.

### Isolate stroke cap and join settings

Run `python3 oracle/placement/check_strokes.py` with the same browser and
Metal setup. It builds three versions of the same trimmed path in temporary
directories. The authored version has miter joins and butt caps. Two copies
set properties 49 and 48 to round/round and bevel/square.

For each pair, mark where the white stroke gained or lost pixels. Check
that Metal reproduces at least 80% of the changes both browsers agree on,
in the same direction. Limit changes outside both browser masks as well.
The previous renderer treated every vertex as round. That produces zero
changes across the three Metal frames and fails the first pair.

### Replay animated fills against the C++ recorder

```sh
work=$(mktemp -d)
bash oracle/build-dump.sh "$work/dump" &&
  python3 oracle/placement/check_trim_ops.py "$work/dump"
```

Two live replays of `fill_trim_path` must agree over all 60 frames.
Compare the three nonempty fills with the C++ recorder after each advance.
Check the transform, fill, ordered verbs and every control point within
0.1 px. C++ also records a trailing empty fill which opsdump omits.

The recorder and live dump have different coordinate precision. On ticks
7, 13, 22 and 28 the synchronized fill can split a segment at a vertex.
The checker reports raw verb differences there and rejects them elsewhere.
For the geometry comparison, omit a line or cubic only if every coordinate
of every control and endpoint lies within 0.001 px of the previous point
in the recorded data. Freezing trim values at the authored defaults fails
the first frame. The browser check above covers the same four seam ticks.

### Check solid paint alpha

The child artboard in `clipping_and_draw_order.riv` draws a single orange
ellipse over transparency. Its interior alpha must be 128. Straight RGB
alone makes the opaque and half-transparent versions look almost identical.
Use the same browser setup as the trim checks. The checker reads byte four
of the Metal BMP and compares the full RGBA frame with Canvas and WebGL.

```sh
(
  set -e
  work=$(mktemp -d)
  export SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/clipping_and_draw_order.riv"
  export SPIKE3_AB=child SPIKE3_FB_W=786 SPIKE3_FB_H=786 SPIKE3_NOVMC=1
  export SPIKE3_FRAME_DIR="$work" SPIKE3_FRAME_COUNT=1 SPIKE3_FRAME_DT=0.0333333
  export SPIKE3_READBACK=frame SPIKE3_OUT_BMP="$work/out.bmp"
  koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames"
  "$work/frames"
  python3 oracle/placement/check_solid.py "$work/spike3-frame-0.bmp"
)
```

For an overlap check, repeat the build above with `juice.riv`,
`SPIKE3_AB='New Artboard'` and width and height 1080. Pass `--juice`
to `check_solid.py`. The check disables each of the two matching fills
and then both in temporary assets for Canvas and WebGL. Around (584, 398)
the backdrop (46, 210, 182) changes to (80, 218, 197) with either fill
and (108, 224, 209) with both. The original Metal frame must match the
two-layer patch. This does not check the rest of the pose or straw.

### Check initial path placement

Run these from the Rive root with the browser setup above, Pillow, and a
sibling `koru-testing` checkout. Pass `--testing /path/to/koru-testing`
to the checker to use another location. It compares visible differences
over black and white using the testing library's frame comparator.

```sh
check_initial_pose() (
  set -e
  work=$(mktemp -d)
  export SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/$1.riv"
  export SPIKE3_AB="${4:-New Artboard}" SPIKE3_FB_W="$2" SPIKE3_FB_H="$3" SPIKE3_NOVMC=1
  export SPIKE3_FRAME_DIR="$work" SPIKE3_FRAME_COUNT=1 SPIKE3_FRAME_DT=0.0333333
  export SPIKE3_READBACK=frame SPIKE3_OUT_BMP="$work/out.bmp"
  koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames"
  "$work/frames"
  python3 oracle/placement/check_pose.py "${5:-$1}" "$work/spike3-frame-0.bmp"
)
check_initial_pose fix_rectangle 493 474
check_initial_pose juice 1080 1080
check_initial_pose off_road_car 1000 1000
check_initial_pose animated_clipping 500 500 main-nodes clip_anim_nodes
check_initial_pose clip_tests 500 500 Hidden-Path-Visible-Path clip
```

The rectangle checks static child placement. The straw on the glass
checks placement after rebuilding animated vertices. The glass and car
also have unplayed tracks whose first keys differ from the default node
transform. These bounds cover the first advance only. The car still has
visible differences around the wheels. The navy window at (491, 400)
must remain visible even though it also acts as a clipping source.
The animated clipping control has two sources with hidden fills. Their
geometry must still clip the scene without adding visible paint.
The last control mixes a visible contour and a hidden contour. Only the
visible contour contributes to the mask. The car has two visible window
contours in one mask. Dropping the second removes the reflection at
(492, 381) while leaving the navy fill at (491, 400) intact.

The car antenna must pass through (229, 308). The C++ recording places
the deformed endpoint near (-31.5063, -177.3359) in local coordinates.
The Metal compiler applies the authored bone transforms for points paths
without a state machine. This check covers the initial pose only.

Run the packed bone weights through both Koru phases from the repo root.
The test checks four cases against expected matrices as well as comparing
the runtime and compiler results with each other.

```sh
work=$(mktemp -d)
koruc build oracle/placement/skin_phase.kz -o "$work/skin-phase" &&
  "$work/skin-phase"
```

### Check parent and child paint order

Run `python3 oracle/placement/check_order.py` with the same browser and
Metal setup. It builds a 96 by 64 artboard in a temporary directory.
The orange child extends to the right of its teal parent. The parent
must cover the 16 by 40 overlap. The check compares all 3,200 painted
pixels with the expected colors in each renderer. Reversing the order
changes 640 pixels. On the car, the same mistake exposes orange at
(593, 617) under the front bumper.

### Compare a static rig across three participants

Run from the Rive root with a sibling `koru-testing` checkout. The scene
compiler writes `spike3.svg` in its working directory. Use a clean worktree
if that file contains a capture you want to keep.

```sh
(
  set -e
  work=$(mktemp -d)
  export SPIKE3_RIV="$PWD/rive-cpp/tests/unit_tests/assets/complex_ik_dependency.riv"
  export SPIKE3_AB="New Artboard" SPIKE3_FB_W=500 SPIKE3_FB_H=500 SPIKE3_NOVMC=1
  export SPIKE3_FRAME_DIR="$work" SPIKE3_FRAME_COUNT=1 SPIKE3_FRAME_DT=0.0333333
  export SPIKE3_READBACK=frame SPIKE3_OUT_BMP="$work/out.bmp"
  koruc build bench-frames.kz --build=metal -O ReleaseFast -o "$work/frames"
  "$work/frames"
  koruc build oracle/placement/rig.k -o "$work/rig"
  "$work/rig" >"$work/ops" 2>&1
  python3 oracle/placement/check_rig.py spike3.svg "$work/ops"
)
```

The compiler calls the live inverse kinematics solver for a static rig.
The independent C++ recording has the same pose at rest and on all 30
frames. Compare the transform and each local vertex at the precision
printed by the live operation dump. The C++ and compiled coordinates also
have to agree within 0.0002. The SVG must retain the 500 by 500 viewport,
opaque background and two-draw structure. The old compiled path disagrees at
vertex 0, with (-55.0, -144.7) instead of (26.7, -149.5). This check
covers geometry before rasterization. It does not exercise animated rigs.

### Compare the same alpha across six participants

Use the Metal BMP from the isolated child ellipse above and a sibling
`koru-testing` checkout at the revision with named experiments. This
requires the C, Zig and Lean toolchains from its coverage example.
Run from the Rive root with the frame path from the earlier build.

```sh
python3 oracle/placement/check_alpha.py /path/to/spike3-frame-0.bmp
```

The program checks the fixture's paint, builds the three arithmetic
implementations and captures both browsers. It compares the source-over
result for one layer on transparent black with the alpha at (300, 300)
in Metal, Canvas and WebGL. A historical Metal build forced 128 to 255.
The JSON mismatch reports each participant's value, the artboard, tick
and sample coordinates. A match concerns that observation only. Run
`check_solid.py` as well to compare the full RGBA frame.

### Compound clip winding

Run `python3 oracle/placement/check_winding.py` with the same setup.
Two nested rectangles wind in the same direction. Only property 93 on
the ClippingShape changes. Nonzero fills both rectangles and even-odd
cuts a 32 by 24 hole. Each renderer must match the expected RGB values
at all 6,144 pixels for each rule. Ignoring the rule changes 768 pixels.
This checks static clips and leaves feather masks and clockwise fills
outside the comparison.

The group case points the clip at a Node containing two Shapes. One
Shape sits under a second translated Node. The mask must preserve both
24 by 32 rectangles with the gap between them. Skipping the group
fills 4,608 extra pixels. This fixture uses static transforms and plain
paths. It does not exercise animation, collapse or path effects.
