import kr/rive
import std/io
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/ball_test.riv")
| loaded r |> kr/rive:opsdump(r, ab: 1, frame: 29) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
