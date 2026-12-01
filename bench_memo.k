import kr/rive
import kr/perfbench
import std/io
import std/time
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv")
| loaded r
    |> kr/perfbench:begin()
    |> for(0..70)
        ! each i
            |> std/time:now() : t0
            |> kr/rive:ops(r, ab: 18, frame: @as(i64, @intCast(i)))
                ! op o |> kr/perfbench:mix(o)
                | done n
                    |> std/time:elapsed(start: t0) : el
                    |> std/io:print.ln("fr{{ i:d }} ops={{ n:d }} drain_ms={{ el.ms:f }}")
    |> kr/perfbench:dump()
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
