// meshops event dump: per-draw hdr + tri stream for hole-vs-fill check.
import kr/rive
import std/io

kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv")
| loaded r
    |> kr/rive:meshops(r, ab: 18, frame: 0)
        ! mdraw d |> std/io:print.ln("DRAW style={{d.style:d}} color={{d.color:x}} thick={{d.thick:f}} ntris={{d.ntris:d}}")
        ! mtri t |> std/io:print.ln("TRI {{t.x1:f}} {{t.y1:f}} {{t.x2:f}} {{t.y2:f}} {{t.x3:f}} {{t.y3:f}}")
        ! mdone n |> std/io:print.ln("DONE {{n:d}}")
        ! mclip mc |> std/io:print.ln("CLIP {{mc.x0:f}} {{mc.y0:f}} {{mc.x1:f}} {{mc.y1:f}}")
        ! mclippop mp |> std/io:print.ln("CLIPPOP")
        | mend _ |> kr/rive:free(r)
| failed e |> std/io:print.ln("open failed")
