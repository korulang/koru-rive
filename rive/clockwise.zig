const std = @import("std");

/// Reverse a packed contour in place. The old last endpoint becomes the
/// move, and each cubic's handles trade places. Keep the implicit close.
pub fn normalize(verbs: []u8, points: anytype, ranges: []const [2]usize) void {
    var p: usize = 0;
    var v: usize = 0;
    for (ranges) |range| {
        while (v < range[0]) : (v += 1) p += width(verbs[v]);
        const start = p;
        while (v < range[1]) : (v += 1) p += width(verbs[v]);
        const end = if (verbs[v - 1] == 5) v - 1 else v;
        std.mem.reverse(u8, verbs[range[0] + 1 .. end]);
        std.mem.reverse(@TypeOf(points[0]), points[start..p]);
    }
}

fn width(verb: u8) usize {
    return switch (verb) {
        0, 1 => 1,
        4 => 3,
        5 => 0,
        else => unreachable,
    };
}

test "reverse selected contour including cubic handles and preserve neighbors" {
    var verbs = [_]u8{ 0, 1, 5, 0, 1, 4, 5, 0, 1, 5 };
    var points = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8 };
    normalize(&verbs, points[0..], &.{.{ 3, 7 }});
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 5, 0, 4, 1, 5, 0, 1, 5 }, &verbs);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 6, 5, 4, 3, 2, 7, 8 }, &points);
}
