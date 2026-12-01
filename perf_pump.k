// perf_pump — EMPTY-BODY pump-cost probe. Same window.open + frames pump
// as perf_winopen.k (1200x760, clear color identical), but the ! frame
// body does nothing but bump a counter. total_ms/count = fixed per-frame
// pump cost: nextDrawable vsync wait (the pacer — no fixed sleep since
// oshun 2194a3e) + event drain + encoder setup
// + instFlush + endEncoding/present/commit + beginFrame*3 + syncSurfaceSize.
// No rive, no draw calls — isolates pump overhead from body-dependent work.
import libs/canvas
import std/grid
import std/io
import std/time

std/grid:new(pcell, size: 1) { n: 0[i64] }

libs/canvas:window.open(width: 1200, height: 760, title: "perf_pump")
| win w
    |> libs/canvas:window.clear.color(win: w, r: 0.031, g: 0.027, b: 0.020)
    |> std/time:now() : tAll
    |> libs/canvas:frames(win: w, count: 300)
        ! frame f
            |> std/grid:stored { pcell[0].n: pcell[0].n + 1 }
        | done w2
            |> std/time:elapsed(start: tAll) : eAll
            |> std/io:print.ln("frames={{ pcell[0].n:d }} total_ms={{ eAll.ms:f }} per_frame_ms={{ eAll.ms / @as(f64, @floatFromInt(pcell[0].n)):f }}")
            |> libs/canvas:window.close(win: w2)
            |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
