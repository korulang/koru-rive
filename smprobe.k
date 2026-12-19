import kr/rive
import std/io
kr/rive:fromfile(path: "pill.spec")
    | loaded r
        |> kr/rive:opsdump(r, ab: 1, frame: 0)
        |> kr/rive:input.fire(r, name: "live", val: 1, frame: 60)
        |> kr/rive:opsdump(r, ab: 1, frame: 60)
        |> kr/rive:opsdump(r, ab: 1, frame: 90)
        |> kr/rive:opsdump(r, ab: 1, frame: 400)
        |> kr/rive:free(r)
    | failed e |> std/io:print.ln("failed {{ e:s }}")
