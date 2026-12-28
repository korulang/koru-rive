// Appended to a private copy of the compiler output by check_sw_paint.py.
// Use the emitted kr/trim implementation, including live cuts absent from baked fixtures.
test "sw_probe live dash and trim" {
    const sw = koru_kr.koru_spike3;
    sw.frame_begin_event.handler(&.{ .f = 0, .width = 16, .height = 5 });
    defer {
        sw.sw_target = null;
        _ = sw.sw_arena.reset(.free_all);
    }
    const frame = sw.swFrame();
    for (0..5) |row| {
        if (row == 3) continue;
        const y = @as(f64, @floatFromInt(row)) + 0.5;
        if (row == 4) {
            frame.push(.{ 2, 0, 0, 1, 0, 0 });
            frame.worldStroke(.{ 1, 0, 0, 1, 0, 0 });
        }
        frame.move(0, y);
        frame.line(if (row == 4) 8 else 16, y);
        switch (row) {
            0, 1 => frame.effect(koru_kr.koru_trim, .{ .start = 0.25, .end = if (row == 0) 0.75 else 0.25, .offset = 0, .mode = 1 }),
            2 => {
                frame.move(0, 3.5);
                frame.line(16, 3.5);
                frame.effect(koru_kr.koru_trim, .{ .start = 0, .end = 0.5, .offset = 0.25, .mode = 2 });
            },
            else => {
                const spec = [_]f64{ 2, 0, 0.125, 1 };
                frame.effect(koru_kr.koru_trim, .{ .offset = 0.0625, .percent = true, .dash = &spec });
            },
        }
        frame.stroke(.{ 1, 1, 1, 1 }, 1, 0, 0);
        if (row == 4) frame.pop();
    }
    const pixels = frame.resolve();
    for (0..80) |i| {
        const x = i % 16;
        const on = switch (i / 16) {
            1 => false,
            4 => x % 4 == 1 or x % 4 == 2,
            else => x >= 4 and x < 12,
        };
        try @import("std").testing.expectEqual([4]u8{ @intFromBool(on) * @as(u8, 255), if (on) 255 else 0, if (on) 255 else 0, if (on) 255 else 0 }, pixels[i * 4 ..][0..4].*);
    }
}

test "sw_probe bound digits use next-glyph advances and current value" {
    const sw = koru_kr.koru_spike3;
    const b = @import("rive/binding.zig");
    var face = b.Face{ .height = 2, .glyphs = @splat(.{}) };
    face.glyphs[1] = .{ .verbs = &.{ 0, 1, 4, 1, 5 }, .coords = &.{ 0, 0, 1, 0, 1, 0, 1, 2, 1, 2, 0, 2 } };
    face.glyphs[1].steps[2] = 3;
    face.glyphs[2] = .{ .verbs = &.{ 0, 1, 1, 1, 5 }, .coords = &.{ 0, 0, 2, 0, 2, 2, 0, 2 } };
    face.glyphs[2].steps[1] = 4;
    var storage = b.Storage(1, 1, 0){};
    const graph = storage.open(.{
        .sources = &.{.{ .path = "score", .initial = b.Value.number(0) }},
        .edges = &.{.{ .source = 0, .object = 1, .key = 268, .count = 1, .initial = b.Value.string("").? }},
        .ops = &.{.{ .id = 490, .flag = 1 }},
    });
    for ([_]f32{ 12, 21 }, [_]u8{ 0b0110010, 0b0100110 }) |n, bits| {
        sw.frame_begin_event.handler(&.{ .f = 0, .width = 7, .height = 2 });
        defer {
            sw.sw_target = null;
            _ = sw.sw_arena.reset(.free_all);
        }
        try @import("std").testing.expect(graph.set("score", b.Value.number(n)));
        graph.advance(0);
        const value = graph.targets[0].value;
        sw.swFrame().numberRun(.{ .face = &face, .bytes = value.text(), .x = 1 });
        sw.swFrame().fill(1, 1, 1, 1, false);
        const pixels = sw.swFrame().resolve();
        for (0..14) |i| {
            const on = bits & (@as(u8, 1) << @intCast(i % 7)) != 0;
            for (pixels[4 * i ..][0..4]) |v| try @import("std").testing.expectEqual(@as(u8, if (on) 255 else 0), v);
        }
    }
}
