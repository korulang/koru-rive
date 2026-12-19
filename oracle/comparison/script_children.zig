// Exercise the emitted placement effect without a renderer. Use the silver
// recording's first two nonzero steps, independent of the browser cadence.
const std = @import("std");
const scene = @import("output_emitted.zig").koru_kr.koru_spike3;

const Recorder = struct {
    var owner: *scene.Scene = undefined;
    var count: usize = 0;
    var ticks: f64 = 0;
    var seconds: f64 = 0;
    var ring: usize = 0;

    pub fn child(t: anytype) void {
        if (t.s != owner or t.f != 71 or t.s.script_opacity != 0.125)
            @panic("lost parent frame, scene or opacity");
        if (@abs(t.s.child_ticks.? - ticks) > 1e-8) @panic("wrong child time");
        const angle = seconds * @as(f64, if (ring == 10) 2 else 1) +
            std.math.tau * @as(f64, @floatFromInt(count)) / @as(f64, @floatFromInt(ring));
        const radius: f64 = if (ring == 10) 200 else 150;
        if (t.a != 1 or t.b != 0 or t.c != 0 or t.d != 1 or
            @abs(t.e - radius * @cos(angle)) > 1e-6 or @abs(t.g - radius * @sin(angle)) > 1e-6)
            @panic("wrong child placement");
        count += 1;
    }
};

fn record(initial_dt: f64) usize {
    Recorder.seconds = 0;
    const s = scene.create_event.handler(&.{});
    defer scene.free_event.handler(&.{ .s = s });
    Recorder.owner = s;
    var total: usize = 0;
    for ([_]f64{ initial_dt, 0.1, 0.016 }, 0..) |dt, step| {
        scene.advance_event.handler(&.{ .s = s, .dt = dt });
        if (step != 0) Recorder.seconds += dt;
        Recorder.ticks = if (step == 2) 0.48 else 0;
        s.f = 71;
        for (0..s.scripts.len) |slot| {
            Recorder.ring = if (s.scripts.len == 2 and slot == 0) 10 else 20;
            Recorder.count = 0;
            s.child_ticks = 93;
            s.script_opacity = 0.5;
            const result = scene.scriptInstances_event.handler(&.{ .scene = s, .index = @intCast(slot), .alpha = 0.25 }, Recorder);
            if (s.child_ticks != 93 or s.script_opacity != 0.5) @panic("child state escaped its scope");
            if (result.done != Recorder.count or Recorder.count != (if (step == 0) 0 else Recorder.ring))
                @panic("wrong number of child effects");
            total += result.done;
            s.child_ticks = null;
            s.script_opacity = 1;
        }
    }
    return total;
}

pub fn main() void {
    // Both the frame driver and a caller with an explicit zero first tick
    // must deliver the entire next advance to the child.
    const driver = record(1.0 / 30.0);
    const explicit_zero = record(0);
    if (driver != explicit_zero) @panic("inconsistent initial tick");
    std.debug.print("placements {d}\n", .{driver + explicit_zero});
}
