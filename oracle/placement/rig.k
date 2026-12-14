import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/complex_ik_dependency.riv")
| loaded r |> kr/rive:opsdump(r, ab: 1, frame: 1) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
