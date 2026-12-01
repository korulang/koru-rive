import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
| loaded r |> kr/rive:graphdump(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed: { e:s }")
