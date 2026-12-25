// One slot per generated evaluator, owned by its scene. A paint epoch
// identifies a stable pose. The remaining arguments select the animation
// at each level of a mounted artboard, from the inside out.
pub fn Slot(comptime Value: type, comptime depth: usize) type {
    return struct {
        epoch: u64 = 0,
        masks: [depth]u64 = undefined,
        value: Value = undefined,

        pub inline fn get(self: *@This(), comptime evaluate: anytype, args: anytype) *const Value {
            const epoch = args[0].paint.epoch;
            var masks: [depth]u64 = undefined;
            inline for (0..depth) |i| masks[i] = args[i + 1];
            if (epoch == 0 or self.epoch != epoch or !std.mem.eql(u64, &self.masks, &masks)) {
                // Publish only after all dependent transforms have resolved.
                self.value = @call(.auto, evaluate, args);
                self.masks = masks;
                self.epoch = epoch;
            }
            return &self.value;
        }
    };
}

const std = @import("std");

test "reuse is local to the scene, paint and full mount chain" {
    const Scene = struct {
        paint: struct { epoch: u64 = 1, slot: Slot(u64, 2) = .{} } = .{},
        calls: usize = 0,
        pose: u64 = 0,

        fn evaluate(s: *@This(), inner: u64, outer: u64) u64 {
            s.calls += 1;
            return s.pose + inner + outer;
        }

        fn read(s: *@This(), inner: u64, outer: u64) u64 {
            return s.paint.slot.get(evaluate, .{ s, inner, outer }).*;
        }
    };
    var a = Scene{};
    var b = Scene{ .pose = 100 };
    try std.testing.expectEqual(3, a.read(1, 2));
    try std.testing.expectEqual(103, b.read(1, 2));
    try std.testing.expectEqual(3, a.read(1, 2));
    try std.testing.expectEqual(1, a.calls);
    try std.testing.expectEqual(5, a.read(1, 4));
    try std.testing.expectEqual(6, a.read(2, 4));
    a.pose = 20;
    a.paint.epoch += 1;
    try std.testing.expectEqual(26, a.read(2, 4));
    try std.testing.expectEqual(4, a.calls);
}

test "coordinate reads share one path and recurring parent transforms" {
    const Scene = struct {
        const Path = [25][2]f64;
        paint: struct {
            epoch: u64 = 1,
            parent: Slot(f64, 1) = .{},
            path: Slot(Path, 1) = .{},
        } = .{},
        transforms: usize = 0,
        paths: usize = 0,
        position: f64 = 3,

        fn parent(s: *@This(), _: u64) f64 {
            s.transforms += 1;
            return s.position;
        }

        fn contour(s: *@This(), mask: u64) Path {
            s.paths += 1;
            var points: Path = undefined;
            for (&points) |*point| {
                const x = s.paint.parent.get(parent, .{ s, mask }).*;
                point.* = .{ x, -x };
            }
            return points;
        }

        fn coord(s: *@This(), i: usize, axis: usize) f64 {
            return s.paint.path.get(contour, .{ s, @as(u64, 1) })[i][axis];
        }
    };
    var s = Scene{};
    for (0..25) |i| {
        try std.testing.expectEqual(3.0, s.coord(i, 0));
        try std.testing.expectEqual(-3.0, s.coord(i, 1));
    }
    try std.testing.expectEqual(1, s.transforms);
    try std.testing.expectEqual(1, s.paths);
    // Same mask, different placement in the same frame.
    s.position = 5;
    s.paint.epoch += 1;
    try std.testing.expectEqual(5.0, s.coord(0, 0));
    try std.testing.expectEqual(2, s.transforms);
    try std.testing.expectEqual(2, s.paths);
}
