// perf_open — decode cost of kr/rive:open + free, looped. The Omni
// rive_card opens the .riv EVERY frame; this isolates that term from
// eval/raster. Warm-up open first so OS file cache is hot.
import kr/rive
import std/io
import std/time

kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv")
| loaded r0
    |> kr/rive:free(r: r0)
    |> for(0..12)
        ! each i
            |> std/time:now() : t0
            |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv")
            | loaded r
                |> std/time:elapsed(start: t0) : e1
                |> kr/rive:free(r)
                |> std/io:print.ln("clfp open{{ i:d }}_ms={{ e1.ms:f }}")
            | failed e |> std/io:print.ln("clfp open failed {{ e:s }}")
    |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
    | loaded r1
        |> kr/rive:free(r: r1)
        |> for(0..6)
            ! each i
                |> std/time:now() : t0
                |> kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
                | loaded r
                    |> std/time:elapsed(start: t0) : e1
                    |> kr/rive:free(r)
                    |> std/io:print.ln("hx open{{ i:d }}_ms={{ e1.ms:f }}")
                | failed e |> std/io:print.ln("hx open failed {{ e:s }}")
        |> std/io:print.ln("done")
    | failed e2 |> std/io:print.ln("hx warm failed {{ e2:s }}")
| failed e0 |> std/io:print.ln("clfp warm failed {{ e0:s }}")
