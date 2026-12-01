import kr/rive
import std/io
kr/rive:open(path: "ladder/multiple_state_machines.riv")
| loaded r |> kr/rive:abnames(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL {{ e:s }}")
