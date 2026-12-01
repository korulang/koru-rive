// perf_hx015 — heavy-case fixture: hunter_x_demo.riv ab 26 at card scale
// 0.15 on the 1200x760 surface (top-left anchored; scale is what matters
// for raster area, eval is scale-independent).
// Modes via env: PERF_EVAL | PERF_LITE | (unset = full probe:step).
import libs/canvas
import kr/rive
import kr/perfprobe
import std/io
import std/time

libs/canvas:offscreen.open(width: 1200, height: 760, scale: 1.0)
| surf s
    |> std/time:now() : tOpen
    |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
    | loaded r
        |> std/time:elapsed(start: tOpen) : eOpen
        |> std/io:print.ln("open_ms={{ eOpen.ms:f }}")
        |> kr/perfprobe:init-mode()
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> for(0..6)
            ! each i
                |> std/time:now() : tw
                |> libs/canvas:offscreen.frame(s)
                    ! frame f
                        |> std/time:now() : t0
                        |> libs/canvas:transform.push(f, a: 0.15, b: 0.0, c: 0.0, d: 0.15, e: 0.0, g: 0.0)
                        |> kr/rive:ops(r, ab: 26, frame: @as(i64, @intCast(i)))
                            ! op o |> kr/perfprobe:bump() |> kr/perfprobe:dispatch(o, f)
                            | done n
                                |> std/time:elapsed(start: t0) : el
                                |> std/io:print.ln("fr{{ i:d }} ops={{ n:d }} drain_ms={{ el.ms:f }}")
                                |> libs/canvas:transform.pop(f)
                    | done _
                |> libs/canvas:offscreen.wait(s) : gpu
                |> std/time:elapsed(start: tw) : ew
                |> std/io:print.ln("fr{{ i:d }} gpu_ms={{ gpu:f }} wall_ms={{ ew.ms:f }}")
        |> kr/perfprobe:report()
        |> kr/rive:free(r)
    | failed e |> std/io:print.ln("open failed {{ e:s }}")
    |> libs/canvas:offscreen.close(s)
    |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
