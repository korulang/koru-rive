import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/focus_collapsing.riv")
| loaded r |> kr/rive:opsdump(r, ab: 23, frame: 15) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
