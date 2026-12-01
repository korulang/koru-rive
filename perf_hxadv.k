// perf_frames — frame-time breakdown harness for the kr/rive -> libs/canvas
// path (the Omni Rive-tab consume path, offscreen surface variant).
// Per frame prints: ops count, CPU drain ms (collectOps + consume),
// GPU ms (offscreen.wait on the committed buffer).
// Mode via env: PERF_EVAL | PERF_LITE | (unset = full probe:step).
// Template — /Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv 26 4 560 320 0.15 0.15 0.0 0.0
// substituted per run. The transform push/pop mirrors rive-card's
// artboard->card mapping (identity when SA=SD=1, TX=TY=0).
import libs/canvas
import kr/rive
import kr/perfprobe
import std/io
import std/time

libs/canvas:offscreen.open(width: 560, height: 320, scale: 1.0)
| surf s
    |> std/time:now() : tOpen
    |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
    | loaded r
        |> std/time:elapsed(start: tOpen) : eOpen
        |> std/io:print.ln("open_ms={{ eOpen.ms:f }}")
        |> kr/perfprobe:init-mode()
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> for(0..4)
            ! each i
                |> std/time:now() : tw
                |> libs/canvas:offscreen.frame(s)
                    ! frame f
                        |> std/time:now() : t0
                        |> libs/canvas:transform.push(f, a: 0.15, b: 0.0, c: 0.0, d: 0.15, e: 0.0, g: 0.0)
                        |> kr/rive:ops(r, ab: 26, frame: @as(i64, @intCast(i)))
                            ! op o |> kr/perfprobe:bump() |> kr/perfprobe:dispatch(o, f)
                            | done n1
                                |> std/time:elapsed(start: t0) : el
                                |> std/io:print.ln("fr{{ i:d }} ops={{ n1:d }} drain1_ms={{ el.ms:f }}")
                                |> std/time:now() : t1
                                |> kr/rive:ops(r, ab: 26, frame: @as(i64, @intCast(i)))
                                    ! op o |> kr/perfprobe:bump() |> kr/perfprobe:dispatch(o, f)
                                    | done n2
                                        |> std/time:elapsed(start: t1) : el2
                                        |> std/io:print.ln("fr{{ i:d }} ops2={{ n2:d }} drain2_ms={{ el2.ms:f }}")
                                |> libs/canvas:transform.pop(f)
                    | done _
                |> libs/canvas:offscreen.wait(s) : gpu
                |> std/time:elapsed(start: tw) : ew
                |> std/io:print.ln("fr{{ i:d }} gpu_ms={{ gpu:f }} wall_ms={{ ew.ms:f }}")
        |> kr/perfprobe:report()
        |> kr/rive:free(r)
    | failed e |> std/io:print.ln("open failed")
    |> libs/canvas:offscreen.close(s)
    |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
