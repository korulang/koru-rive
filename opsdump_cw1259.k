import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/car_widgets_v01.riv")
| loaded r
    |> kr/rive:abnames(r)
    |> kr/rive:opsdump(r, ab: 1259, frame: 0)
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL { e:s }")
