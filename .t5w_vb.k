import kr/rive
import std/io
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/data_viz_demo.riv")
| loaded r
    |> kr/rive:opsdump(r, ab: 927, frame: 0)
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL { e:s }")
