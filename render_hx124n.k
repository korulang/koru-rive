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
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 0)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f0 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f0.bmp")
        // f6
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 6)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f6 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f6.bmp")
        // f12
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 12)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f12 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f12.bmp")
        // f18
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 18)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f18 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f18.bmp")
        // f24
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 24)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f24 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f24.bmp")
        // f29
        |> libs/canvas:offscreen.clear.color(s, r: 1.0, g: 1.0, b: 1.0)
        |> libs/canvas:offscreen.frame(s)
            ! frame f
                |> libs/canvas:transform.push(f, a: 0.260417, b: 0.0, c: 0.0, d: 0.260417, e: -0.0000, g: 109.3750)
                |> kr/rive:ops(r, ab: 124, frame: 29)
                    ! op o |> kr/probe:step(o, f)
                    | done n |> libs/canvas:transform.pop(f) |> std/io:print.ln("f29 ops {{ n:d }}")
            | done _
        |> libs/canvas:offscreen.snap(s, path: "/tmp/hx124n_f29.bmp")
        |> kr/rive:free(r)
    | failed e |> std/io:print.ln("open failed")
    |> libs/canvas:offscreen.close(s)
    |> std/io:print.ln("done")
| err e |> std/io:print.ln("init failed: {{ e:s }}")
