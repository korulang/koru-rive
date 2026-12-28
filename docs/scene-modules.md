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

## Instance and GPU ownership

The host owns device selection, the drawable, encoder and presentation.
The [tile backend](../rive/metal/tiles.m) borrows the frame device and
shares one compute queue and pipelines. It rejects a device switch.
The original bridge allocated a fresh resolve for every draw to protect
the previous canvas texture. Keeping an unchanged tile would have read
uninitialized pixels from that new buffer. The shared mask and gradient
storage could also be overwritten by the other panel.

Each handle now owns a CPU tile history and matching Metal buffers.
Geometry, coverage masks, gradient atlas, frozen paint prefix, previous
live tiles and resolved colors survive alternating draws. Each draw
drains compute before encoding the canvas rectangle. Before overwriting
the resolve, the bridge waits for its last committed canvas reader. If
the reader is still uncommitted, it allocates a fresh resolve and
invalidates color reuse for that draw. The command retains the old
texture. Normal playback needs no CPU pixel readback.

Instances share compiled code, immutable layout, device, queue and pipelines.
Each history now has its own single-entry image cache, versioned upload,
source textures, pending command ring and frame buffers.
Even two copies of one module need separate evaluator memo tables.
Two clocks can have identical paint epochs, evaluator IDs, animation
masks and child ticks while sampling different root times. The 2,048
memo slots now live on each player's paint state. Re-emit older modules
before rebuilding a host. The tradeoff is memory per instance, including
up to 80 MiB of retained masks plus 32 MiB of mask scratch for a full
allocation, in addition to geometry, gradient and framebuffer storage.
Call `free` to release instance history.

### Concurrent preparation

Use `render` for a serial draw. To overlap distinct instances, follow
[Twins](../embed/twins.kz). After advancing both, call
`[parallel]prepare(s, f)` once per instance and pass each returned
opaque integer to `present(ready, s, f, x, y, w, h)` in painter order.
Use the same scene and frame for each pair. Never overlap operations
on one instance, reuse a completion value or retain it across frames.
The value identifies the instance and creates a compiler dependency.
It cannot detect a stale frame. Keep the host frame live through all
present calls. Batched canvas draws remain unverified.

Koru's parallel producers (checked against main through `11e8a1fa3`)
can carry this split. The original `render` mutates the same canvas
encoder in both calls. The new threadsafe producer only reads the device
and command buffer from the frame. It evaluates the instance, submits
compute and drains that instance's ring. The compiler emits two
`spawnWg` sites and waits before consuming each result. Its worker pool
can fall back to inline execution. There is no hand-built scheduler.
The [bridge](../rive/metal/tiles.m) initializes shared Metal resources
once. Scratch, the active history pointer and profiling counters are
thread-local. Persistent state follows the instance across workers.
Only the host encodes rectangles into the shared render pass.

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


## Two instances of Echo

[Twins](../embed/twins.kz) imports Echo once and calls `init` twice.
Each instance renders 1024 × 884 pixels into a 512 × 442 point panel.
Use a separate workspace. The last command restores interactive playback.

```sh
python3 bench/embed.py /tmp/scene-twins --twins
python3 bench/check_twins.py /tmp/scene-twins --measure
python3 bench/embed.py /tmp/scene-twins --twins --host-only
```

At callback 31 the clocks reach 0.5 and 1.0 seconds (first call at
zero, then steps of 1/60 and 1/30). The [check](../bench/check_twins.py)
compares each panel against a separate process running only that clock
with tile reuse disabled. It also compares the combined drawable with
reuse off, on and instrumented. All RGB comparisons gave maxdiff 0.
The original host implementation differed on 22,041 right-panel pixels
(max channel difference 220) and zero left-panel pixels. Both instances
started at 47,969 coverage jobs. At callback 31 each retained 2,466 of
3,584 tiles and an 18-paint prefix, with 6,917 and 6,973 jobs respectively.
The Ball and Click callback 31 BMPs also matched the prior host byte
for byte in both idle and pressed runs.

### Concurrent cost

Three alternating runs per mode on an M2 Pro, ReleaseFast, 180 callbacks
each, dropping the first 30 of each run. The table pools the remaining
450 callbacks per mode. `SPIKE3_INTERVAL=1` measures from the first
worker's draw entry through the last rectangle encoding. This includes
waits on the prior canvas reader, paint, packing and GPU completion.
It excludes advance, initial scheduling, presentation and readback.

| Two Echo draws | Median ms | p95 ms |
|---|---:|---:|
| Serial control (`--serial`) | 17.11 | 18.43 |
| Koru parallel, one compute queue | 14.50 | 15.42 |
| Experimental queue per instance | 14.65 | 15.61 |

All 450 parallel callbacks overlapped and none of the serial callbacks
did. Both panels at callback 31 matched the serial capture byte for byte,
including the archived pre-change capture. The regression checks the
generated submissions, the serial control and isolated clocks.

Keep the shared queue. Median elapsed time fell 15%, still well above
8.55 ms for one draw in the serial control. GPU work limits the gain.
Separate diagnostic passes showed roughly 3.2 ms of membership and
2.2–2.8 ms of composition per serial draw. Both scenes still run these
kernels on one GPU. Concurrent intervals include contention and must
not be summed. The timings do not guarantee a display cadence.

### Earlier serial baseline

On the M2 Pro, ReleaseFast, three 180-callback runs per mode, discarding
the first 30 callbacks of each run, gave the following ranges. The first
run overlapped fixture builds. Each sample sums two consecutive
`SPIKE3_DRAW_TIME=1` intervals including prior reader waits, scene paint,
tile packing, compute completion and canvas rectangle encoding. It
excludes advance, presentation and screenshot readback.

| Tile reuse | Pair median (ms) | Pair p95 (ms) |
|---|---:|---:|
| On | 15.97–17.64 | 17.20–18.64 |
| Off | 49.45–55.70 | 51.31–58.48 |

The earlier 2.84 ms single-scene figure does not predict this autoplay
workload. Each embedded draw here took about 8–9 ms at the median.
Serial rendering matters for two full-resolution Echos. The p95 already
exceeds a 16.67 ms frame budget before presentation. The concurrent measurements above supersede this baseline.
