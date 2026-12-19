// Consume the generated effect directly. The two instances share templates,
// while switching a property must affect only the scene receiving the write.
const std = @import("std");
const scene = @import("output_emitted.zig").koru_kr.koru_spike3;
const Recorder = struct {
    var seen: ?usize = null;
    pub fn child(t: anytype) void {
        if (seen != null or t.s.child_ticks != 0 or t.s.script_opacity != 0.25) @panic("incorrect placement");
        seen = t.s.child_board.?.id;
    }
};

fn expectBoard(s: *scene.Scene, expected: usize) !void {
    scene.advance_event.handler(&.{ .s = s, .dt = 1.0 / 30.0 });
    Recorder.seen = null;
    const result = scene.scriptInstances_event.handler(&.{ .scene = s, .index = 0, .alpha = 0.25 }, Recorder);
    if (result.done != 1 or Recorder.seen != expected or s.child_board != null or s.child_ticks != null or s.script_opacity != 1)
        return error.WrongBoard;
    std.debug.print("{d}", .{expected});
}

pub fn main() !void {
    const a = scene.create_event.handler(&.{});
    defer scene.free_event.handler(&.{ .s = a });
    const b = scene.create_event.handler(&.{});
    defer scene.free_event.handler(&.{ .s = b });
    if (comptime @hasDecl(scene.Scene, "setLocalArtboard")) {
        try expectBoard(a, 1);
        try a.setLocalArtboard("artboardProperty", "child1");
        try expectBoard(a, 2);
        try expectBoard(b, 1);
        try std.testing.expectError(error.Unsupported, a.setLocalArtboard("artboardProperty", "missing"));
        try std.testing.expectError(error.Unsupported, a.setLocalArtboard("missing", "child2"));
        try expectBoard(a, 2);
        try a.setLocalArtboard("artboardProperty", "child2");
        try expectBoard(a, 1);
    } else {
        try expectBoard(a, 2);
        try expectBoard(b, 2);
    }
}
