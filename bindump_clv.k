import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/component_list_virtualized.riv")
| loaded r |> kr/rive:bindump(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
