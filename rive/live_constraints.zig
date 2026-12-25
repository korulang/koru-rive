const std = @import("std");
const M = [6]f64;
const V = @Vector(2, f32);
fn scale(x: f32) V {
    return @splat(x);
}
fn len2(v: V) f32 {
    return @reduce(.Add, v * v);
}
fn same(a: V, b: V) bool {
    return @reduce(.And, a == b);
}
fn point(m: M, v: [2]f64) V {
    const x: f32 = @floatCast(v[0]);
    const y: f32 = @floatCast(v[1]);
    const a: @Vector(6, f32) = @floatCast(@as(@Vector(6, f64), m));
    return .{ a[0] * x + a[2] * y + a[4], a[1] * x + a[3] * y + a[5] };
}
pub fn distance(world: M, target: M, d: f64, mode: u64, strength: f64) M {
    const x = world[4] - target[4];
    const y = world[5] - target[5];
    const r = @sqrt(x * x + y * y);
    if (r < 0.001 or (mode == 0 and r < d) or (mode == 1 and r > d)) return world;
    var m = world;
    const change = (d / r - 1) * strength;
    m[4] += x * change;
    m[5] += y * change;
    return m;
}
const Sample = struct { pos: V, tan: V };
const Cubic = struct {
    p: V,
    q: V,
    r: V,
    s: V,
    a: V,
    b: V,
    c: V,
    fn init(p: V, q: V, r: V, s: V) Cubic {
        return .{ .p = p, .q = q, .r = r, .s = s, .a = s + scale(3) * (q - r) - p, .b = scale(3) * (r - scale(2) * q + p), .c = scale(3) * (q - p) };
    }
    fn at(c: Cubic, t: f32) V {
        const u = scale(t);
        return ((c.a * u + c.b) * u + c.c) * u + c.p;
    }
    fn sample(c: Cubic, t: f32) Sample {
        if (t == 0) return .{ .pos = c.p, .tan = (if (!same(c.p, c.q)) c.q else if (!same(c.p, c.r)) c.r else c.s) - c.p };
        if (t == 1) return .{ .pos = c.s, .tan = c.s - (if (!same(c.s, c.r)) c.r else if (!same(c.s, c.q)) c.q else c.p) };
        const u = scale(t);
        return .{ .pos = c.at(t), .tan = (scale(3) * c.a * u + scale(2) * c.b) * u + c.c };
    }
    // Wang's cubic bound at ContourMeasure's 0.5 unit tolerance.
    fn steps(c: Cubic) usize {
        const m = @max(len2(c.p - scale(2) * c.q + c.r), len2(c.q - scale(2) * c.r + c.s));
        return @intFromFloat(@min(100, @ceil(@sqrt(@sqrt(m * 2.25)))));
    }
};
const Segment = struct { start: f32, end: f32, t0: f32, t1: f32, curve: ?Cubic, p: V, q: V };
pub fn Measure(comptime cap: usize) type {
    return struct {
        data: [cap]Segment = undefined,
        n: usize = 0,
        total: f32 = 0,
        fn add(self: *@This(), p: V, q: V, curve: ?Cubic, t0: f32, t1: f32) void {
            const end = self.total + @sqrt(len2(q - p));
            if (end <= self.total) return;
            self.data[self.n] = .{ .start = self.total, .end = end, .t0 = t0, .t1 = t1, .curve = curve, .p = p, .q = q };
            self.total = end;
            self.n += 1;
        }
        pub fn build(world: M, verbs: []const u8, points: []const [2]f64) @This() {
            var result: @This() = .{};
            var i: usize = 0;
            var p: V = @splat(0);
            var first = p;
            for (verbs) |verb| switch (verb) {
                0 => {
                    p = point(world, points[i]);
                    first = p;
                    i += 1;
                },
                1, 5 => {
                    const q = if (verb == 5) first else point(world, points[i]);
                    if (verb == 1) i += 1;
                    result.add(p, q, null, 0, 1);
                    p = q;
                },
                4 => {
                    const c = Cubic.init(p, point(world, points[i]), point(world, points[i + 1]), point(world, points[i + 2]));
                    i += 3;
                    const n = c.steps();
                    if (n > 0) {
                        const dt = 1.0 / @as(f32, @floatFromInt(n));
                        var t: f32 = 0;
                        for (0..n) |j| {
                            const next = if (j + 1 == n) 1 else t + dt;
                            const q = if (j + 1 == n) c.s else c.at(next);
                            result.add(p, q, c, t, next);
                            t = next;
                            p = q;
                        }
                    }
                    p = c.s;
                },
                else => unreachable,
            };
            return result;
        }
        pub fn follow(self: *const @This(), world: M, target: M, start: f64, end: f64, offset: f64, index: usize, count: usize, orient: bool, strength: f64, shift: [2]f64) M {
            if (self.n == 0) return world;
            const lo: f32 = @floatCast(start);
            const step = if (count <= 1) 0 else (@as(f32, @floatCast(end)) - lo) / @as(f32, @floatFromInt(count - 1));
            const distance_pct = lo + @as(f32, @floatCast(offset)) + step * @as(f32, @floatFromInt(index));
            var f = @rem(distance_pct, 1.0);
            if (f < 0) f += 1;
            if (distance_pct != 0 and f == 0) f = 1;
            const d = f * self.total;
            var left: usize = 0;
            var right = self.n - 1;
            while (left < right) {
                const mid = (left + right) / 2;
                if (self.data[mid].end < d) left = mid + 1 else right = mid;
            }
            const seg = &self.data[left];
            const ratio = (d - seg.start) / (seg.end - seg.start);
            const hit = if (seg.curve) |c| c.sample(seg.t0 + (seg.t1 - seg.t0) * ratio) else Sample{ .pos = seg.p + (seg.q - seg.p) * scale(ratio), .tan = seg.q - seg.p };
            var m = world;
            if (orient) {
                const a = std.math.atan2(target[1], target[0]);
                const b: f64 = std.math.atan2(hit.tan[1], hit.tan[0]);
                const theta = a + std.math.atan2(@sin(b - a), @cos(b - a)) * strength - std.math.atan2(m[1], m[0]);
                const co = @cos(theta);
                const si = @sin(theta);
                for ([_]usize{ 0, 2 }) |k| {
                    m[k] = world[k] * co - world[k + 1] * si;
                    m[k + 1] = world[k] * si + world[k + 1] * co;
                }
            }
            for (0..2) |k| m[4 + k] += (@as(f64, hit.pos[k]) + shift[k] - world[k + 4]) * strength;
            return m;
        }
    };
}
