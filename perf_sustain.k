// perf_bench_clfp — gated bench driver for the Omni gallery clfp card.
// Same surface/transform as perf_clfp400.k (1200x760 offscreen, card
// 400x400 at (700,110) -> scale 0.8, kr/rive:open ONCE — steady state).
// 70 frames: first 10 are warmup, last 60 are the timed set; every
// frame prints drain_ms (collectOps+emit+dispatch) and ophash (op
// content checksum — the frame-to-frame discrimination proof).
// Modes via env: PERF_EVAL | PERF_LITE | (unset = full probe:step).
import libs/canvas
import kr/rive
import kr/perfprobe
import kr/perfbench
import std/io
import std/time
import std/void

libs/canvas:offscreen.open(width: 1200, height: 760, scale: 1.0)
| surf s
    |> std/time:now() : tOpen
    |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv")
    | loaded r
        |> std/time:elapsed(start: tOpen) : eOpen
        |> std/io:print.ln("open_ms={{ eOpen.ms:f }}")
        |> kr/perfprobe:init-mode()
        |> libs/canvas:offscreen.clear.color(s, r: 0.031, g: 0.027, b: 0.020)
        |> for(0..30000)
            ! each i
                |> std/time:now() : tw
                |> libs/canvas:offscreen.frame(s)
                    ! frame f
                        |> std/time:now() : t0
                        |> libs/canvas:transform.push(f, a: 0.8, b: 0.0, c: 0.0, d: 0.8, e: 700.0, g: 110.0)
                        |> kr/perfbench:begin()
                        |> kr/rive:ops(r, ab: 18, frame: @as(i64, @intCast(i)))
                            ! op o |> kr/perfbench:mix(o) |> kr/perfprobe:bump() |> kr/perfprobe:dispatch(o, f)
                            | done n
                                |> std/time:elapsed(start: t0) : el
                                |> if (n < 0)
                                    | then |> std/io:print.ln("{{ n:d }} {{ el.ms:f }}")
                                    | else |> std/void:placeholder()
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
