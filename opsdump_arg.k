import kr/rive
import std/args
import std/io
import std/parse
std/args:all(): av
|> kr/rive:open(path: av[1])
| loaded r |> kr/rive:opsdump(r, ab: 18, frame: std/parse:int(av[2]) orelse 0) |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed {{ e:s }}")
