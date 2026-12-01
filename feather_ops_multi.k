import kr/rive
import std/io
kr/rive:open(path: "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/feather_render_test.riv")
| loaded r -> {
    var fr: i64 = 0;
    while (fr < 9) : (fr += 1) {
        std/io:print.ln("=== koru frame {d} ===", .{fr});
        kr/rive:opsdump(r, ab: 3, frame: fr);
    }
    kr/rive:free(r);
  }
| failed e |> std/io:print.ln("open failed {{ e:s }}")
