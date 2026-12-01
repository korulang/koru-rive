import libs/canvas
import kr/probe
import kr/rive
import std/io
import std/args
std/args:all(): av
|> libs/canvas:offscreen.open(width: 500, height: 500, scale: 1.0)
| surf s
    |> kr/rive:open(path: av[1])
    | loaded r
        // f0
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 0)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f0 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f0.bmp")
        // f5
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 5)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f5 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f5.bmp")
        // f10
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 10)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f10 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f10.bmp")
        // f15
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 15)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f15 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f15.bmp")
        // f20
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 20)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f20 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f20.bmp")
        // f25
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> kr/rive:ops(r, ab: 1, frame: 25)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> std/io:print.ln("f25 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/ce_f25.bmp")
        |> kr/rive:free(r)
    | failed e |> std/io:print.ln("open failed")
    |> libs/canvas:offscreen.close(s)
    |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
