# oracle/ — measurement instruments

## Visual comparison

From the repository root, run `./compare` to open the saved gallery.
Use `./compare --list clip` to find a case, then `./compare follow_path`
to render a fresh pair at its manifest tick and open the result. Multiple
names work together, for example `./compare rocket lock_icon_demo`.
Use `--no-open` for terminal output and an HTML path only.

Fresh runs use Chrome, Node/npm, uv, and the local Metal toolchain.
The first run installs pinned Rive browser packages under `oracle/comparison`.
Set `KORUC` to override the sibling Koru checkout's compiler. The temporary
build leaves the shared cache alone. Reports stay in `oracle/live/`.

### All manifest frames

Run `uv run --script oracle/manifest_frames.py` to compile and play every
case in `scoreboard_manifest.json`. It needs the browser packages in
`oracle/comparison` and the Metal toolchain. Use `--jobs 1` to reduce
parallel builds. Pass gate names to run a subset.

The [results](live/manifest-frames/results.json) accumulate as captures
finish. Each gate has its own folder with three PNGs and a receipt.
The sweep reuses a completed comparison only if its spec, fixture,
compiler, renderer, checks and images still match. It checks the native
clock and plays every tick up to the selected frame. For example,
`ik_anim_test` needs ten advances. One large advance spends the whole
interval entering the state and leaves the flags off screen.

The comparison uses premultiplied RGBA. `both_against_metal` counts pixels
where each browser differs from Metal by more than 16 in some channel
and the browsers agree within 16. `exact` checks every channel at zero
tolerance. Flat controls, unavailable references, native failures and
expected import rejections remain distinct. This measures one pose per
case. Use the playback and input checks for behavior over time. The
sweep leaves scoreboard credit unchanged.

### Unsigned keyframes and additive blending

Run `python oracle/placement/check_additive.py` with Pillow and NumPy
to compare [32 frames](live/additive.html) of the unbound manifest scene.
KeyFrameUint stores its value in property 631 and omits zero. The
[registry](../rive-cpp/include/rive/generated/core_registry.hpp) permits
interpolation for color channels and additive amounts. The
[upstream tests](../rive-cpp/tests/unit_tests/runtime/keyframe_uint_interpolation_test.cpp)
require nearest-integer rounding and discrete holds for other uints.

The [blend contract](../rive-cpp/include/rive/shapes/paint/blend_mode.hpp)
explains the browser split. Canvas uses source-over at zero and full
additive at every positive amount. WebGL2 scales the blend. The native
check follows WebGL2 and reports the Canvas gap separately. Canvas still
supplies the scoreboard motion term. The state machine also has a
view-model-driven amount on another shape. That binding needs its own
test and receives no credit from the unbound check.

### Browser loads and transparent frames

The default pair is Canvas and WebGL 2.37.0. The manifest pins
`browser_version` to 2.57.0 for color pass-through, additive blending,
hidden hit targets, `data_global_repro`, `luau_shader_signed`,
`script_advance_test` and the scripted layout interpolator. Both players
must match the requested version. The last fixture has no state machine.
Both players report a missing script generator for `curve`, which keeps
it outside verified coverage. The legacy hit-test fixture also lacks a
working browser script generator on both versions. Its original test
checks pointer routing, which a static frame cannot establish.

A load or script initialization failure exits with code 5. A valid
transparent frame exits with code 3 and includes its input log. The
scoreboard checks each new file in a private directory before publishing
it. Run `python oracle/test_scoreboard_capture.py` with Pillow and NumPy
to check stale PNGs and missing inputs on both static and motion probes.

The [upstream import test](../rive-cpp/tests/unit_tests/runtime/file_test.cpp)
expects `solar-system.riv` to be malformed. Its Sun shape has drawable
blend mode 5. The wire inventory can inspect it. The scene compiler must
reject it before rendering. The scoreboard reports an expected rejection
only for that diagnostic and awards no pixel credit. Run
`zig test rive/rive_core.zig` from the repository root to check the
malformed file, the same graph with source-over, and additive mode 12.

### Script architecture check

Run these commands from the repository root to rebuild the two scripted
path scenes and require current evidence in the [feature audit](live/feature-audit.html#paths).

```sh
./compare --check-paths --no-open
./oracle/feature_audit.py --check-paths
```

The comparison verifies the generated render call, the compile-time handler
type and the destination of each effect inside the Koru flow. It checks
the standalone binary for precompiled Metal libraries and for accidental
inclusion of Luau v6 or v7 payload prefixes. A separate first-frame recorder
lists which effects ran. The browser comparison covers 20 ticks per fixture.

The receipt in `live/script-paths.features.json` identifies the binary and
generated source, the compiler, renderer, fixtures, checks and HTML gallery.
The audit rejects stale evidence and ambiguous artboard placements. It shows
Zig emission separately for every other script. To use a local copy of
Ball Agent for inventory, append `--ball path/to/ball-agent.riv` to the
audit command. The wave and GPU checks have their own evidence.

### Scripted child artboards

```sh
./compare --check-children --no-open
./oracle/feature_audit.py --check-paths --check-children
```

The compiler lowers a statically resolved child into one Koru flow using
the regular shape and paint verbs. The script owns the instance clocks
and snapshots each draw's transform and time. The placement effect passes
the scene explicitly. Both fade groups use the same compiled child.
For animated children this route covers a single child template with an
unconditional entry into one looping animation. The same placement effect
also carries an immutable descriptor for a static child selected through a
view model. The two cases have separate checks.

The [comparison](live/script-children.html) follows 40 ticks at 30 Hz,
including entry and the loop boundary. It checks the generated calls,
every placement and its local time, the four visible or hidden mounts,
and both rings' opacity. A separate recorder consumes the emitted
placement effect with 100 ms and 16 ms advances after initialization.
It checks frame identity, transform, local time and restoration of the
enclosing opacity and clock.
The first browser tick has zero elapsed time. The recorder checks both
an explicit zero first step and the native frame driver's positive
first step. Each starts the script at zero and passes through the next
advance in full. The child then enters its animation at time zero.
Freezing the child's timeline leaves the placement trace
unchanged and fails the origin image check at tick three.

The upstream `script_artboards_opacity.sriv` records one modulation per
group, changing by 0.032 per 16 ms. Canvas matches that fade. WebGL
darkens intermediate colors, so the gate checks Canvas and separately
limits differences where both browsers agree. The full WebGL comparison
remains in the gallery and receipt.

#### Local artboard selection

The child check builds `data_bind_artboard_input.riv` twice. Without binding,
the authored property 876 selects `child1`. With binding, the context path
leads to a ViewModelInstanceArtboard whose property 846 selects `child2`.
The check switches between the local children four times and compares the
selected IDs, rectangle bounds and every pixel on all 40 ticks per build.

For example, `RIVE_INPUTS="vm:artboardProperty:child1@2"` schedules a write
after tick two. A bound scene also exposes
`try s.setLocalArtboard("artboardProperty", "child1")`. Both use the same
generated setter. The recorder exercises two live scenes, checks that only
the intended scene changes and verifies that unknown names return
`error.Unsupported` while preserving the previous selection.

This specialization requires a direct root property, one view model
instance and named local candidates with a single solid background, zero
origin and no animated content. The script can instantiate a fresh child
in each draw without allocating a persistent instance. External files,
selection among different drawing operations, mixed script paths and
children, and general child state machines remain outside these checks.

#### Distinguishing saved and fresh view models

The selection check uses saved instance zero. A fresh instance can have
different defaults. In `script_affects_has_changed.riv`, the saved value
of `toLeft` is true. A fresh instance starts false. In Canvas and WebGL
2.37.0, after the initial blank tick, the saved instance shows the child
at x=0 and a fresh instance shows it at x=300. Writing true after tick
34 moves only the fresh instance on tick 35. Writing false after tick 37
puts both at x=300.

The child check requires pixel identity for both builds. The
[upstream test](../rive-cpp/tests/unit_tests/runtime/scripting/scripting_artboard_test.cpp#L425)
creates a fresh instance, advances 100 ms and then one second, writes
true and advances twice by 100 ms. It requires `didChange()` to report
true, false, true, false with a draw after each advance. Matching the
positions alone would miss an idle script that keeps requesting frames.

Use `vm_inst="fresh"` or `vm_inst=0` in a comparison spec. The compiler
resolves the direct Boolean binding at build time. At runtime,
`try s.setBoolean("toLeft", true)` uses the same setter as the schedule.
The [recorder](comparison/script_invalidation.zig) uses
`s.advanceElapsed(dt)` to supply a real first interval. The playback driver
still starts scripts at zero. It checks script paint dirt before and after
consuming the placement effect, verifies the child position and reads
the script clock to detect extra callbacks. A repeated value must leave
the clock stopped. A pending repaint survives another advance until draw.
This covers the script's contribution to invalidation. Other artboard
changes can require drawing independently.

### Feature audit

Run from the repository root with Zig 0.15.2 and uv. The second command
uses a Metal device and Swift on macOS. Omit `--check-metal` for inventory
without shader compilation.

```sh
./compare --check-wave --no-open
./oracle/feature_audit.py --check --check-metal
open oracle/live/feature-audit.html
```

The inventory alone needs only `./oracle/feature_audit.py`. Supply
`--ball path/to/ball-agent.riv` to avoid the download. Both paths verify
revision 55233. The report covers the upstream unit assets, ladder,
fixtures, root Rive files and Ball Agent. The adjacent JSON includes
file hashes, serialized artboard groups, object counts, direct manifest
matches, script inputs, Luau 6/7 string hints and RSTB v4 variant hashes.
The [script compiler section](live/feature-audit.html#compiler) groups
drawable and layout placements by their first compiler error or successful
Zig emission. The probe uses the embedded payload for each placement,
including nested boards. It never executes the result or invokes a shader
compiler. The JSON records this result in each script's `emission` field.
Duplicate artboard names resolve to the first match, as in spike3.
File-level assets and nested use cannot be attributed to direct gates by
this grouping. Unknown types retain their numeric keys.

The review labels in `feature_audit.py` are manual. A renderer path can
be partial. Ball Agent and luau_shader_signed have instrumented draw checks.
`--check` requires decoding, manifest resolution and a current ten-tick
wave and feather receipt, including the no-blur control. Shader gaps,
unresolved asset references and absent embedded content stay visible
even when this check passes. The audit does not run the full scoreboard.

`--check-metal` compiles only the three pinned Ball Agent sources with
Metal and checks their vertex and fragment functions. No shader is drawn.
Use `--check-spirv` with SPIRV-Tools to validate each embedded target 5
module against Vulkan 1.0, 1.2 and 1.3. This runs without a Vulkan device.

### Scripted GPU passes

```sh
./oracle/feature_audit.py --check-gpu
open oracle/live/gpu/index.html
```

Requires the Metal build toolchain, Chrome with WebGPU, Node/npm and
`spirv-val`. The check includes SPIR-V validation. Combine with `--check`
after refreshing the ordinary wave comparison for both regression checks.

For just the separate shader check, run `./oracle/feature_audit.py --check-split`
and open `oracle/live/feature-audit.html#split`. This check needs no SPIR-V
tools. Both modes include the ordinary inventory and accept `--ball`.

The scene compiler admits GPU scripts only when `SPIKE3_SCRIPT_GPU` is
the lowercase SHA-256 of a trusted file. Obtain the expected digest from
a reviewed copy. The digest authorizes native shader compilation and
covers the entire file, including bytecode and inputs. It provides no
signature verification. The original value `1` remains a shorthand for
Ball Agent revision 55233. Unset leaves the standard Canvas/WebGL2 and
KOICE builds unchanged. For the reviewed upstream fixture run

```sh
SPIKE3_RIV=rive-cpp/tests/unit_tests/assets/luau_shader_signed.riv \
SPIKE3_SCRIPT_GPU=f651515fc75ba7296b680e8f234a6cf7812c72dcf191d9b11ef304e88d57852d \
SPIKE3_AB=Artboard SPIKE3_FB_W=500 SPIKE3_FB_H=500 \
../koru/zig-out/bin/koruc build bench-frames.kz --build=metal -O ReleaseFast -o /tmp/split-stage
```

`rive/script_compiler.zig` reads a subset of embedded Luau v6 and v7 during scene generation.
It emits Zig functions, lexical branches, loops and direct calls for root
ScriptedLayout and ScriptedDrawable nodes. Calls must resolve to
known builtins, immutable captures or functions assigned once in straight-line
module initialization. The compiler rejects global writes in callbacks and rebinding.
Root drawables that call `drawPath` can render without a shader grant.
GPU calls still require the trusted file hash. Default builds report and skip
unsupported drawables. Layout and explicitly enabled GPU script compilation
errors stop the build. The compiler reads up to three import components and skips validated
line and debug records. A decoded name such as `Data.ProbeChipVM.new` still
requires a native implementation. The generated scene retains tagged data,
tables, geometry and upload storage in `rive/vector_script.zig`.

Run `./compare --check-paths` to compare `script_paths_test.riv` on Canvas,
WebGL and Koru Metal for 20 ticks at 30 Hz. The report is saved to
`oracle/live/script-paths.html`. Each tick requires ten scripted draws,
including the empty radial path in Rive's `script_paths.sriv` recording.
The check allows up to 1,000 differing pixels per pair and 500 pixels where
both browsers agree but differ from Metal, using a channel tolerance of 16.
Each player must change at least 5,000 pixels between consecutive ticks.
These limits are specific to this 500 × 500 fixture. The browser schedule
differs from the upstream recording's 16 ms steps.

For each scene the check also inspects the generated `scriptDraw` flow for
direct calls to the drawing verbs. It runs a second consumer of
`scriptOps` from `comparison/script_ops.zig`. The recorder skips rasterization
and checks first-frame path order, paint attributes, frame propagation and
transform scopes against expectations derived from the upstream recordings.
A frame ID of 71 and half opacity exercise parameter passing. This checks
the compiled scene path in `spike3`, separate from retained `kr/rive:ops`.

The same command runs `script_paths_opacity_test.riv` for 20 ticks with
twelve scripted paints per frame. Canvas and WebGL 2.37.0 disagree during
the fade. Check the red fill against the single opacity modulation in
`script_path_opacity.sriv` and report both browser results. Both browsers
show hard edges on the lower rectangle. The recording gives paint 12 a
feather of 15 and leaves the next paint sharp. Compare the default Metal
result with the no-blur control to isolate that difference. The test limits
differences from Canvas to 3,600 pixels with feather and 750 without it.

The compiler audit groups emitted modules by native calls. A module that
only calls a child artboard can emit Zig while still lacking scene replay.
On unsupported instructions, `f` identifies the Luau prototype and `pc`
counts 32-bit words from the start of that prototype.

The compiler requires `draw` and emits only the lifecycle callbacks present
in the file. Initial bindings precede `init`. Keyed number and color inputs
are sampled after animation advancement. An authored value change wakes
the script and schedules one `update` before drawing. A false return from
`advance` pauses that callback until an update or pointer press wakes it.
Shader Uniforms exercises the update-only path with a keyed number.

Metal builds require Apple's Metal toolchain. Set `RIVE_METALC` to the
compiler path to override discovery. Fixed shaders in `rive/metal/` and
trusted scripted MSL become embedded metallibs. Device pipeline creation
still happens at runtime. The standalone GPU checks inspect the generated
callbacks and executable for embedded payloads and source compilation
before rendering. This check covers Rive, excluding external host windows.

GPU callbacks allocate temporary descriptor tables and staging
buffers in resettable storage. Storing these in persistent script state
is unsupported and rejected. Allocate persistent GPU resources in init.

`rive/script_gpu.zig` reads RSTB v4 entries and selects the requested logical
name or the first entry of each stage. The Metal realization resolves the
physical symbols in the corresponding libraries. Each script owns its
cached pipeline and canvas until scene teardown. The current subset covers
one RGBA8 pass with a triangle, instanced quads or a textured strip,
an optional uniform buffer at slot zero, optional additive blending and
one srcOver image with optional scale. An unused Metal variant with no
entries can be skipped if its name is absent from all script payloads.

Shader Texture supplies one frame-origin child artboard. The compiler
emits its shape and text verbs between sourceBegin and sourceEnd. The
child clock advances through the script's instance call. Metal renders
the child into a transparent target of the same dimensions and samples
it with linear filtering and edge clamping. The strip has four vertices
with float2 position and UV. The source view and sampler occupy logical
slots 1 and 2. This path does not cover multiple sources, clipped or
nested scripted scenes, arbitrary bindings or full pointer routing.

The split-stage fixture provides separate vertex and fragment modules. It
sizes its canvas at creation and updates its tint on advance. Chrome
computes the tint independently at ticks 1, 13 and 25. The check compares
all raw RGBA pixels, verifies the uniform values, checks the image bounds
and samples the composited interior separately from fractional edges.
At each corner the smaller edge coverage determines how the clamped
corner texel blends over the gray background. The check uses the isolated
browser pass for this calculation. The WebGL2 scene starts with a gray
frame while Koru draws the current image immediately.

#### Ball Agent

The test sends an inside and an outside press at time zero, checks burst
onset at tick 9 and compares composited frames over 30 ticks. At tick 13
Chrome replays the original WGSL against the same uniforms and instance
data as Metal. Coverage and error checks use premultiplied RGBA, including
alpha. This isolates pipeline correctness. The browser replay shares
Koru's input bytes and supplies no independent verdict on Luau evaluation
or full-scene composition. The report links a scrubber and the isolated
passes over black. The default browser configuration omits these GPU effects.

#### Independent GPU Canvas challenge

```sh
./oracle/challenge_gpu.py
open oracle/live/gpu-challenge/index.html
```

The opt-in challenge downloads pinned Ball Agent and three examples from
[Rive's WGSL guide](https://rive.app/docs/scripting/wgsl-shaders).
It runs the same file in Chrome at tick 13 with WebGL2 2.57.0
[GPU Canvas](https://rive.app/docs/runtimes/web/gpu-canvas) off and on,
then builds the Metal scene. No Koru uniforms or draws feed the browser.
The browser harness enables this path with `RIVE_GPU_CANVAS=1` on WebGL2.
Keep this unset for the ordinary comparisons.

The check requires a visible browser effect, a traced Metal GPU draw and
lower mean absolute error against GPU on than off where the switch changes
pixels. It also reports full-frame outliers against GPU on. Additional
tutorial checks compare premultiplied RGBA at ticks 1, 13 and 25.

- WGSL Shader and Shader Uniforms require full-frame MAE at most 0.5/255
  and a maximum channel difference of 1/255 in premultiplied RGBa,
  including alpha. The report also lists the peak straight RGB difference
  before premultiplication, excluding alpha. This second peak is diagnostic. Both the
  image and its background cover half of rows 62 and 437. Independent
  source-over coverage gives alpha 192 there. Reusing the same MSAA
  samples for both draws gave 128 and still passed the mean check.
  Metal evaluates pixel overlap for fractional axis-aligned script
  canvases. The uniform check also tracks the center blue channel.
- Shader Texture reports a first-frame difference. Chrome starts black
  while Metal shows the badge immediately. Ticks 2, 13 and 25 require
  full-frame MAE at most 4/255 and visible white lettering. Ticks 13
  and 25 must beat a second run with rotation held at zero while the
  shader keeps running.

The texture challenge also runs the same pinned WebGL2 player with Chrome's
ANGLE Metal backend. It requires an actual Metal renderer and checks the
source bound to texture unit zero during the 175×175 strip draw. On 2.57.0
the first draw samples an empty texture and subsequent draws sample content.
SwiftShader and ANGLE Metal visibly disagree on the Perlin warp.

For ticks 2, 13 and 25 the report compares three images with ANGLE Metal.
The first is Koru's normal output. The second is the entire previous
frame. The third keeps the shader clock current and holds only the badge
at its preceding angle. This control uses the fixture's sole keyed track,
one turn over 150 frames at speed 0.2. Normal output must have full-frame
MAE at most 0.65/255. The pose control must beat both alternatives and
stay within 0.2/255. If a player update changes timing, review the controls
before updating these expectations. The normal renderer draws the source
before its consumer, consistent with the [upstream ordering test](../rive-cpp/tests/unit_tests/renderer/canvas_schedule_test.cpp#L537).

To trace just Shader Texture offline, supply the pinned tutorial file,
a local player directory containing the 2.57.0 packages and Playwright
under node_modules, and the compiled 500×500 Main scene executable.
The existing local challenge images and results are required.

```sh
uv run --offline --with numpy --with pillow python oracle/texture_timing.py "$RIV" "$PLAYERS" "$EXE"
```

The trace compares callback-only capture with two zero-time redraws at
ticks 1, 2, 13 and 25. It reads texture unit zero at the strip draw and
again after the callback, records the shader uniforms, then compares the
current frame with the previous frame, previous angle alone and previous
shader time alone over ticks 2–25. The controls override the single
rotation track in the test process only. See `live/gpu-challenge/texture-trace/`
for traces and `controls.json`. The [upstream replayer](../rive-cpp/renderer/include/rive/renderer/cmd/deferred_replayer.hpp#L443)
specifies dependency order. The checkout does not establish which
implementation shipped in the pinned browser player.

### Headless Vulkan replay

`--check-gpu` exports the isolated tick 13 commands, SPIR-V, uniform and
instance bytes and the Chrome RGBA reference in `oracle/live/gpu/replay/`.
Use a local Vulkan SDK (headers and loader, set `VULKAN_SDK` for a custom
prefix), Zig 0.15.2, uv and a Vulkan driver. From the repository root run

```sh
./oracle/check_vulkan.py
```

Use `--bundle PATH` to replay a copied directory on a different machine.
Repeat `--icd DRIVER.json` to compare drivers. This uses the first physical
device exposed by each selection. The probe verifies the three SPIR-V
hashes and replays the same `script_gpu.Draw` contract with one offscreen
RGBA8 pass. It skips the image transform, scene composition and presentation.
A pixel mismatch exits nonzero after writing `oracle/live/gpu/vulkan.html`
and `vulkan.json`. The Chrome comparison uses the same thresholds as Metal.

On the development Mac, MoltenVK on M2 Pro passed all three. Mesa llvmpipe
passed the two instanced passes and diverged on aura. An isolated diagnostic
reassembled the original SPIR-V as a control, then changed just the hash
from `fract(sin(dot(p, …)) * 43758.547)` to `fract(dot(p, (0.3125, 0.1875)))`.
The peak cross-driver error fell from 202 to 1. The scored path retains
the original module. The specific floating-point operation responsible
is unresolved. No Linux runtime results have been collected.

### Ball Agent feathering and scripted wave

Run `./compare --check-wave` (also available as `--check-feather`) to check the wave, rim and highlight in
[Ball Agent by alelondz.motion](https://rive.app/marketplace/29102-55233-ball-agent/).
This optional check downloads revision 55233 with curl, verifies its SHA-256
and installs Canvas and WebGL2 2.57.0 in a temporary directory with npm.
The standard 2.37.0 players cannot load this revision's script bytecode.
The regular suite keeps its original versions.

Open `oracle/live/ball-agent-feather.html` to scrub ten 800 × 450 ticks.
**Koru without blur** uses the same binary, animation and browser frames.
The four crops in `comparison/feather.py` cover the outer halo, upper rim,
lower rim and specular highlight. On every tick against each browser,
take the largest absolute premultiplied RGBA channel difference per pixel.
Each crop must have mean error at most 2/255, 95th percentile at most
4/255 and less than half the mean error of the hard-edge control.
The outer crop catches a blur clipped to the original stroke. The gallery
retains differences across the whole image, including the scripted wave
and effects outside this check.

The wave check compares the pink and blue sections separately and samples
outside both ends of the circular clip. A vertical second difference in RGB
isolates the strokes from the slowly changing background. Each Koru tick
must correlate at least 0.92 with the same tick from each player and beat
every other tick by at least 0.03. These thresholds apply to this ten-tick
window. The separate color checks catch excess opacity at overlapping
stroke joins even when the motion matches.

The wave uses static parent dimensions, authored number and color inputs,
immutable captures and linear-gradient cubic strokes with round caps and
joins. Each instance has a 4 MiB arena and a two-million-iteration loop
budget per callback. Use trusted assets. The frontend does not authenticate
Rive signatures. GPU shader nodes, pointer callbacks and external signals
remain outside this check. Run `zig test rive/script_compiler.zig` for the
compiler, storage and drawing tests.

### Transparent Ball Agent

Run `./compare --check-alpha` to build and open the four-second viewer.
Use `--no-open` for unattended checks. The report lives at
`oracle/live/ball-agent-alpha.html` with an adjacent directory of RGBA PNGs.
Choose a renderer, expand a tile, or save the current transparent frame.
The wallpaper is a local stock image. The KOICE tile is a mockup and uses
the same recorded frames. No microphone or live desktop capture is involved.

At scene generation, `SPIKE3_TRANSPARENT=1` (or `transparent: true` at the
`load-scene` site) skips the root artboard's own background paints. The
scoreboard spec exposes this as `transparent=True`. Explicit background
shapes, nested artboard paints and the rest of the drawable tree stay intact.
Metal clears to transparent black and blends premultiplied color. The PNG
readback uses straight alpha.

The check uses the pinned M2 asset and players. Koru loads the original
file. A temporary browser copy hides the two artboard fills and turns off
the outer bounds clip to match Koru's unclipped root. An 800 × 600 viewport
keeps the original scale with 75 extra pixels above and below the artboard.
The circular wave clip remains enabled. For each of 120 ticks the check
measures alpha and the largest RGB channel error per pixel after compositing
over black and white. Each mean must stay within 1/255 of both players,
with the 99th percentile alpha error at most 20/255. It also checks clear
margins, partial body opacity and the glow beyond the top edge on tick 120.

### Death Knight playback

Run `./compare --check-knight` for the 500 × 500 main artboard. The check
compiles the scene once and compares Metal with Rive Canvas at 30 Hz.
It checks a complete idle cycle plus the next opening pose, then starts a
fresh instance for 120 ticks of direction changes, walking, stopping,
attacking and dying. Open `oracle/live/death-knight.html` to play or scrub
either sequence with Canvas on the left, Metal on the right and the
amplified difference alongside them.

Each tick has separate limits for premultiplied color, opacity, large
errors, total opacity and silhouette bounds. The timing check compares
the paired frames with a one-tick lead and lag without shifting the score.
The default `oracle/check.sh` includes both sequences.

### Comparing both browser renderers

`./compare --browsers echo_show_demo` builds ten Metal frames and captures
the same ticks with Rive Canvas and WebGL before any extra redraws. It
needs no native reference. Multiple case names share a gallery.

`./compare --browsers ik_anim_test joel_v3` captures 60 ticks per scene.
Choose **First 10 ticks** to inspect the entrance or **Target stops** to
isolate the flag divergence. At tick 32 both browser runtimes (2.37.0)
jump after the IK target stops. Native C++ Metal and Koru continue smoothly.
The full playback score includes the divergence.
**Koru vs both** counts a pixel only when the browsers agree within the
chosen tolerance and Koru exceeds it against each. Inspect the three pair
rows for differences excluded by this rule. Browser builds share runtime
code, so this comparison cannot independently validate playback semantics.
For the clock, **Koru without blur** replays the same binary with hard
feather edges against the same browser frames. The default sequence and
its ranking retain the authored blur. After capturing the clock alone,
run `python3 oracle/comparison/check_clock.py` with Pillow and NumPy to
check the time, date, weather and exact lower-region pixels on every tick.
Four-player galleries also offer an **All four renderers** view.

### Pinning a visual judgment

In a browser comparison or the four-renderer gallery, choose a sequence or
clip, inspect the playback, then select **Pin Koru as probably correct**.
Write down the visual evidence. The sidebar links each scene to its reviewed
clips. A pin covers only the selected tick range. It leaves counts, rankings
and automated checks unchanged.

The browser stores edits and removals locally for that gallery. Shared
judgments live in `oracle/comparison/pins.json`. The IK flag pin covers
**Target stops** at ticks 28–40. If any encoded Canvas, WebGL or Koru frame
in that range changes, the old note stays visible with **Review again**.
Native Metal is optional and excluded from this fingerprint so the same
judgment appears in both galleries.

After changing shared pins or the template, refresh existing galleries with
`python3 oracle/comparison/pairwise.py --refresh oracle/live/oracles.html oracle/live/constraints.html`
using Pillow and NumPy. This reuses the embedded captures. Run
`node oracle/comparison/test_pins.cjs` with the saved constraints gallery,
Chrome and the comparison npm dependencies to exercise the controls.

### Checking frame timing

`oracle/check.sh` runs `./compare --check-playback` on every normal check.
It renders ten consecutive Koru frames of `quantize_test` and compares
them to fresh Rive Canvas ticks 1–10. The five fps animation must hold
through tick 6, change on tick 7, and hold again. The test requires
identical frames within each hold for each player. At each paired tick,
up to 25 of 250,000 pixels may differ by more than 16 in any RGB channel
on black. This allows slight edge variation without averaging away a
single bad frame. The check fails if either player freezes or changes
on the wrong tick, even if the scoreboard motion totals agree.

The same run checks standalone timeline playback on `off_road_car`.
An explicit empty `sm` selects browser autoplay. Both players must change
at least 1,000 pixels on each transition. Each paired frame allows at most
4,000 differing pixels out of one million. The unshifted sequence must
beat both earlier and later references at offsets of one and two ticks.
For `zombie_skins`, the top 110 rows must contain at least 4,000 pixels
with alpha above 127 in each player. At most 300 pixels may differ by
more than 16 in premultiplied RGB or opacity on each tick. This checks
head visibility only. The waist and arm still differ.
For `joel_v3`, the closed mouth region from (220, 114) to (301, 150)
allows 15 pixels per tick above a channel difference of 100 on black.
This catches teeth exposed by a static mask without certifying the rest
of the pose. Separate checks on the two arms allow at most 550 pixels
above 16/255 in each crop per tick. This detects a skipped three-bone
chain even if the other arm is correct.

For `ik_anim_test`, both players must be blank through tick 4 and visible
from tick 5 through 10. Each paired frame allows 300 differing pixels
above 16/255 on black. A correct entrance with missing rotation followers
fails the pose check.

For `oneshotblend`, the arrow must turn across the first three ticks and
settle by tick ten. At most 100 of 250,000 pixels may differ per tick from
Canvas. The run saves `oracle/live/timing.html` for inspection.

Run `./compare --timing ball_test quantize_test` to open
`oracle/live/timing.html`. A single case writes `timing-CASE.html`.
Each case captures ten consecutive Metal frames
and twelve independent browser runs. Expand a case to compare each frame
with its usual Rive tick and up to two ticks on either side. The timing
view preserves Metal's BMP alpha and composites both captures on black.
Older RGB captures cannot recover discarded opacity.

The totals cover frames 2–9, which have all five candidate ticks. Check
individual moving frames for a consistent lead or lag. Holds and fades
can favor a shift in the totals even when the transition starts on time.
The milliseconds come from browser player advances, including the initial
zero step. This checks the frame series only. It leaves the scoreboard
pairing and single-tick render path unchanged.

### Rebuilding the saved gallery

Run `python3 oracle/comparison/build.py` with Pillow installed after collecting
scoreboard captures. Open `oracle/comparison.html` directly in a browser. The
generated file embeds the PNGs and works offline. It is ignored by Git.
Use `--cache DIR --board FILE --output FILE` to keep a separate snapshot.
The shared cache can mix revisions. Use an isolated copy for build comparisons.

The preview defaults to the largest sampled difference per case. The scoreboard
tick uses the static pair. Other ticks pair browser tick t with Koru frame t−1.
The mask counts pixels with any channel difference above 16 on black, without
alignment or edge tolerance. This is a visual review aid. It does not reproduce
the scoreboard's composite distance or verify behavior between samples.

- `corpus_ops/` — committed op-stream baseline (small files <50MB).
  REGENERATE with `oracle/regen_corpus_ops.sh`; >50MB dumps are
  gitignored by policy (generated artifacts are not git blobs).
- `goldens/` — rive-cpp reference op streams (`oracle/dump`). These are
  REFERENCE TRUTH, not regenerable ops: keep committed unless a file
  crosses GitHub's 100MB hard limit (warn-not-fail below that).
- `images/` — reference raster snaps + provenance.
- `FINDINGS.md` — adjudicated divergence ledger.
- `PIXEL_ORACLE.md` — frame-indexed pixel-diff harness (pixdiff2.js,
  render_browser.mjs reference, Fit.Contain normalization recipe).
- `pixel_oracle.py` — structural pixel assertions (needs numpy+PIL).
- `tier1_compare.py`, `authored_parity.py`, `first_divergence.py` —
  op-stream comparators.

## Compare two runtime builds

Run `python3 oracle/draw_matrix.py OLD NEW --reference /path/to/dump` with
two corpusdump binaries and one C++ recorder. Omit `--reference` for stored
recordings. The panel includes known failures. Each row counts matches
retained, gained and lost at the same artboard and frame, plus frames that
still differ. The first difference in each category gives a reproduction
point. A persistent failure may have changed in detail.

Exit 2 means at least one invalid fixture, even if other rows lost matches.
Exit 1 means lost matches with all fixtures measured. Exit 0 means no losses
and no invalid rows. Use `check_work_area.py` for the smaller all-pass gate.
These are sampled draw events with geometry tolerances and clip verb counts.
Pixel agreement requires a separate check.

Run `python3 oracle/draw_matrix_selftest.py` for synthetic controls.
