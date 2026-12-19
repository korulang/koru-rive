// Replay the elapsed times in scripting_artboard_test.cpp independently of
// browser playback. Observe invalidation before consuming the child effect.
const std = @import("std");
const scene = @import("output_emitted.zig").koru_kr.koru_spike3;
const Recorder = struct {
    var x: ?f64 = null;
    pub fn child(t: anytype) void {
        if (x != null or t.g != 0 or t.s.child_board.?.id != 1) @panic("incorrect placement");
        x = t.e;
    }
};

fn step(s: *scene.Scene, dt: f64, changed: bool, left: bool, elapsed: f64) !void {
    s.advanceElapsed(dt);
    const script = s.scripts[0];
    try std.testing.expectEqual(changed, script.paint_dirty);
    try std.testing.expectApproxEqAbs(elapsed, try (try script.state.field("totalTime")).n(), 1e-6);
    Recorder.x = null;
    const result = scene.scriptInstances_event.handler(&.{ .scene = s, .index = 0, .alpha = 1 }, Recorder);
    if (result.done != 1 or Recorder.x != @as(f64, if (left) 0 else 300) or script.paint_dirty)
        return error.IncorrectDraw;
    std.debug.print("{s}", .{if (changed) "1" else "0"});
}

pub fn main() !void {
    const s = scene.create_event.handler(&.{});
    defer scene.free_event.handler(&.{ .s = s });
    const initial = (try s.scripts[0].state.field("toLeft")).boolean;
    std.debug.print("{s}", .{if (initial) "L" else "R"});
    try step(s, 0.1, true, initial, 0.1);
    try step(s, 1.0, false, initial, 1.1);
    try s.setBoolean("toLeft", !initial);
    try step(s, 0.1, true, !initial, 1.1);
    try step(s, 0.1, false, !initial, 1.2);
    try s.setBoolean("toLeft", !initial);
    try std.testing.expectError(error.Unsupported, s.setBoolean("missing", false));
    try step(s, 0.5, false, !initial, 1.2);
    try s.setBoolean("toLeft", initial);
    s.advanceElapsed(0.1);
    // A second advance before draw must preserve the pending repaint.
    try step(s, 0.1, true, initial, 1.3);
    try step(s, 0.1, false, initial, 1.3);
}
