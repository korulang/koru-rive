import kr/rive
import std/io
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/coin.riv")
| loaded r |> kr/rive:smdump(r) |> kr/rive:keyed(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
