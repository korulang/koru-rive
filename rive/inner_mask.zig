const std = @import("std");

// A single closed rim made of four monotone cubic arcs. Keep a copy:
// animated clip operands share scratch storage with subsequent draws.
pub const InsetRim = struct {
    const pattern = [_]f64{ 0, 4, 4, 4, 4, 5 };
    points: [26]f64,
    matrix: [6]f64,

    pub fn capture(v: []const f64, p: []const f64, m: [6]f64) ?InsetRim {
        if (!std.mem.eql(f64, v, &pattern) or p.len != 26) return null;
        if (p[0] != p[24] or p[1] != p[25]) return null;
        // Reject folds and degenerate sides. Allow roundoff at the extrema.
        for (0..4) |i| {
            for (0..2) |axis| {
                const j = i * 6 + axis;
                const span = p[j + 6] - p[j];
                if (span == 0) return null;
                const a = (p[j + 2] - p[j]) / span;
                const b = (p[j + 4] - p[j]) / span;
                if (!(a >= -1e-6 and a <= b and b <= 1 + 1e-6)) return null;
            }
        }
        return .{ .points = p[0..26].*, .matrix = m };
    }

    pub fn matches(self: *const InsetRim, depth: usize, v: []const f64, p: []const f64, m: [6]f64, shifted: []const f64, w: u64, h: u64) bool {
        // A nested parent contains independent coverage, even on a matching path.
        if (depth != 1 or shifted.len != 26 or !std.mem.eql(f64, &self.matrix, &m)) return false;
        if (!std.mem.eql(f64, v, &pattern) or !std.mem.eql(f64, p, &self.points)) return false;
        // Keep both control hulls inside the target, allowing for grid snap.
        // At the target boundary the translated mask may have been clipped.
        for ([_][]const f64{ p, shifted }) |pts| {
            for (0..13) |i| {
                const x = m[0] * pts[2 * i] + m[2] * pts[2 * i + 1] + m[4];
                const y = m[1] * pts[2 * i] + m[3] * pts[2 * i + 1] + m[5];
                if (!(x >= 0.0625 and x <= @as(f64, @floatFromInt(w)) - 0.0625 and
                    y >= 0.0625 and y <= @as(f64, @floatFromInt(h)) - 0.0625)) return false;
            }
        }
        return true;
    }
};

// Retain only a single closed contour with two straight vertical sides.
// Its four cubic corners and horizontal caps must stay outside the band.
// On whole pixel rows inside both bands a vertical translation leaves
// exactly the same samples covered, so the inner difference is empty.
pub const SideBand = struct {
    const pattern = [_]f64{ 0, 4, 1, 4, 1, 4, 1, 4, 1, 5 };
    points: [34]f64,
    matrix: [6]f64,

    pub fn capture(v: []const f64, p: []const f64, m: [6]f64) ?SideBand {
        if (!std.mem.eql(f64, v, &pattern) or p.len != 34) return null;
        if (m[1] != 0 or m[2] != 0 or m[0] <= 0 or m[3] <= 0) return null;
        if (p[0] != p[30] or p[14] != p[16] or p[0] >= p[14]) return null;
        if (p[32] != p[0] or p[33] != p[1]) return null;
        return .{ .points = p[0..34].*, .matrix = m };
    }

    pub fn overlap(self: SideBand, depth: usize, v: []const f64, p: []const f64, m: [6]f64, strength: f32, x: f64, y: f64, world: bool) ?[2]f32 {
        if (depth != 1 or strength != 0 or world or x != 0 or y == 0) return null;
        if (!std.mem.eql(f64, v, &pattern) or !std.mem.eql(f64, p, &self.points) or !std.mem.eql(f64, &m, &self.matrix)) return null;
        // Bezier convex hulls bound every flattened segment, including
        // the endpoints of the two straight sides. Inset for 1/16 snap.
        var top = p[1];
        var bottom = p[17];
        for (0..8) |i| {
            top = @max(top, p[2 * i + 1]);
            bottom = @min(bottom, p[2 * i + 17]);
        }
        const lo = (top + @max(y, 0)) * m[3] + m[5] + 0.0625;
        const hi = (bottom + @min(y, 0)) * m[3] + m[5] - 0.0625;
        if (lo >= hi) return null;
        return .{ @floatCast(lo), @floatCast(hi) };
    }
};

test "inner mask shares only the coincident straight edges of its own root clip" {
    const v = SideBand.pattern;
    var p = [_]f64{ 0, 4, 0, 2, 2, 0, 4, 0, 16, 0, 18, 0, 20, 2, 20, 4, 20, 16, 20, 18, 18, 20, 16, 20, 4, 20, 2, 20, 0, 18, 0, 16, 0, 4 };
    var m = [_]f64{ 1, 0, 0, 2, 10, 100 };
    const b = SideBand.capture(&v, &p, m).?;
    try std.testing.expectEqual([2]f32{ 114.0625, 131.9375 }, b.overlap(1, &v, &p, m, 0, 0, 3, false).?);
    try std.testing.expectEqual([2]f32{ 108.0625, 127.9375 }, b.overlap(1, &v, &p, m, 0, 0, -2, false).?);
    try std.testing.expect(b.overlap(2, &v, &p, m, 0, 0, 3, false) == null);
    try std.testing.expect(b.overlap(1, &v, &p, m, 1, 0, 3, false) == null);
    try std.testing.expect(b.overlap(1, &v, &p, m, 0, 1, 3, false) == null);
    try std.testing.expect(b.overlap(1, &v, &p, m, 0, 0, 13, false) == null);
    try std.testing.expect(b.overlap(1, &v, &p, m, 0, 0, 3, true) == null);
    m[1] = 1;
    try std.testing.expect(SideBand.capture(&v, &p, m) == null);
    m[1] = 0;
    p[3] = 19;
    try std.testing.expect(b.overlap(1, &v, &p, m, 0, 0, 3, false) == null);
    try std.testing.expect(SideBand.capture(&v, &p, m).?.overlap(1, &v, &p, m, 0, 0, 3, false) == null);
    p[30] = 3;
    try std.testing.expect(SideBand.capture(&v, &p, m) == null);
}

test "hard inset requires the original root rim and both hulls inside the target" {
    const v = InsetRim.pattern;
    var p = [_]f64{ 0, -4, 2, -4, 4, -2, 4, 0, 4, 2, 2, 4, 0, 4, -2, 4, -4, 2, -4, 0, -4, -2, -2, -4, 0, -4 };
    var m = [_]f64{ 1, 0, 0, 1, 5, 5 };
    const rim = InsetRim.capture(&v, &p, m).?;
    var shifted = p;
    for (0..13) |i| shifted[2 * i + 1] += 1;
    try std.testing.expect(rim.matches(1, &v, &p, m, &shifted, 12, 12));
    try std.testing.expect(!rim.matches(2, &v, &p, m, &shifted, 12, 12));
    try std.testing.expect(!rim.matches(1, &v, &p, m, &shifted, 12, 10));
    try std.testing.expect(!rim.matches(1, &v, &p, m, &shifted, 9, 12));
    try std.testing.expect(!rim.matches(1, v[0..5], &p, m, &shifted, 12, 12));
    m[4] += 0.25;
    try std.testing.expect(!rim.matches(1, &v, &p, m, &shifted, 12, 12));
    m[4] -= 0.25;
    p[2] = -1;
    try std.testing.expect(!rim.matches(1, &v, &p, m, &shifted, 12, 12));
    try std.testing.expect(InsetRim.capture(&v, &p, m) == null);
    p[2] = 2;
    p[24] = 1;
    try std.testing.expect(InsetRim.capture(&v, &p, m) == null);
}
