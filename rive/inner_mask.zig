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

// Static nonzero clip in device space, followed by its local hard inset
// and a solid fill. Own the controls across events (including cache hits).
pub const StaticInset = struct {
    const max_curves = 16;
    // Bounded storage for a compound nonzero clip. The original single
    // contour route keeps its own curve limit and closure checks.
    points: [1024]f64 = undefined,
    verbs: [256]u8 = undefined,
    compound: usize = 0,
    count: usize = 0,
    matrix: [6]f64 = undefined,
    ready: bool = false,

    fn closed(v: []const f64, p: []const f64) bool {
        if (v.len < 3 or v.len > max_curves + 2 or v[0] != 0 or v[v.len - 1] != 5) return false;
        for (v[1 .. v.len - 1]) |verb| if (verb != 4) return false;
        return p.len == 2 + (v.len - 2) * 6 and p[0] == p[p.len - 2] and p[1] == p[p.len - 1];
    }

    pub fn capture(self: *StaticInset, v: []const f64, p: []const f64) void {
        self.* = .{};
        if (!closed(v, p)) return;
        self.count = p.len;
        @memcpy(self.points[0..p.len], p);
    }

    pub fn captureCompound(self: *StaticInset, v: []const f64, p: []const f64) void {
        self.* = .{};
        if (v.len > self.verbs.len or p.len > self.points.len) return;
        var contours: usize = 0;
        var n: usize = 0;
        var open = false;
        var curve = false;
        for (v, 0..) |verb, i| {
            if (verb == 0 and !open) {
                open = true;
                curve = false;
                n += 2;
            } else if (verb == 4 and open) {
                curve = true;
                n += 6;
            } else if (verb == 5 and open and curve) {
                open = false;
                contours += 1;
            } else return;
            self.verbs[i] = @intFromFloat(verb);
        }
        if (open or contours < 2 or n != p.len) return;
        self.compound = v.len;
        self.count = n;
        @memcpy(self.points[0..n], p);
    }

    pub fn pair(self: *StaticInset, v: []const f64, p: []const f64, m: [6]f64, shifted: []const f64, w: u64, h: u64) bool {
        const n = self.count;
        self.count = 0;
        self.ready = false;
        if (n == 0 or p.len != n or shifted.len != n or m[0] * m[3] == m[1] * m[2]) return false;
        if (self.compound != 0) {
            if (v.len != self.compound) return false;
            for (v, 0..) |verb, i| if (verb != @as(f64, @floatFromInt(self.verbs[i]))) return false;
        } else if (!closed(v, p) or std.mem.eql(f64, p, shifted)) return false;
        for ([_][]const f64{ p, shifted }, 0..) |pts, pass| {
            for (0..n) |i| {
                const k = i % 2;
                const x = m[k] * pts[i - k] + m[k + 2] * pts[i - k + 1] + m[k + 4];
                const limit: f64 = @floatFromInt(if (k == 0) w else h);
                if (!(x >= 0.0625 and x <= limit - 0.0625)) return false;
                if (pass == 0) {
                    // The baked transform uses f32. Require both roundoff-scale
                    // agreement and identical projected control cells.
                    const y = self.points[i];
                    if (!(@abs(x - y) <= 0.0009765625 and @round(x * 16) == @round(y * 16))) return false;
                }
            }
        }
        self.count = n;
        self.matrix = m;
        @memcpy(self.points[0..n], p);
        self.ready = true;
        return true;
    }

    pub fn matches(self: *const StaticInset, path: anytype, m: [6]f64) bool {
        if (!self.ready or !std.mem.eql(f64, &self.matrix, &m)) return false;
        if (self.compound != 0) {
            if (path.len != self.compound) return false;
            var j: usize = 0;
            for (path, 0..) |seg, i| {
                const verb = self.verbs[i];
                if (seg.verb != (if (verb == 0) 0 else verb - 1)) return false;
                const n: usize = if (verb == 0) 2 else if (verb == 4) 6 else 0;
                if (!std.mem.eql(f64, seg.pts[0..n], self.points[j..][0..n])) return false;
                j += n;
            }
            return j == self.count;
        }
        if (path.len != 2 + (self.count - 2) / 6) return false;
        if (path[0].verb != 0 or path[path.len - 1].verb != 4 or
            !std.mem.eql(f64, path[0].pts[0..2], self.points[0..2])) return false;
        for (path[1 .. path.len - 1], 0..) |seg, i| {
            if (seg.verb != 3 or !std.mem.eql(f64, &seg.pts, self.points[2 + 6 * i ..][0..6])) return false;
        }
        return true;
    }
};

test "static hard inset checks every control and the exact drawing stencil" {
    const v = [_]f64{ 0, 4, 5 };
    var p = [_]f64{ 0, 0, 5, 0, 0, 5, 0, 0 };
    var w = [_]f64{ 10, 10, 20, 10, 10, 20, 10, 10 };
    const shifted = [_]f64{ 1, 0, 6, 0, 1, 5, 1, 0 };
    var m = [_]f64{ 2, 0, 0, 2, 10, 10 };
    const Seg = struct { verb: u8, pts: [6]f64 = @splat(0) };
    var path = [_]Seg{ .{ .verb = 0 }, .{ .verb = 3, .pts = .{ 5, 0, 0, 5, 0, 0 } }, .{ .verb = 4 } };
    var clip = StaticInset{};
    clip.capture(&v, &w);
    w[2] = 0;
    try std.testing.expect(clip.pair(&v, &p, m, &shifted, 24, 24));
    p[2] = 0;
    try std.testing.expect(clip.matches(&path, m));
    path[1].pts[0] += 0.00001;
    try std.testing.expect(!clip.matches(&path, m));
    path[1].pts[0] = 5;
    path[1].verb = 1;
    try std.testing.expect(!clip.matches(&path, m));
    path[1].verb = 3;
    try std.testing.expect(!clip.matches(path[0..2], m));
    m[4] += 1;
    try std.testing.expect(!clip.matches(&path, m));
    m[4] -= 1;
    p[2] = 5;
    clip.capture(&v, &w);
    try std.testing.expect(!clip.pair(&v, &p, m, &shifted, 24, 24));
    w[2] = 20;
    clip.capture(&v, &w);
    try std.testing.expect(!clip.pair(&v, &p, m, &shifted, 21, 24));
    clip.capture(&v, &w);
    try std.testing.expect(!clip.pair(&v, &p, m, &p, 24, 24));
    clip.capture(&v, &w);
    p[6] = 0.001;
    try std.testing.expect(!clip.pair(&v, &p, m, &shifted, 24, 24));
    p[6] = 0;
    w[2] = 20.03124;
    p[2] = 5.01563;
    clip.capture(&v, &w);
    try std.testing.expect(!clip.pair(&v, &p, m, &shifted, 24, 24));
    try std.testing.expect(!clip.matches(&path, m));
}

test "compound clip requires the same contours, controls and fill" {
    const v = [_]f64{ 0, 4, 5, 0, 4, 5 };
    var p = [_]f64{ 2, 2, 5, 2, 5, 6, 2, 2, 7, 7, 8, 7, 8, 9, 7, 7 };
    const m = [_]f64{ 1, 0, 0, 1, 0, 0 };
    const Seg = struct { verb: u8, pts: [6]f64 = @splat(0) };
    var path = [_]Seg{
        .{ .verb = 0, .pts = .{ 2, 2, 0, 0, 0, 0 } },
        .{ .verb = 3, .pts = .{ 5, 2, 5, 6, 2, 2 } },
        .{ .verb = 4 },
        .{ .verb = 0, .pts = .{ 7, 7, 0, 0, 0, 0 } },
        .{ .verb = 3, .pts = .{ 8, 7, 8, 9, 7, 7 } },
        .{ .verb = 4 },
    };
    var clip = StaticInset{};
    clip.captureCompound(&v, &p);
    try std.testing.expect(clip.pair(&v, &p, m, &p, 10, 10));
    try std.testing.expect(clip.matches(&path, m));
    path[4].pts[0] += 0.01;
    try std.testing.expect(!clip.matches(&path, m));
    clip.captureCompound(&v, &p);
    var shifted = p;
    shifted[0] += 1;
    try std.testing.expect(clip.pair(&v, &p, m, &shifted, 10, 10));
    clip.captureCompound(&v, &p);
    p[12] += 0.01;
    try std.testing.expect(!clip.pair(&v, &p, m, &shifted, 10, 10));
    clip.captureCompound(v[0..3], p[0..8]);
    try std.testing.expect(clip.count == 0);
    clip.captureCompound(v[0..5], &p);
    try std.testing.expect(clip.count == 0);
}
