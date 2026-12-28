# A Koru host with two compiled scenes

Build in a dedicated scratch directory on macOS with Metal, koruc,
Zig and the sibling koru and oshun checkouts used by bench/live_tiles.sh.

```sh
python3 bench/embed.py /tmp/scene-pair
/tmp/scene-pair/pair
```

[The host](../embed/pair.kz) opens one dark Oshun window, imports
`scenes/ball` and `scenes/click`, keeps both instances alive, advances
both, and draws both into each canvas frame. Press the red region in
the right panel. Escape closes the example.

## What gets built

[emit](../bench/embed.py) takes a workspace, module name, asset, board,
pixel dimensions and autoplay selection. It runs Koru's tiles compiler
with `--deep-check` to write and validate Zig without linking a scene.
The existing bench-gate flow makes the lifecycle handlers reachable.
Each generated Zig file still contains an unused main. Zig imports it
as a namespace and the host never invokes that flow. No scene executable,
subprocess, runtime .riv file, or file exchange is part of playback.

Each module consists of a [Koru interface](../embed/module.kz.in)
under scenes/ and its named emitted Zig file in the host build root.
The generated koru.json sets up the paths. The shared [stage](../stage/index.kz)
adds the tile shader, presentation shader and Objective-C bridge once.
The host links one native executable. This is a source-module spike,
coupled to the current Koru handler names and workspace layout. There
is no stable binary ABI or precompiled object cache. Use `--host-only`
to reuse emitted scenes after editing the example. Re-emit them after
changing the assets or scene compiler. See [compile costs](compile-cost.md).

## Contract

| Call | Host responsibility | Scene responsibility |
|---|---|---|
| `init()` | Retain the returned typed active pointer | Allocate the instance and initialize compiled state |
| `advance(s, dt)` | Supply seconds and decide cadence independently per scene | Initialize playback at zero on the first call, then step animations and the selected machine |
| `pointer(s, x, y, down, up)` | Route events and convert to artboard coordinates. Set one flag for a button event or neither for movement | Dispatch to compiled listeners with pointer ID and button zero |
| `render(s, f, x, y, w, h)` | Lend a live Oshun frame and a rectangle in top-left window points | Paint at compiled resolution and contain-fit the texture in that rectangle without advancing time |
| `free(s)` | Consume the active handle once after its last use | Release scene resources |

The host fixes each panel at 512 points and advances 1/60 second per
callback, so playback speed depends on display cadence. Click uses
art-2's 500-unit square. The host subtracts the panel origin and scales
by 500/512. Window resizing does not recompute the two rectangles.
There is no general input reflection, VM binding API, responsive
re-layout, or automatic hit routing here.

## GPU ownership

The host owns device selection, the drawable, encoder and presentation.
The [tile backend](../rive/metal/tiles.m) borrows the frame device and
shares one compute queue and pipelines. It rejects a device switch.
Each render drains compute before the canvas samples the result.
The command buffer retains the texture, and the next draw gets a new
resolve buffer so it cannot overwrite its sibling. Embedded rendering
disables retained tile reuse. Both scenes render serially with no CPU
pixel readback during normal playback. Each uses its own compiled module
globals. One live instance per distinct module is verified. Concurrent
rendering, multiple instances of the same module, and mixing with
batched canvas draws are unverified.

## Verification

With the browser packages installed and Pillow and NumPy available,
run the following after emitting the pair. The check replaces the host
binary with finite snapshot builds. Restore the interactive host afterward.

```sh
python3 bench/check_embed.py /tmp/scene-pair
python3 bench/embed.py /tmp/scene-pair --host-only
```

[The check](../bench/check_embed.py) reads the committed drawable via
Oshun window.snap. On a 2× display the raw capture was 2048 × 1024.
Ball moved between callbacks 1 and 31. Its entire native-resolution
half stayed byte-identical across the idle and pressed runs at callback
31. The Click sample at (50,50) went from RGB (163,10,10) to (33,163,10).
The test passes the press directly through the host's pointer API after
an initial zero advance. This verifies the settled color, without
asserting identical press timing or testing physical mouse delivery.

For comparison, box-filter the capture to window points. Count pixels
where Canvas and WebGL 2.37.0 agree within 4 and both differ from the
window by more than 8 in an RGB channel. Ball had 1,020 and 1,006
outliers at browser ticks 1 and 16. Click had 3,257 in both color states.
These measurements include drawable filtering. They are separate from
the six source-free software and Metal fixture pairs, which kept their
archived hashes at maxdiff zero.
