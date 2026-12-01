import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/keyboard_listener.riv")
| loaded r |> kr/rive:opsdump(r, ab: 157, frame: 0) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
