import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/car_widgets_v01.riv")
| loaded r |> kr/rive:graphdump(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL { e:s }")
