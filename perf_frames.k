// perf_frames — frame-time breakdown harness for the kr/rive -> libs/canvas
// path (the Omni Rive-tab consume path, offscreen surface variant).
// Per frame prints: ops count, CPU drain ms (collectOps + consume),
// GPU ms (offscreen.wait on the committed buffer).
// Mode via env: PERF_EVAL | PERF_LITE | (unset = full probe:step).
// Template — __PATH__ __AB__ __N__ __W__ __H__ __SA__ __SD__ __TX__ __TY__
// substituted per run. The transform push/pop mirrors rive-card's
// artboard->card mapping (identity when SA=SD=1, TX=TY=0).
import libs/canvas
import kr/rive
import kr/perfprobe
import std/io
import std/time

libs/canvas:offscreen.open(width: __W__, height: __H__, scale: 1.0)
| surf s
    |> std/time:now() : tOpen
    |> kr/rive:open(path: "__PATH__")
    | loaded r
        |> std/time:elapsed(start: tOpen) : eOpen
        |> std/io:print.ln("open_ms={{ eOpen.ms:f }}")
        |> kr/perfprobe:init-mode()
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> for(0..__N__)
            ! each i
                |> std/time:now() : tw
                |> libs/canvas:offscreen.frame(s)
                    ! frame f
                        |> std/time:now() : t0
                        |> libs/canvas:transform.push(f, a: __SA__, b: 0.0, c: 0.0, d: __SD__, e: __TX__, g: __TY__)
                        |> kr/rive:ops(r, ab: __AB__, frame: @as(i64, @intCast(i)))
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
    | failed e |> std/io:print.ln("open failed")
    |> libs/canvas:offscreen.close(s)
    |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
