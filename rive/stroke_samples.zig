//! Centerline samples for cubic strokes. Each interval between
//! cuts has monotone tangent rotation of at most half a revolution.
const std = @import("std");
const Vec = @Vector(2, f64);
const Cubic = [4]Vec;

fn dot(a: Vec, b: Vec) f64 {
    return @reduce(.Add, a * b);
}

fn cross(a: Vec, b: Vec) f64 {
    return a[0] * b[1] - a[1] * b[0];
}

fn mul(a: Vec, s: f64) Vec {
    return a * @as(Vec, @splat(s));
}

fn unit(v: Vec) ?Vec {
    const len = @sqrt(dot(v, v));
    if (!std.math.isFinite(len) or len <= 1e-9) return null;
    return mul(v, 1 / len);
}

fn tangent(p: Cubic, t: f64) ?Vec {
    const u = 1 - t;
    // The one-sided tangent at a collapsed handle follows the middle edge.
    if ((t == 0 and @reduce(.And, p[0] == p[1])) or
        (t == 1 and @reduce(.And, p[2] == p[3]))) return unit(p[2] - p[1]);
    return unit(mul(p[1] - p[0], u * u) + mul(p[2] - p[1], 2 * u * t) + mul(p[3] - p[2], t * t));
}

const Cuts = struct {
    values: [4]f64 = .{ 0, 1, 1, 1 },
    count: usize = 1,

    fn add(self: *Cuts, t: f64) void {
        if (t > 0 and t < 1) {
            self.values[self.count] = t;
            self.count += 1;
        }
    }
};

// For P'/3 = e + 2at + bt², cross(P',P'') is proportional to
// cross(e,a) + cross(e,b)t + cross(a,b)t². With no real roots,
// the next tangent parallel to e bounds a half turn.
fn cuts(e: Vec, a: Vec, b: Vec) ?Cuts {
    const c0 = cross(e, a);
    const c1 = cross(e, b);
    const c2 = cross(a, b);
    const disc = c1 * c1 - 4 * c2 * c0;
    var result = Cuts{};
    if (!std.math.isFinite(disc)) return null;
    if (disc < 0) {
        if (c1 != 0) result.add(-2 * c0 / c1);
    } else if (c2 == 0) {
        if (c1 == 0) return null;
        result.add(-c0 / c1);
    } else {
        // A repeated interior root can be a cusp. Use the chord fallback.
        if (disc <= 1e-12 * c2 * c2) return null;
        const q = -0.5 * (c1 + std.math.copysign(@sqrt(disc), c1));
        const t0 = q / c2;
        const t1 = c0 / q;
        result.add(@min(t0, t1));
        result.add(@max(t0, t1));
    }
    return result;
}

pub const Sample = struct { point: Vec, direction: Vec };
pub const Samples = struct {
    // At most three spans, each limited to 64 parametric + 64 radial steps.
    buf: [385]Sample = undefined,
    len: usize = 0,

    pub fn build(self: *Samples, p: Cubic, scale: f64, half: f64) ?[]const Sample {
        return self.buildImpl(p, scale, half, null, false);
    }

    // Turn angles belong to the stroke's expansion space. For an anisotropic
    // transform, measure the two second differences separately in pixels.
    pub fn projected(self: *Samples, p: Cubic, scale: f64, half: f64, device: [6]f64) ?[]const Sample {
        return self.buildImpl(p, scale, half, device, false);
    }

    fn projectedLengthSquared(v: Vec, m: [6]f64) f64 {
        const w = Vec{ m[0] * v[0] + m[2] * v[1], m[1] * v[0] + m[3] * v[1] };
        return dot(w, w);
    }

    pub fn buildCurve(self: *Samples, p: Cubic, scale: f64, half: f64, allow_collapsed: bool) ?[]const Sample {
        return self.buildImpl(p, scale, half, null, allow_collapsed);
    }

    fn buildImpl(self: *Samples, p: Cubic, scale: f64, half: f64, device: ?[6]f64, allow_collapsed: bool) ?[]const Sample {
        self.len = 0;
        const e = p[1] - p[0];
        const a = p[2] - p[1] - e;
        const b = p[3] - p[2] - (p[2] - p[1]) - a;
        const breaks = if (allow_collapsed and (@reduce(.And, p[0] == p[1]) or @reduce(.And, p[2] == p[3]))) blk: {
            // Factoring out t or (1-t) leaves a linear direction field.
            // It turns monotonically unless the two vectors oppose.
            const start = tangent(p, 0) orelse return null;
            const end = tangent(p, 1) orelse return null;
            if (dot(start, end) <= -1 + 1e-9) return null;
            break :blk Cuts{};
        } else cuts(e, a, b) orelse return null;
        const radius = scale * half;
        if (!(radius > 0) or !std.math.isFinite(radius)) return null;
        // Chord sagitta at most a quarter device pixel.
        const max_angle = 2 * std.math.acos(@max(0, 1 - 0.25 / radius));
        if (!(max_angle > 0)) return null;
        for (0..breaks.count) |k| {
            const lo = breaks.values[k];
            const hi = breaks.values[k + 1];
            const d0 = a + mul(b, lo);
            const d1 = a + mul(b, hi);
            const bend = if (device) |m|
                (hi - lo) * (hi - lo) * @sqrt(@max(projectedLengthSquared(d0, m), projectedLengthSquared(d1, m)))
            else
                scale * (hi - lo) * (hi - lo) * @sqrt(@max(dot(d0, d0), dot(d1, d1)));
            const start = tangent(p, lo) orelse return null;
            const end = tangent(p, hi) orelse return null;
            const angle = std.math.acos(std.math.clamp(dot(start, end), -1, 1));
            const steps = @max(1, @ceil(@sqrt(3 * bend)));
            const radial = @max(1, @ceil(angle / max_angle));
            if (!(steps <= 64 and radial <= 64)) return null;
            const n: usize = @intFromFloat(steps);
            const r: usize = @intFromFloat(radial);
            var times: [128]f64 = undefined;
            for (0..n + 1) |i| times[i] = lo + (hi - lo) * @as(f64, @floatFromInt(i)) / steps;
            // Cosine decreases monotonically on this span. Insert the
            // equal-angle cuts among the uniform parameter samples.
            for (1..r) |i| {
                const target = @cos(angle * @as(f64, @floatFromInt(i)) / radial);
                var left = lo;
                var right = hi;
                for (0..36) |_| {
                    const mid = (left + right) * 0.5;
                    const dir = tangent(p, mid) orelse return null;
                    if (dot(start, dir) > target) left = mid else right = mid;
                }
                times[n + i] = left;
            }
            if (r > 1) std.mem.sort(f64, times[0 .. n + r], {}, std.sort.asc(f64));
            for (times[@intFromBool(k != 0) .. n + r]) |t| {
                const u = 1 - t;
                self.buf[self.len] = .{
                    .point = mul(p[0], u * u * u) + mul(p[1], 3 * u * u * t) + mul(p[2], 3 * u * t * t) + mul(p[3], t * t * t),
                    .direction = tangent(p, t) orelse return null,
                };
                self.len += 1;
            }
        }
        return self.buf[0..self.len];
    }
};

test "reversing tangent requires radial samples on both sides of inflection" {
    var s = Samples{};
    const p = Cubic{ .{ 0, 0 }, .{ -4, 1 }, .{ 44, -1 }, .{ 40, 0 } };
    const samples = s.build(p, 1, 1).?;
    try std.testing.expectEqual(@as(usize, 19), samples.len);
    try std.testing.expectEqual(p[0], samples[0].point);
    try std.testing.expectEqual(p[3], samples[samples.len - 1].point);
    for (samples[1..], samples[0 .. samples.len - 1]) |b, a| try std.testing.expect(dot(a.direction, b.direction) >= 0.125 - 1e-8);
}

test "reject degenerate tangents and excessive subdivisions" {
    var s = Samples{};
    try std.testing.expect(s.build(.{ .{ 0, 0 }, .{ 0, 0 }, .{ 1, 2 }, .{ 1, 3 } }, 1, 1) == null);
    try std.testing.expect(s.build(.{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 0 }, .{ 1, 0 } }, 1, 1) == null);
    try std.testing.expect(s.build(.{ .{ 0, 0 }, .{ 1, 0 }, .{ 2, 1 }, .{ 1, 2 } }, 1e9, 1) == null);
}

test "long convex turn splits at the opposite tangent" {
    const e = Vec{ 1, 0 };
    const a = Vec{ -3, 1 };
    const b = Vec{ 2, -4 };
    const parts = cuts(e, a, b).?;
    try std.testing.expectEqual(@as(usize, 2), parts.count);
    try std.testing.expectEqual(@as(f64, 0.5), parts.values[1]);
    const t = parts.values[1];
    const v = e + mul(a, 2 * t) + mul(b, t * t);
    try std.testing.expect(cross(e, v) == 0 and dot(e, v) < 0);
}

test "projected bend respects the compressed axis without changing endpoint directions" {
    const p = Cubic{ .{ 0, 0 }, .{ 4, 8 }, .{ 8, 7 }, .{ 12, 0 } };
    var a = Samples{};
    var b = Samples{};
    const full = a.build(p, 1, 2).?;
    const narrow = b.projected(p, 1, 2, .{ 1, 0, 0, 0.25, 45, -7 }).?;
    try std.testing.expect(narrow.len < full.len);
    try std.testing.expectEqual(full[0], narrow[0]);
    try std.testing.expectEqual(full[full.len - 1], narrow[narrow.len - 1]);
    const rotated = b.projected(p, 1, 2, .{ 0, 1, -1, 0, 0, 0 }).?;
    try std.testing.expectEqualSlices(Sample, full, rotated);
}

test "chain samples use limiting tangents but reject collapsed reversals" {
    var s = Samples{};
    const a = s.buildCurve(.{ .{ 0, 0 }, .{ 0, 0 }, .{ 0, 2 }, .{ 1, 3 } }, 1, 1, true).?;
    try std.testing.expectEqual(Vec{ 0, 1 }, a[0].direction);
    const b = s.buildCurve(.{ .{ 1, 3 }, .{ 0, 2 }, .{ 0, 0 }, .{ 0, 0 } }, 1, 1, true).?;
    try std.testing.expectEqual(Vec{ 0, -1 }, b[b.len - 1].direction);
    try std.testing.expect(s.buildCurve(.{ .{ 0, 0 }, .{ 0, 0 }, .{ 2, 0 }, .{ 1, 0 } }, 1, 1, true) == null);
}
