import kr/rive
import std/io

std/io:print.ln("===FILE hunter_x_demo===")
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv")
| loaded r
    |> kr/rive:opsdump(r, ab: 26, frame: 0)
    |> kr/rive:opsdump(r, ab: 26, frame: 8)
    |> kr/rive:opsdump(r, ab: 26, frame: 20)
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("HXFAIL {{ e:s }}")

std/io:print.ln("===FILE click_event===")
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/click_event.riv")
| loaded r |> kr/rive:corpusdump(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("CEFAIL {{ e:s }}")

std/io:print.ln("===FILE component_list_1===")
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_1.riv")
| loaded r
    |> kr/rive:opsdump(r, ab: 24, frame: 0)
    |> kr/rive:corpusdump(r)
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("CL1FAIL {{ e:s }}")

std/io:print.ln("===FILE nested_artboard_opacity===")
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/nested_artboard_opacity.riv")
| loaded r |> kr/rive:corpusdump(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("NAOFAIL {{ e:s }}")

std/io:print.ln("===DONE===")
