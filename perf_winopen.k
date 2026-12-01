// perf_winopen — TRUE app path: libs/canvas:window + frames on the real
// 1200x760 surface, card body delegated to kr/perfcard:card-frame which
// does kr/rive:open INSIDE every frame — exactly like
// omni/rough/rive_card.kz (re-decodes the .riv per frame).
// Card: clfp ab18, 400x400 at (700,110) -> scale 0.8.
// Per-frame prints come from card-frame: open_ms (decode), drain_ms
// (ops collect + consume). total_ms around frames() includes the
// drawable/vsync wait (nextDrawable backpressure paces the pump — no
// fixed sleep since oshun 2194a3e) + event drain.
// Modes via env: PERF_EVAL | PERF_LITE | (unset = full probe:step).
import libs/canvas
import kr/perfcard
import kr/perfprobe
import std/grid
import std/io
import std/time

std/grid:new(fcell, size: 1) { n: 0[i64] }

libs/canvas:window.open(width: 1200, height: 760, title: "perf_winopen")
| win w
    |> libs/canvas:window.clear.color(win: w, r: 0.031, g: 0.027, b: 0.020)
    |> kr/perfprobe:init-mode()
    |> std/time:now() : tAll
    |> libs/canvas:frames(win: w, count: 60)
        ! frame f
            |> std/grid:stored { fcell[0].n: fcell[0].n + 1 }
            |> kr/perfcard:card-frame(f, path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv", ab: 18, fr: fcell[0].n, sa: 0.8, sd: 0.8, tx: 700.0, ty: 110.0)
        | done w2
            |> std/time:elapsed(start: tAll) : eAll
            |> kr/perfprobe:report()
            |> std/io:print.ln("total_ms={{ eAll.ms:f }}")
            |> libs/canvas:window.close(win: w2)
            |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
