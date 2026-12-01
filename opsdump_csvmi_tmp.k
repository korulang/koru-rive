import kr/rive
import std/io
kr/rive:open(path: "rive-cpp/tests/unit_tests/assets/component_stateful_vm_instance.riv")
| loaded r |> kr/rive:opsdump(r, ab: 15, frame: 0) |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL { e:s }")
