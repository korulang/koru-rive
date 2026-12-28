//! Headless coverage for direct spike3 calls. Geometry stays local until paint.
//! Only the compiled tile backend retains geometry across frames.
const std = @import("std");
const vector = @import("vector_script.zig");
const Allocator = std.mem.Allocator;
const Color = [4]f32;
const clear: Color = @splat(0);
const full = ~@as(u64, 0);
const tile = 16;
const Mask = [tile * tile]u64;
const ClipTile = union(enum) { empty, solid, mixed: *const Mask };
const Point = @Vector(2, f64);
const Matrix = [6]f64;
const identity: Matrix = .{ 1, 0, 0, 1, 0, 0 };
pub const Segment = union(enum) { move: Point, line: Point, cubic: [3]Point, close };
const Image = @import("sw_image.zig");
pub const Paint = struct {
    texture: ?Image = null,
    rgba: [4]f64 = .{ 0, 0, 0, 0 },
    mode: i64 = 3,
    amount: f64 = 0,
    kind: i64 = -1,
    opacity: f64 = 1,
    start: Point = .{ 0, 0 },
    end: Point = .{ 0, 0 },
    rotation: f64 = 0,
    stops: []const f64 = &.{},
    inv: Matrix = identity,

    fn prepare(p: Paint, m: Matrix) Paint {
        if (p.kind == -1) return p;
        if (p.stops.len % 5 != 0) @panic("sw: malformed gradient stops");
        var result = p;
        var placement = m;
        if (p.kind == 2) {
            const c = @cos(p.rotation);
            const s = @sin(p.rotation);
            const x = p.end[0];
            const y = p.end[1];
            if (x == 0 or y == 0) result.opacity = 0;
            placement = compose(m, .{ c * x, s * x, -s * y, c * y, p.start[0], p.start[1] });
        }
        result.inv = inverse(placement) orelse identity;
        return result;
    }

    fn sample(p: *const Paint, pos: Point) [4]f64 {
        if (p.texture) |im| {
            const uv = map(p.inv, pos);
            return im.sample(uv[0], uv[1], p.opacity);
        }
        if (p.kind == -1) return p.rgba;
        if (p.stops.len == 0) return @splat(0);
        const local = map(p.inv, pos);
        const d = p.end - p.start;
        const q = local - p.start;
        const len2 = @reduce(.Add, d * d);
        const t = std.math.clamp(switch (p.kind) {
            0 => if (len2 > 1e-12) @reduce(.Add, q * d) / len2 else 0,
            1 => if (len2 > 1e-18) @sqrt(@reduce(.Add, q * q) / len2) else 0,
            2 => @mod(std.math.atan2(local[1], local[0]) / std.math.tau, 1.0),
            else => @panic("sw: invalid gradient kind"),
        }, 0, 1);
        var stops = p.stops;
        while (stops.len >= 10 and stops[9] < t) stops = stops[5..];
        var c = stops[0..4].*;
        if (stops.len >= 10 and stops[9] > stops[4]) {
            const u = std.math.clamp((t - stops[4]) / (stops[9] - stops[4]), 0, 1);
            for (&c, 0..) |*v, i| v.* += u * (stops[i + 5] - v.*);
        }
        c[3] *= p.opacity;
        return c;
    }
};

const Pixel = struct {
    base: Color = clear,
    samples: ?*[64]Color = null,

    fn paint(p: *Pixel, mask: u64, src: [4]f64, mode: i64, amount: f64, alloc: Allocator) void {
        const over = @import("sw_blend.zig").compose;
        if (mask == 0 or src[3] == 0) return;
        if (mask == full and p.samples == null) return over(&p.base, src, mode, amount);
        if (p.samples == null) {
            p.samples = alloc.create([64]Color) catch @panic("sw: sample storage exhausted");
            p.samples.?.* = @splat(p.base);
        }
        var bits = mask;
        while (bits != 0) : (bits &= bits - 1) over(&p.samples.?[@ctz(bits)], src, mode, amount);
    }

    fn bytes(p: Pixel) [4]u8 {
        var rgba = p.base;
        if (p.samples) |samples| {
            rgba = clear;
            for (samples) |sample| {
                for (0..4) |i| rgba[i] += sample[i] / 64;
            }
        }
        if (rgba[3] == 0) return @splat(0);
        var result: [4]u8 = undefined;
        for (0..4) |i| {
            const v = if (i == 3) rgba[i] else rgba[i] / rgba[3];
            result[i] = @intFromFloat(nearest(@as(f64, std.math.clamp(v, 0, 1)) * 255));
        }
        return result;
    }
};

fn nearest(x: f64) f64 {
    const lo = @floor(x);
    return if (x - lo == 0.5 and @mod(lo, 2) == 0) lo else @round(x);
}
fn map(m: Matrix, p: Point) Point {
    return .{ m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5] };
}
fn compose(m: Matrix, n: Matrix) Matrix {
    const t = map(m, .{ n[4], n[5] });
    return .{ m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3], t[0], t[1] };
}

const Fixed = [2]i64;
fn fixed(p: Point) Fixed {
    var out: Fixed = undefined;
    for (0..2) |i| {
        if (!std.math.isFinite(p[i]) or @abs(p[i]) > 1e9) @panic("sw: coordinate outside fixed range");
        out[i] = @intFromFloat(nearest(p[i] * 4096));
    }
    return out;
}
pub const Edge = struct { a: Fixed, b: Fixed, delta: i32 };
const Cross = struct {
    x: usize,
    delta: i32,
    fn less(_: void, a: Cross, b: Cross) bool {
        return a.x < b.x;
    }
};

const Geometry = struct {
    alloc: Allocator,
    edges: std.ArrayList(Edge) = .empty,

    fn nearChord(p: Point, a: Point, b: Point) bool {
        const d = b - a;
        const len = @reduce(.Add, d * d);
        const t = if (len == 0) 0 else std.math.clamp(@reduce(.Add, (p - a) * d) / len, 0, 1);
        const err = p - (a + d * @as(Point, @splat(t)));
        return @reduce(.Add, err * err) <= 1.0 / 4096.0;
    }

    fn curve(g: *Geometry, a: Point, b: Point, c: Point, d: Point, depth: u8) void {
        if (nearChord(b, a, d) and nearChord(c, a, d)) return g.line(a, d);
        if (depth == 24) @panic("sw: cubic subdivision limit");
        const half: Point = @splat(0.5);
        const ab = (a + b) * half;
        const bc = (b + c) * half;
        const cd = (c + d) * half;
        const left = (ab + bc) * half;
        const right = (bc + cd) * half;
        const mid = (left + right) * half;
        g.curve(a, ab, left, mid, depth + 1);
        g.curve(mid, right, cd, d, depth + 1);
    }

    fn line(g: *Geometry, a: Point, b: Point) void {
        g.fixedLine(fixed(a), fixed(b));
    }

    fn fixedLine(g: *Geometry, p: Fixed, q: Fixed) void {
        if (p[1] == q[1]) return;
        const up = p[1] < q[1];
        g.edges.append(g.alloc, .{ .a = if (up) p else q, .b = if (up) q else p, .delta = if (up) 1 else -1 }) catch unreachable;
    }

    // Each event is the first sample center >= the exact crossing. All
    // crossings in one inter-sample gap can be accumulated in any order.
    fn scan(g: *const Geometry, row: []u64, y: usize, odd: bool, scratch: []Cross) void {
        @memset(row, 0);
        for (0..8) |sy| {
            const fy: i64 = @intCast(y * 4096 + sy * 512 + 256);
            var count: usize = 0;
            for (g.edges.items) |e| {
                if (fy < e.a[1] or fy >= e.b[1]) continue;
                const dy: i128 = e.b[1] - e.a[1];
                const num = (e.a[0] - 256) * dy + @as(i128, fy - e.a[1]) * (e.b[0] - e.a[0]);
                const x = -@divFloor(-num, dy * 512);
                scratch[count] = .{ .x = @intCast(std.math.clamp(x, 0, @as(i128, row.len * 8))), .delta = e.delta };
                count += 1;
            }
            std.mem.sort(Cross, scratch[0..count], {}, Cross.less);
            var winding: i64 = 0;
            var from: usize = 0;
            for (scratch[0..count]) |c| {
                if (if (odd) winding & 1 != 0 else winding != 0) {
                    while (from < c.x) {
                        const end = @min(c.x, from / 8 * 8 + 8);
                        const bits = (@as(u64, 1) << @intCast(end - from)) - 1;
                        row[from / 8] |= bits << @intCast(sy * 8 + from % 8);
                        from = end;
                    }
                }
                winding += c.delta;
                from = c.x;
            }
            if (winding != 0) @panic("sw: unbalanced edge crossings");
        }
    }
};

fn inverse(m: Matrix) ?Matrix {
    const det = m[0] * m[3] - m[1] * m[2];
    if (det == 0) return null;
    return .{ m[3] / det, -m[1] / det, -m[2] / det, m[0] / det, (m[2] * m[5] - m[3] * m[4]) / det, (m[1] * m[4] - m[0] * m[5]) / det };
}

fn scale(v: Point, s: f64) Point {
    return v * @as(Point, @splat(s));
}
fn cross(a: Point, b: Point) f64 {
    return a[0] * b[1] - a[1] * b[0];
}
fn normal(u: Point, h: f64) Point {
    return .{ u[1] * h, -u[0] * h };
}

// Expand in the width basis. Consistent triangle winding turns the existing
// nonzero scan into a union, including retraced edges and crossing contours.
const Stroke = struct {
    geo: *Geometry,
    basis: Matrix,
    half: f64,
    join: i64,
    cap: i64,

    fn triangle(s: Stroke, a: Point, b: Point, c: Point) void {
        const p = map(s.basis, a);
        const q = map(s.basis, b);
        const r = map(s.basis, c);
        const forward = cross(q - p, r - p) > 0;
        const u = if (forward) q else r;
        const v = if (forward) r else q;
        s.geo.line(p, u);
        s.geo.line(u, v);
        s.geo.line(v, p);
    }
    fn disc(s: Stroke, p: Point) void {
        const m = s.basis;
        const radius = s.half * @sqrt(m[0] * m[0] + m[1] * m[1] + m[2] * m[2] + m[3] * m[3]);
        // Sagitta <= r * angle^2 / 8. Keep the four extrema exact.
        const quarters = @max(2, @ceil(std.math.pi * @sqrt(2 * radius)));
        if (quarters > 16384) @panic("sw: round stroke subdivision limit");
        const count: usize = @intFromFloat(4 * quarters);
        const delta = std.math.tau / @as(f64, @floatFromInt(count));
        const start = p + Point{ s.half, 0 };
        var prev = start;
        for (1..count) |i| {
            const angle = delta * @as(f64, @floatFromInt(i));
            const next = p + scale(.{ @cos(angle), @sin(angle) }, s.half);
            s.triangle(p, prev, next);
            prev = next;
        }
        s.triangle(p, prev, start);
    }
    fn corner(s: Stroke, p: Point, prev: Point, next: Point) void {
        if (s.join == 1) return s.disc(p);
        const turn = cross(prev, next);
        if (turn == 0) return;
        const side = if (turn > 0) s.half else -s.half;
        const a = normal(prev, side);
        const b = normal(next, side);
        s.triangle(p, p + a, p + b);
        // Match Metal strokeJoin's four-half-width miter limit.
        const denom = 1 + @reduce(.Add, prev * next);
        if (s.join == 0 and denom >= 0.125)
            s.triangle(p + a, p + scale(a + b, 1 / denom), p + b);
    }
    const Chain = struct {
        style: Stroke,
        start: Point,
        cur: Point,
        first: ?Point = null,
        last: Point = undefined,

        fn strip(c: *Chain, p: Point, u: Point, q: Point, v: Point) void {
            const s = c.style;
            const a = normal(u, s.half);
            const b = normal(v, s.half);
            s.triangle(p + a, p - a, q + b);
            s.triangle(p - a, q + b, q - b);
        }
        fn begin(c: *Chain, u: Point) void {
            if (c.first == null) c.first = u else if (@reduce(.Add, c.last * u) < 1 - 1e-14) c.style.corner(c.cur, c.last, u);
        }
        fn line(c: *Chain, q: Point) void {
            const d = q - c.cur;
            const len = @sqrt(@reduce(.Add, d * d));
            if (len == 0) return;
            const u = scale(d, 1 / len);
            c.begin(u);
            c.strip(c.cur, u, q, u);
            c.cur = q;
            c.last = u;
        }
        fn curve(c: *Chain, b: Point, d: Point, q: Point, depth: u8) void {
            const m = c.style.basis;
            const a = c.cur;
            const size = @sqrt(m[0] * m[0] + m[1] * m[1] + m[2] * m[2] + m[3] * m[3]);
            // Tighten the sampler's 1/4 pixel sagitta to 1/64 here.
            var buf = @import("stroke_samples.zig").Samples{};
            if (buf.buildCurve(.{ a, b, d, q }, size * 16, c.style.half, true)) |samples| {
                c.begin(samples[0].direction);
                for (samples[0 .. samples.len - 1], samples[1..]) |p, r| c.strip(p.point, p.direction, r.point, r.direction);
                c.cur = q;
                c.last = samples[samples.len - 1].direction;
                return;
            }
            // Collinear curves, reversals and spans exceeding sample capacity.
            if (Geometry.nearChord(map(m, b), map(m, a), map(m, q)) and Geometry.nearChord(map(m, d), map(m, a), map(m, q))) return c.line(q);
            if (depth == 24) @panic("sw: cubic stroke subdivision limit");
            const ab = scale(a + b, 0.5);
            const bd = scale(b + d, 0.5);
            const dq = scale(d + q, 0.5);
            const l = scale(ab + bd, 0.5);
            const r = scale(bd + dq, 0.5);
            c.curve(ab, l, scale(l + r, 0.5), depth + 1);
            c.curve(r, dq, q, depth + 1);
        }
        fn finish(c: *Chain, closed: bool) void {
            const first = c.first orelse return;
            const s = c.style;
            if (closed) {
                c.line(c.start);
                s.corner(c.start, c.last, first);
            } else if (s.cap == 1) {
                s.disc(c.start);
                s.disc(c.cur);
            } else if (s.cap == 2) {
                c.strip(c.start - scale(first, s.half), first, c.start, first);
                c.strip(c.cur, c.last, c.cur + scale(c.last, s.half), c.last);
            }
            c.first = null;
        }
    };
    fn expand(s: Stroke, path: []const Segment, measure: Matrix) void {
        var chain: ?Chain = null;
        for (path) |seg| switch (seg) {
            .move => |p| {
                if (chain) |*c| c.finish(false);
                const q = map(measure, p);
                chain = .{ .style = s, .start = q, .cur = q };
            },
            .line => |p| chain.?.line(map(measure, p)),
            .cubic => |p| chain.?.curve(map(measure, p[0]), map(measure, p[1]), map(measure, p[2]), 0),
            .close => if (chain) |*c| c.finish(true),
        };
        if (chain) |*c| c.finish(false);
    }
};

pub fn verifyMask(edges: []Edge, x: usize, y: usize, odd: bool, actual: *const Mask) void {
    const a = std.heap.page_allocator;
    const g = Geometry{ .alloc = a, .edges = .{ .items = edges, .capacity = edges.len } };
    const row = a.alloc(u64, x + 16) catch unreachable;
    defer a.free(row);
    const scratch = a.alloc(Cross, edges.len) catch unreachable;
    defer a.free(scratch);
    for (0..16) |i| {
        g.scan(row, y + i, odd, scratch);
        for (row[x..], 0..) |bits, j| if (bits != actual[i * 16 + j]) std.debug.panic("mask mismatch {},{} {x} vs {x}", .{ x + j, y + i, bits, actual[i * 16 + j] });
    }
}

// One bounded store for the current compiled layout. A slot identifies
// the producer, not its live inputs. Compare the actual path and matrices
// before reusing device edges, even for compiler-proven fixed masks.
const Placement = struct {
    matrix: Matrix,
    measure: Matrix = identity,
    width: f64 = 0,
    join: i64 = 0,
    cap: i64 = 0,
};
const Memo = struct {
    pool: *GeometryStore,
    tile_edges: ?@import("tile_plan.zig").PackedEdges = null,
    path: ?[]const Segment = null,
    placement: Placement = undefined,
    edges: []const Edge = &.{},

    local: ?Local = null,
    attempted: bool = false,
    translated: bool = false,

    // Store local vertices, including horizontal segments. A new transform
    // can change orientation, and quantization can create or remove edges.
    const Vertex = struct { p: Point, move: bool, midpoint: bool };
    const Local = struct {
        alloc: Allocator,
        budget: usize,
        vertices: std.ArrayList(Vertex) = .empty,
        accepted: f64 = 0,
        rejected: f64 = std.math.inf(f64),
        bound: f64 = 0,

        fn add(self: *Local, p: Point, move: bool, midpoint: bool) !void {
            if (self.vertices.items.len >= self.budget / @sizeOf(Vertex)) return error.Full;
            try self.vertices.append(self.alloc, .{ .p = p, .move = move, .midpoint = midpoint });
        }

        fn distance(p: Point, a: Point, b: Point) f64 {
            const d = b - a;
            const len = @reduce(.Add, d * d);
            const t = if (len == 0) 0 else std.math.clamp(@reduce(.Add, (p - a) * d) / len, 0, 1);
            const err = p - (a + d * @as(Point, @splat(t)));
            return @sqrt(@reduce(.Add, err * err));
        }

        fn subdivide(self: *Local, m: Matrix, a: Point, b: Point, c: Point, d: Point, mid: bool, depth: u8) !void {
            const err = @max(distance(b, a, d), distance(c, a, d));
            const x = map(m, a);
            const y = map(m, d);
            if (Geometry.nearChord(map(m, b), x, y) and Geometry.nearChord(map(m, c), x, y)) {
                self.accepted = @max(self.accepted, err);
                return self.add(d, false, mid);
            }
            if (depth == 24) return error.Deep;
            self.rejected = @min(self.rejected, err);
            const half: Point = @splat(0.5);
            const ab = (a + b) * half;
            const bc = (b + c) * half;
            const cd = (c + d) * half;
            const l = (ab + bc) * half;
            const r = (bc + cd) * half;
            const split = (l + r) * half;
            try self.subdivide(m, a, ab, l, split, true, depth + 1);
            try self.subdivide(m, split, r, cd, d, mid, depth + 1);
        }

        fn build(self: *Local, path: []const Segment, m: Matrix) !void {
            var start: ?Point = null;
            var cur: Point = undefined;
            for (path) |seg| {
                switch (seg) {
                    .move => |p| {
                        if (start) |s| try self.add(s, false, false);
                        start = p;
                        cur = p;
                        try self.add(p, true, false);
                    },
                    .line => |p| {
                        cur = p;
                        try self.add(p, false, false);
                    },
                    .close => {
                        cur = start.?;
                        try self.add(cur, false, false);
                    },
                    .cubic => |p| {
                        for (p) |q| self.bound = @max(self.bound, @reduce(.Max, @abs(q)));
                        try self.subdivide(m, cur, p[0], p[1], p[2], false, 0);
                        cur = p[2];
                    },
                }
                self.bound = @max(self.bound, @reduce(.Max, @abs(cur)));
            }
            if (start) |s| try self.add(s, false, false);
        }

        fn squared(x: f64) f64 {
            return x * x;
        }

        fn valid(self: *const Local, m: Matrix) bool {
            // Singular values bound distances to finite chords, including
            // projections past either endpoint. Require all leaves to pass
            // AND every internal node to fail the 1/64 device-space test.
            const a = @sqrt(squared(m[0] + m[3]) + squared(m[1] - m[2]));
            const b = @sqrt(squared(m[0] - m[3]) + squared(m[1] + m[2]));
            const hi = (a + b) * 0.5;
            const lo = @abs(a - b) * 0.5;
            // Keep a generous guard for binary64 arithmetic. At this bound
            // one coordinate ulp is <= 2^-38, with <= 72 midpoint averages
            // on any leaf. Reject large intermediates and ambiguous cases.
            if (!(self.bound <= 16384 and hi <= 16 and self.bound * 2 * hi + @max(@abs(m[4]), @abs(m[5])) <= 16384)) return false;
            return self.accepted * hi < 1.0 / 64.0 - 1e-7 and self.rejected * lo > 1.0 / 64.0 + 1e-7;
        }

        fn replay(self: *const Local, geo: *Geometry, m: Matrix) bool {
            if (!self.valid(m)) return false;
            geo.edges.ensureTotalCapacity(geo.alloc, self.vertices.items.len) catch unreachable;
            var last: Fixed = undefined;
            for (self.vertices.items) |v| {
                const q = map(m, v.p);
                const p = fixed(q);
                // Device-first subdivision and mapping a local midpoint
                // differ in rounding order. Never guess across a Q12 tie.
                if (v.midpoint) {
                    for (0..2) |axis| if (@abs(q[axis] * 4096 - @as(f64, @floatFromInt(p[axis]))) >= 0.5 - 1e-4) return false;
                }
                if (!v.move) geo.fixedLine(last, p);
                last = p;
            }
            return true;
        }
    };

    fn replay(self: *Memo, geo: *Geometry, m: Matrix) bool {
        // A stable linear part can be folded into the cached path. In
        // that coordinate system translation has unit singular values,
        // even when the original placement was strongly anisotropic.
        const same_linear = std.mem.eql(f64, self.placement.matrix[0..4], m[0..4]);
        if (!self.attempted) self.translated = same_linear;
        if (self.translated and !same_linear) return false;
        const placement = if (self.translated) Matrix{ 1, 0, 0, 1, m[4], m[5] } else m;
        if (!self.attempted) {
            self.attempted = true;
            var local = Local{ .alloc = geo.alloc, .budget = self.pool.space };
            var path = self.path.?;
            if (self.translated) {
                const linear = Matrix{ m[0], m[1], m[2], m[3], 0, 0 };
                const mapped = geo.alloc.alloc(Segment, path.len) catch unreachable;
                for (path, mapped) |seg, *out| out.* = switch (seg) {
                    .move => |p| .{ .move = map(linear, p) },
                    .line => |p| .{ .line = map(linear, p) },
                    .cubic => |p| .{ .cubic = .{ map(linear, p[0]), map(linear, p[1]), map(linear, p[2]) } },
                    .close => .close,
                };
                path = mapped;
            }
            local.build(path, placement) catch return false;
            const bytes = std.mem.sliceAsBytes(local.vertices.items).len;
            if (bytes > self.pool.space) return false;
            self.pool.space -= bytes;
            local.vertices = .fromOwnedSlice(self.pool.store.allocator().dupe(Vertex, local.vertices.items) catch unreachable);
            local.alloc = self.pool.store.allocator();
            self.local = local;
        }
        if (self.local) |*local| return local.replay(geo, placement);
        return false;
    }

    fn matches(self: *const Memo, path: []const Segment) bool {
        const prior = self.path orelse return false;
        if (prior.len != path.len) return false;
        for (prior, path) |a, b| if (!std.meta.eql(a, b)) return false;
        return true;
    }

    fn remember(self: *Memo, path: []const Segment, placement: Placement, edges: []const Edge) void {
        if (self.path != null) return;
        const bytes = std.mem.sliceAsBytes(path).len + std.mem.sliceAsBytes(edges).len;
        if (bytes > self.pool.space) return;
        self.pool.space -= bytes;
        self.path = self.pool.store.allocator().dupe(Segment, path) catch unreachable;
        self.placement = placement;
        self.edges = self.pool.store.allocator().dupe(Edge, edges) catch unreachable;
    }
};
const Slot = @import("tile_plan.zig").Slot;
pub const GeometryStore = struct {
    layout_owner: ?[*]const Slot = null,
    store: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    space: usize = 0,
    entries: []Memo = &.{},
};

fn geometryMemo(f: *Frame) ?*Memo {
    if (f.outer > 0 or f.exclusion) return null;
    const plan = f.plan orelse return null;
    const slots = plan.layout orelse return null;
    const pool = &plan.history.geometry;
    if (pool.layout_owner != slots.ptr) {
        plan.invalidateMemoMasks();
        _ = pool.store.reset(.free_all);
        pool.space = 32 * 1024 * 1024;
        pool.entries = pool.store.allocator().alloc(Memo, slots.len) catch unreachable;
        @memset(pool.entries, .{ .pool = pool });
        pool.layout_owner = slots.ptr;
    }
    return &pool.entries[plan.shapes.items.len];
}

const gaussian = @import("gaussian.zig");
pub const Frame = struct {
    kernels: []const gaussian.Entry = &.{},
    outer: f64 = 0,
    inner_strength: f64 = 0,
    exclusion: bool = false,
    soft: std.ArrayList(struct { depth: usize, mask: []const f64 }) = .empty,

    plan: ?*@import("tile_plan.zig").Plan = null,
    stroke_base: ?Matrix = null,
    alloc: Allocator,
    width: usize,
    height: usize,
    pixels: []Pixel,
    transforms: std.ArrayList(Matrix) = .empty,
    clips: std.ArrayList([]ClipTile) = .empty,
    path: std.ArrayList(Segment) = .empty,
    painted: bool = false,

    fn blurred(f: *Frame, geo: *Geometry, odd: bool, amount: f64) []f64 {
        const m = f.stroke_base orelse f.ctm();
        const strength = amount * @sqrt(@max(m[0] * m[0] + m[1] * m[1], m[2] * m[2] + m[3] * m[3]));
        const k = for (f.kernels) |entry| {
            if (entry.strength == strength) break entry.weights;
        } else gaussian.live(geo.alloc, strength);
        const r = k.len / 2;
        const stride = f.width + 2 * r;
        const rows = f.height + 2 * r;
        const input = geo.alloc.alloc(f64, stride * rows) catch unreachable;
        const scanline = geo.alloc.alloc(u64, stride) catch unreachable;
        const events = geo.alloc.alloc(Cross, geo.edges.items.len) catch unreachable;
        // Include off-screen geometry in the halo before viewport cropping.
        const pad: i64 = @intCast(r * 4096);
        for (geo.edges.items) |*e| {
            for (0..2) |i| {
                e.a[i] += pad;
                e.b[i] += pad;
            }
        }
        for (0..rows) |y| {
            geo.scan(scanline, y, odd, events);
            for (input[y * stride ..][0..stride], scanline) |*d, b| d.* = @as(f64, @floatFromInt(@popCount(b))) / 64;
        }
        const blur_mask = gaussian.filter(true, f.alloc, input, f.width, f.height, k);
        if (f.exclusion) {
            for (blur_mask) |*v| v.* = 1 - v.*;
        }
        return blur_mask;
    }

    // Keep cubic commands through contour measurement. The world width
    // basis is consumed later by strokePaint, even across chained cuts.
    pub fn effect(f: *Frame, comptime trim: type, cut: vector.Cut) void {
        const measure = if (f.stroke_base) |base| compose(inverse(base) orelse return, f.ctm()) else identity;
        const back = inverse(measure) orelse return;
        const input = f.alloc.alloc(vector.Command, f.path.items.len) catch unreachable;
        for (input, f.path.items) |*cmd, seg| cmd.* = switch (seg) {
            .move => |p| .{ .move = map(measure, p) },
            .line => |p| .{ .line = map(measure, p) },
            .cubic => |p| .{ .cubic = .{ map(measure, p[0]), map(measure, p[1]), map(measure, p[2]) } },
            .close => .close,
        };
        const output = vector.cutPath(trim, f.alloc, input, cut) catch @panic("sw: path effect allocation");
        f.painted = false;
        f.path.clearRetainingCapacity();
        for (output) |cmd| f.path.append(f.alloc, switch (cmd) {
            .move => |p| .{ .move = map(back, p) },
            .line => |p| .{ .line = map(back, p) },
            .cubic => |p| .{ .cubic = .{ map(back, p[0]), map(back, p[1]), map(back, p[2]) } },
            .close => .close,
        }) catch unreachable;
    }

    pub fn numberRun(f: *Frame, run: @import("binding.zig").Run) void {
        var x = run.x;
        for (run.bytes, 0..) |_, i| {
            const glyph = run.glyph(i) orelse continue;
            var k: usize = 0;
            for (glyph.verbs) |v| {
                const n: usize = switch (v) {
                    0, 1 => 2,
                    4 => 6,
                    5 => 0,
                    else => @panic("sw: unknown glyph verb"),
                };
                if (k + n > glyph.coords.len) @panic("sw: missing glyph points");
                const p = glyph.coords[k..];
                switch (v) {
                    0 => f.move(x + p[0], p[1]),
                    1 => f.line(x + p[0], p[1]),
                    4 => f.cubic(x + p[0], p[1], x + p[2], p[3], x + p[4], p[5]),
                    else => f.close(),
                }
                k += n;
            }
            if (k != glyph.coords.len) @panic("sw: unused glyph points");
            x += run.step(glyph, i);
        }
    }

    pub fn worldStroke(f: *Frame, base: Matrix) void {
        const stack = f.transforms.items;
        f.stroke_base = if (stack.len > 1) compose(stack[stack.len - 2], base) else base;
    }

    pub fn stroke(f: *Frame, rgba: [4]f64, width: f64, join: i64, cap: i64) void {
        f.strokePaint(.{ .rgba = rgba }, width, join, cap);
    }

    // A collapsed draw has an empty footprint but still owns its slot
    // in the compiler's ordinal and ancestry table.
    fn emptyDraw(f: *Frame) void {
        if (f.plan) |p| p.emit(&.{}, false, [1]Paint{.{}}, false);
    }

    pub fn strokePaint(f: *Frame, paint: Paint, width: f64, join: i64, cap: i64) void {
        defer f.stroke_base = null;
        f.painted = true;
        if (width <= 0) return f.emptyDraw();
        if (join < 0 or join > 2 or cap < 0 or cap > 2) @panic("sw: unknown stroke style");
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        var geo = Geometry{ .alloc = tmp.allocator() };
        const basis = f.stroke_base orelse f.ctm();
        const measure = if (f.stroke_base != null) compose(inverse(basis) orelse return f.emptyDraw(), f.ctm()) else identity;
        const placement = Placement{ .matrix = basis, .measure = measure, .width = width, .join = join, .cap = cap };
        const memo = geometryMemo(f);
        if (memo) |entry| {
            if (entry.matches(f.path.items) and std.meta.eql(entry.placement, placement))
                return f.plan.?.emitMemo(entry.pool.store.allocator(), &entry.tile_edges, entry.edges, false, [1]Paint{paint.prepare(f.ctm())}, false);
        }
        const style = Stroke{ .geo = &geo, .basis = basis, .half = width / 2, .join = join, .cap = cap };
        style.expand(f.path.items, measure);
        if (memo) |entry| entry.remember(f.path.items, placement, geo.edges.items);
        f.cover(&geo, false, [1]Paint{paint.prepare(f.ctm())}, false);
    }

    pub fn init(alloc: Allocator, w: usize, h: usize) Frame {
        if (w == 0 or h == 0 or w > 8192 or h > 8192) @panic("sw: invalid dimensions");
        const pixels = alloc.alloc(Pixel, w * h) catch @panic("sw: framebuffer allocation failed");
        @memset(pixels, .{});
        return .{ .alloc = alloc, .width = w, .height = h, .pixels = pixels };
    }
    fn ctm(f: *Frame) Matrix {
        return f.transforms.getLastOrNull() orelse identity;
    }
    pub fn push(f: *Frame, m: Matrix) void {
        f.transforms.append(f.alloc, compose(f.ctm(), m)) catch unreachable;
    }
    pub fn pop(f: *Frame) void {
        _ = f.transforms.pop() orelse @panic("sw: transform.pop underflow");
    }
    pub fn move(f: *Frame, x: f64, y: f64) void {
        if (f.painted) f.path.clearRetainingCapacity();
        f.painted = false;
        f.path.append(f.alloc, .{ .move = .{ x, y } }) catch unreachable;
    }
    pub fn line(f: *Frame, x: f64, y: f64) void {
        f.path.append(f.alloc, .{ .line = .{ x, y } }) catch unreachable;
    }
    pub fn cubic(f: *Frame, x1: f64, y1: f64, x2: f64, y2: f64, x: f64, y: f64) void {
        f.path.append(f.alloc, .{ .cubic = .{ .{ x1, y1 }, .{ x2, y2 }, .{ x, y } } }) catch unreachable;
    }

    // The compiler supplies skin-world bind positions. Four byte weights
    // select affine transforms, including the identity in slot zero.
    pub const Mesh = struct {
        bones: []const f64,
        verts: []const f64,
        indices: []const i64,
        weights: []const f64,
        triangles: []const i64,

        fn deform(mesh: Mesh, alloc: Allocator) []Point {
            const count = mesh.verts.len / 2;
            if (mesh.verts.len % 2 != 0 or mesh.bones.len % 6 != 0 or mesh.indices.len != 4 * count or
                mesh.weights.len != 4 * count or mesh.triangles.len % 3 != 0) @panic("sw: malformed mesh");
            const points = alloc.alloc(Point, count) catch unreachable;
            for (points, 0..) |*p, i| {
                var m: Matrix = @splat(0);
                for (i * 4..i * 4 + 4) |k| {
                    const w = mesh.weights[k];
                    if (w == 0) continue;
                    const b = mesh.indices[k];
                    if (b < 0 or b >= mesh.bones.len / 6 or !(w > 0 and w <= 255)) @panic("sw: invalid influence");
                    const start: usize = @as(usize, @intCast(b)) * 6;
                    for (&m, 0..) |*v, j| v.* += mesh.bones[start + j] * (w / 255);
                }
                p.* = map(m, .{ mesh.verts[2 * i], mesh.verts[2 * i + 1] });
            }
            for (mesh.triangles) |v| if (v < 0 or v >= count) @panic("sw: invalid triangle");
            return points;
        }
    };

    pub fn skinnedMesh(f: *Frame, mesh: Mesh) void {
        const points = mesh.deform(f.alloc);
        for (mesh.triangles, 0..) |v, i| {
            const p = points[@intCast(v)];
            if (i % 3 == 0) f.move(p[0], p[1]) else f.line(p[0], p[1]);
            if (i % 3 == 2) f.close();
        }
    }

    pub fn textureMesh(f: *Frame, mesh: Mesh, uvs: []const f64, texture: Image, opacity: f64, mode: i64, amount: f64) void {
        if (uvs.len != mesh.verts.len) @panic("sw: missing mesh UVs");
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const points = mesh.deform(tmp.allocator());
        const m = f.ctm();
        for (0..mesh.triangles.len / 3) |i| {
            var p: [3]Point = undefined;
            var uv: [3]Point = undefined;
            for (0..3) |j| {
                const idx: usize = @intCast(mesh.triangles[3 * i + j]);
                p[j] = map(m, points[idx]);
                uv[j] = .{ uvs[2 * idx], uvs[2 * idx + 1] };
            }
            // Interpolate UVs on the unsnapped triangle. The ordinary
            // half-open winding scan assigns shared samples to one face.
            const bary = inverse(triangleBasis(p)) orelse continue;
            const paint = Paint{ .texture = texture, .inv = compose(triangleBasis(uv), bary), .opacity = opacity, .mode = mode, .amount = amount };
            const path = [_]Segment{ .{ .move = p[0] }, .{ .line = p[1] }, .{ .line = p[2] }, .close };
            f.raster(&path, identity, false, [1]Paint{paint}, false);
        }
    }

    fn triangleBasis(points: [3]Point) Matrix {
        const a = points[1] - points[0];
        const b = points[2] - points[0];
        return .{ a[0], a[1], b[0], b[1], points[0][0], points[0][1] };
    }

    pub fn image(f: *Frame, uri: []const u8, width: f64, height: f64, ox: f64, oy: f64, opacity: f64, fitted: bool, mode: i64, amount: f64) void {
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const im = (if (f.plan != null) @import("tile_plan.zig").tileImage(f.plan.?, tmp.allocator(), uri) else Image.decode(tmp.allocator(), uri)) catch |err| std.debug.panic("sw: image decode {s}", .{@errorName(err)});
        f.path.clearRetainingCapacity();
        f.painted = false;
        const w = if (width > 0) width else @as(f64, @floatFromInt(im.width));
        const h = if (height > 0) height else @as(f64, @floatFromInt(im.height));
        const m = f.ctm();
        const inv = inverse(m) orelse return f.emptyDraw();
        const paint = Paint{ .texture = im, .inv = compose(.{ 1 / w, 0, 0, 1 / h, ox, oy }, inv), .opacity = opacity, .mode = mode, .amount = amount };
        var placement = m;
        if (fitted and m[1] == 0 and m[2] == 0 and m[0] > 0 and m[3] > 0) {
            const a = map(m, .{ -ox * w, -oy * h });
            const b = map(m, .{ w - ox * w, h - oy * h });
            const x = @floor(a[0] + 0.5);
            const y = @floor(a[1] + 0.5);
            rect(f, x, y, @floor(b[0] + 0.5) - x, @floor(b[1] + 0.5) - y);
            placement = identity;
        } else rect(f, -ox * w, -oy * h, w, h);
        f.raster(f.path.items, placement, false, [1]Paint{paint}, false);
        f.path.clearRetainingCapacity();
    }

    pub fn clip(f: *Frame, verbs: []const f64, pts: []const f64, local: bool, odd: bool) void {
        f.mask(verbs, pts, if (local) f.ctm() else identity, odd, false);
    }

    pub fn inner(f: *Frame, verbs: []const f64, pts: []const f64, offset: Point, world: bool) void {
        const m = f.ctm();
        var shifted = m;
        const delta = if (world) offset else map(m, offset) - Point{ m[4], m[5] };
        shifted[4] += delta[0];
        shifted[5] += delta[1];
        f.mask(verbs, pts, m, false, false);
        f.exclusion = f.inner_strength > 0;
        f.mask(verbs, pts, shifted, false, !f.exclusion);
        f.exclusion = false;
        f.inner_strength = 0;
        if (f.plan) |p| {
            const last = p.stack.pop().?;
            p.stack.items[p.stack.items.len - 1] = last;
            return;
        }
        // Collapse both intersections into one scope, retaining the old parent.
        const result = f.clips.pop().?;
        f.clips.items[f.clips.items.len - 1] = result;
    }

    fn mask(f: *Frame, verbs: []const f64, pts: []const f64, m: Matrix, odd: bool, inverse_path: bool) void {
        f.path.clearRetainingCapacity();
        f.painted = false;
        var k: usize = 0;
        for (verbs) |v| {
            const n: usize = if (v == 0 or v == 1) 2 else if (v == 4) 6 else if (v == 5) 0 else @panic("sw: invalid clip verb");
            if (k + n > pts.len) @panic("sw: short clip");
            const p = pts[k..];
            if (v == 0) f.move(p[0], p[1]) else if (v == 1) f.line(p[0], p[1]) else if (v == 4) f.cubic(p[0], p[1], p[2], p[3], p[4], p[5]) else f.close();
            k += n;
        }
        if (k != pts.len) @panic("sw: extra clip coordinates");
        // Feather::rebuildInnerPath surrounds the reversed, shifted path
        // with a rectangle. Negate both windings instead so we can keep
        // the cubic commands. A double-covered point has winding 2-1,
        // and survives where subtracting the whole mask would erase it.
        if (inverse_path and pts.len >= 2) {
            if (inverse(m)) |inv| {
                const base = f.ctm();
                const shift = map(inv, .{ base[4], base[5] });
                var lo = Point{ pts[0], pts[1] };
                var hi = lo;
                for (0..pts.len / 2) |i| {
                    const pt = Point{ pts[2 * i], pts[2 * i + 1] };
                    lo = @min(lo, pt);
                    hi = @max(hi, pt);
                }
                // The first clip restricts the result to the unshifted shape.
                lo += shift - Point{ 1, 1 };
                hi += shift + Point{ 1, 1 };
                f.move(lo[0], lo[1]);
                f.line(lo[0], hi[1]);
                f.line(hi[0], hi[1]);
                f.line(hi[0], lo[1]);
                f.close();
            }
        }
        f.raster(f.path.items, m, odd, [0]Color{}, false);
        f.path.clearRetainingCapacity();
    }
    pub fn unclip(f: *Frame) void {
        if (f.plan) |p| {
            _ = p.stack.pop() orelse @panic("tile clip underflow");
            return;
        }
        if (f.soft.getLastOrNull()) |v| {
            if (v.depth == f.clips.items.len) _ = f.soft.pop();
        }
        _ = f.clips.pop() orelse @panic("sw: clip.pop underflow");
    }

    pub fn close(f: *Frame) void {
        f.path.append(f.alloc, .close) catch unreachable;
    }
    pub fn fill(f: *Frame, r: f64, g: f64, b: f64, a: f64, odd: bool) void {
        f.fillGroup(1, .{.{ r, g, b, a }}, odd);
    }

    // One path version, transform, clip and fill rule. The group length is
    // static, so each sample receives straight-line ordered source-over.
    pub fn fillGroup(f: *Frame, comptime count: usize, colors: [count][4]f64, odd: bool) void {
        if (count == 0) @compileError("empty fill group");
        var paints: [count]Paint = undefined;
        inline for (colors, 0..) |c, i| paints[i] = .{ .rgba = c };
        f.raster(f.path.items, f.ctm(), odd, paints, false);
        f.painted = true;
    }

    pub fn fillPaint(f: *Frame, paint: Paint, odd: bool) void {
        f.raster(f.path.items, f.ctm(), odd, [1]Paint{paint.prepare(f.ctm())}, false);
        f.painted = true;
    }

    fn raster(f: *Frame, path: []const Segment, m: Matrix, odd: bool, paints: anytype, subtract: bool) void {
        const placement = Placement{ .matrix = m };
        const memo = geometryMemo(f);
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const alloc = tmp.allocator();
        var geo = Geometry{ .alloc = alloc };
        if (memo) |entry| {
            if (entry.matches(path) and entry.placement.width == 0) {
                if (std.meta.eql(entry.placement.matrix, m))
                    return f.plan.?.emitMemo(entry.pool.store.allocator(), &entry.tile_edges, entry.edges, odd, paints, subtract);
                var fast = Geometry{ .alloc = f.alloc };
                if (entry.replay(&fast, m))
                    return f.plan.?.emit(fast.edges.items, odd, paints, subtract);
            }
        }
        var start: ?Point = null;
        var cur: Point = undefined;
        for (path) |seg| switch (seg) {
            .move => |p| {
                if (start) |s| geo.line(cur, s);
                cur = map(m, p);
                start = cur;
            },
            .line => |p| {
                if (start == null) @panic("sw: missing move");
                const q = map(m, p);
                geo.line(cur, q);
                cur = q;
            },
            .close => {
                const s = start orelse @panic("sw: missing move");
                geo.line(cur, s);
                cur = s;
            },
            .cubic => |p| {
                if (start == null) @panic("sw: missing move");
                const end = map(m, p[2]);
                geo.curve(cur, map(m, p[0]), map(m, p[1]), end, 0);
                cur = end;
            },
        };
        if (start) |s| geo.line(cur, s);
        if (memo) |entry| entry.remember(path, placement, geo.edges.items);
        f.cover(&geo, odd, paints, subtract);
    }

    fn cover(f: *Frame, geo: *Geometry, odd: bool, paints: anytype, subtract: bool) void {
        const amount = if (f.exclusion) f.inner_strength else if (paints.len > 0) f.outer else 0;
        const blur_mask = if (amount > 0) f.blurred(geo, odd, amount) else null;
        if (f.plan) |p| {
            if (blur_mask) |values| return p.emitSoft(values, paints);
            return p.emit(geo.edges.items, odd, paints, subtract);
        }
        if (f.exclusion) {
            f.soft.append(f.alloc, .{ .depth = f.clips.items.len, .mask = blur_mask.? }) catch unreachable;
            f.clips.append(f.alloc, f.clips.getLast()) catch unreachable;
            return;
        }
        const alloc = geo.alloc;
        const crossings = alloc.alloc(Cross, geo.edges.items.len) catch unreachable;
        const strip = alloc.alloc(u64, f.width * tile) catch unreachable;
        const cols = (f.width + tile - 1) / tile;
        const rows = (f.height + tile - 1) / tile;
        const parent = f.clips.getLastOrNull();
        const next: ?[]ClipTile = if (paints.len == 0) f.alloc.alloc(ClipTile, cols * rows) catch unreachable else null;
        for (0..rows) |ty| {
            const y0 = ty * tile;
            const h = @min(tile, f.height - y0);
            if (blur_mask != null) @memset(strip, full) else for (0..h) |y| geo.scan(strip[y * f.width ..][0..f.width], y0 + y, odd, crossings);
            for (0..cols) |tx| {
                const index = ty * cols + tx;
                const parent_tile = if (parent) |tiles| tiles[index] else ClipTile.solid;
                var tile_mask: Mask = @splat(0);
                var any: u64 = 0;
                var all: u64 = full;
                for (0..h) |y| {
                    for (0..@min(tile, f.width - tx * tile)) |x| {
                        const k = y * tile + x;
                        const i = y * f.width + tx * tile + x;
                        const bits = (if (subtract) ~strip[i] else strip[i]) & switch (parent_tile) {
                            .solid => full,
                            .empty => @as(u64, 0),
                            .mixed => |v| v[k],
                        };
                        if (paints.len != 0) {
                            if (bits == 0) continue;
                            const center: Point = .{ @as(f64, @floatFromInt(tx * tile + x)) + 0.5, @as(f64, @floatFromInt(y0 + y)) + 0.5 };
                            inline for (paints) |paint| {
                                var c = paint.sample(center);
                                const index_px = y0 * f.width + i;
                                if (blur_mask) |values| c[3] *= values[index_px];
                                for (f.soft.items) |clip_mask| c[3] *= clip_mask.mask[index_px];
                                f.pixels[y0 * f.width + i].paint(bits, c, paint.mode, paint.amount, f.alloc);
                            }
                        } else {
                            tile_mask[k] = bits;
                            any |= bits;
                            all &= bits;
                        }
                    }
                }
                if (next) |tiles| {
                    if (any == 0) tiles[index] = .empty else if (all == full) tiles[index] = .solid else {
                        const copy = f.alloc.create(Mask) catch unreachable;
                        copy.* = tile_mask;
                        tiles[index] = .{ .mixed = copy };
                    }
                }
            }
        }
        if (next) |tiles| f.clips.append(f.alloc, tiles) catch unreachable;
    }
    pub fn resolve(f: *Frame) []u8 {
        if (f.plan != null) @panic("tile frame requires GPU resolve");
        if (f.transforms.items.len != 0 or f.clips.items.len != 0) @panic("sw: unbalanced frame");
        const out = f.alloc.alloc(u8, f.pixels.len * 4) catch unreachable;
        for (f.pixels, 0..) |pixel, i| out[i * 4 ..][0..4].* = pixel.bytes();
        return out;
    }
};

fn rect(f: *Frame, x: f64, y: f64, w: f64, h: f64) void {
    f.move(x, y);
    f.line(x + w, y);
    f.line(x + w, y + h);
    f.line(x, y + h);
    f.close();
}

test "translated overlap in both paint orders across tile boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]bool{ false, true }) |reverse| {
        var f = Frame.init(arena.allocator(), 20, 18);
        for ([_]bool{ reverse, !reverse }) |blue| {
            if (blue) {
                f.push(.{ 1, 0, 0, 1, 15, 14 });
                rect(&f, 0, 0, 4, 3);
                f.fill(0, 0, 1, 0.5, false);
                f.pop();
            } else {
                rect(&f, 1, 2, 16, 14);
                f.fill(1, 0, 0, 1, false);
            }
        }
        const out = f.resolve();
        for (0..18) |y| {
            for (0..20) |x| {
                const a = x >= 1 and x < 17 and y >= 2 and y < 16;
                const b = x >= 15 and x < 19 and y >= 14 and y < 17;
                const expected: [4]u8 = if (a and b and !reverse) .{ 128, 0, 128, 255 } else if (a) .{ 255, 0, 0, 255 } else if (b) .{ 0, 0, 255, 128 } else @splat(0);
                try std.testing.expectEqual(expected, out[(y * 20 + x) * 4 ..][0..4].*);
            }
        }
    }
}

test "shared diagonal through sample centers leaves no gaps or double paint" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 1, 1);
    f.move(0, 0);
    f.line(1, 0);
    f.line(1, 1);
    f.fill(1, 0, 0, 1, false);
    f.move(0, 0);
    f.line(1, 1);
    f.line(0, 1);
    f.fill(0, 0, 1, 1, false);
    try std.testing.expectEqualSlices(u8, &.{ 143, 0, 112, 255 }, f.resolve());
}

test "parity hole and same-winding nonzero reuse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 3, 1);
    rect(&f, 0, 0, 3, 1);
    rect(&f, 1, 0, 1, 1);
    f.fill(1, 1, 1, 1, true);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 255 }, f.resolve());
    f.fill(0, 1, 0, 1, false);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255, 0, 255, 0, 255, 0, 255, 0, 255 }, f.resolve());
}

test "local clip keeps placement, repeated and complementary half clips, sibling restore" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 3, 1);
    const verbs = &[_]f64{ 0, 1, 1, 1, 5 };
    f.push(.{ 1, 0, 0, 1, 1, 0 });
    f.clip(verbs, &.{ 0, 0, 0.5, 0, 0.5, 1, 0, 1 }, true, false);
    f.pop();
    f.clip(verbs, &.{ 1.5, 0, 2, 0, 2, 1, 1.5, 1 }, false, false);
    rect(&f, 0, 0, 3, 1);
    f.fill(1, 0, 0, 1, false);
    f.unclip();
    f.clip(verbs, &.{ 1, 0, 1.5, 0, 1.5, 1, 1, 1 }, false, false);
    rect(&f, 0, 0, 3, 1);
    f.fill(0, 1, 0, 0.5, false);
    f.unclip();
    f.unclip();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 255, 0, 64, 0, 0, 0, 0 }, f.resolve());
}

test "curved boundary with exact area by symmetry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 1, 1);
    f.move(0, 0);
    f.cubic(0, 1, 1, 0, 1, 1);
    f.line(1, 0);
    f.fill(1, 1, 1, 1, false);
    try std.testing.expectEqualSlices(u8, &.{ 255, 255, 255, 128 }, f.resolve());
}

test "ball mount clip survives pop and cuts moving geometry on all four sides" {
    // The real ball stays inside. Exercise its emitted local clip with a
    // different paint CTM, including a fully rejected and a fully inside pose.
    const origins = [_][2]usize{ .{ 60, 200 }, .{ 80, 200 }, .{ 200, 90 }, .{ 200, 200 }, .{ 380, 200 }, .{ 200, 390 } };
    for (origins) |origin| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var f = Frame.init(arena.allocator(), 500, 500);
        f.push(.{ 1, 0, 0, 1, 91, 100 });
        f.clip(&.{ 0, 1, 1, 1, 5 }, &.{ 0, 0, 300, 0, 300, 300, 0, 300 }, true, false);
        f.pop();
        f.push(.{ 1, 0, 0, 1, @floatFromInt(origin[0]), @floatFromInt(origin[1]) });
        rect(&f, 0, 0, 24, 24);
        f.fill(0, 0, 1, 1, false);
        f.pop();
        f.unclip();
        const out = f.resolve();
        for (0..500) |y| {
            for (0..500) |x| {
                const inside = x >= 91 and x < 391 and y >= 100 and y < 400;
                const painted = x >= origin[0] and x < origin[0] + 24 and y >= origin[1] and y < origin[1] + 24;
                const expected: [4]u8 = if (inside and painted) .{ 0, 0, 255, 255 } else @splat(0);
                try std.testing.expectEqual(expected, out[(y * 500 + x) * 4 ..][0..4].*);
            }
        }
    }
}

test "even-odd local hole, empty child, sibling and restored parent across tiles" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 36, 1);
    const box = [_]f64{ 0, 1, 1, 1, 5 };
    f.push(.{ 1, 0, 0, 1, 1, 0 });
    f.clip(&(box ++ box), &.{ 0, 0, 34, 0, 34, 1, 0, 1, 14, 0, 17, 0, 17, 1, 14, 1 }, true, true);
    f.pop();
    f.clip(&.{}, &.{}, false, false);
    rect(&f, 0, 0, 36, 1);
    f.fill(0, 0, 1, 1, false);
    f.unclip();
    f.clip(&box, &.{ 0, 0, 20, 0, 20, 1, 0, 1 }, false, false);
    rect(&f, 0, 0, 36, 1);
    f.fill(1, 0, 0, 1, false);
    f.unclip();
    rect(&f, 20, 0, 16, 1);
    f.fill(0, 1, 0, 1, false);
    f.unclip();
    const pixels = f.resolve();
    for (0..36) |x| {
        const expected: [4]u8 = if (x == 0 or x == 35 or (x >= 15 and x < 18)) @splat(0) else if (x < 20) .{ 255, 0, 0, 255 } else .{ 0, 255, 0, 255 };
        try std.testing.expectEqual(expected, pixels[x * 4 ..][0..4].*);
    }
}

test "one translucent stroke covers reversed repeated segments and miter corners once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 6, 6);
    rect(&f, 1, 1, 4, 4);
    f.move(1, 1);
    f.line(1, 5);
    f.line(5, 5);
    f.line(5, 1);
    f.line(1, 1);
    f.close();
    f.stroke(.{ 1, 1, 1, 0.5 }, 2, 0, 0);
    const out = f.resolve();
    for (0..36) |i| {
        const x = i % 6;
        const y = i / 6;
        const expected: [4]u8 = if (x >= 2 and x < 4 and y >= 2 and y < 4) @splat(0) else .{ 255, 255, 255, 128 };
        try std.testing.expectEqual(expected, out[i * 4 ..][0..4].*);
    }
}

test "world stroke consumes the parent width basis once under anisotropic scale" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 10, 12);
    f.push(.{ 1, 0, 0, 2, 1, 0 });
    f.push(.{ 2, 0, 0, 3, 0, 0 });
    f.move(0, 1);
    f.line(2, 1);
    f.worldStroke(identity);
    f.stroke(.{ 1, 0, 0, 1 }, 2, 0, 0);
    f.move(2, 1);
    f.line(4, 1);
    f.stroke(.{ 0, 1, 0, 1 }, 2, 0, 0);
    f.pop();
    f.pop();
    const out = f.resolve();
    for (0..120) |i| {
        const x = i % 10;
        const y = i / 10;
        const expected: [4]u8 = if (x >= 1 and x < 5 and y >= 4 and y < 8) .{ 255, 0, 0, 255 } else if (x >= 5 and x < 9) .{ 0, 255, 0, 255 } else @splat(0);
        try std.testing.expectEqual(expected, out[i * 4 ..][0..4].*);
    }
}

test "caps and joins cover distinct outer samples" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (0..3) |style| {
        var f = Frame.init(arena.allocator(), 20, 20);
        f.move(5, 10);
        f.line(10, 10);
        f.line(10, 15);
        f.stroke(.{ 1, 1, 1, 1 }, 8, @intCast(style), @intCast(style));
        const out = f.resolve();
        // Point samples in the corner square outside both segment bodies.
        try std.testing.expectEqual(@as(u8, if (style == 0) 255 else 0), out[(6 * 20 + 13) * 4 + 3]);
        // At offsets (2..3, 2..3), 61 of 64 centers satisfy x²+y² < 16.
        const corner = [_]u8{ 255, 243, 0 };
        try std.testing.expectEqual(corner[style], out[(7 * 20 + 12) * 4 + 3]);
        try std.testing.expectEqual(@as(u8, if (style == 2) 255 else 0), out[(6 * 20 + 1) * 4 + 3]);
        try std.testing.expectEqual(@as(u8, if (style == 0) 0 else 255), out[(9 * 20 + 2) * 4 + 3]);
    }
}

test "acute miter falls back to bevel" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var frames: [2][]u8 = undefined;
    for ([_]i64{ 0, 2 }, 0..) |join, i| {
        var f = Frame.init(arena.allocator(), 40, 12);
        f.move(1, 5);
        f.line(16, 5);
        f.line(1, 8);
        f.stroke(.{ 1, 1, 1, 1 }, 4, join, 0);
        frames[i] = f.resolve();
    }
    try std.testing.expectEqualSlices(u8, frames[0], frames[1]);
}

test "shared coverage preserves serial order through translucent clipped paints" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const colors = [_][4]f64{ .{ 1, 0, 0, 0.5 }, .{ 0, 1, 0, 0.75 }, .{ 0, 0, 1, 0.25 } };
    var results: [3][]u8 = undefined;
    for (0..3) |mode| {
        var f = Frame.init(arena.allocator(), 37, 21);
        f.clip(&.{ 0, 1, 1, 5 }, &.{ 0, 0, 37, 0, 17, 21 }, false, false);
        rect(&f, 1.25, 0.5, 34, 18);
        rect(&f, 15, 2, 6, 4);
        switch (mode) {
            0 => for (colors) |c| f.fill(c[0], c[1], c[2], c[3], true),
            1 => f.fillGroup(3, colors, true),
            else => f.fillGroup(3, .{ colors[2], colors[1], colors[0] }, true),
        }
        f.unclip();
        results[mode] = f.resolve();
    }
    try std.testing.expectEqualSlices(u8, results[0], results[1]);
    try std.testing.expect(!std.mem.eql(u8, results[0], results[2]));
}

test "gradient stops, opacity, collapsed axes and inverse angular placement" {
    var p = Paint{ .kind = 0, .end = .{ 2, 0 }, .opacity = 0.5, .stops = &.{ 1, 0, 0, 0, 0, 0, 0, 1, 1, 0.5, 0, 1, 0, 1, 0.5, 1, 1, 1, 1, 1 } };
    try std.testing.expectEqual([4]f64{ 0.5, 0, 0.5, 0.25 }, p.sample(.{ 0.5, 0 }));
    try std.testing.expectEqual([4]f64{ 0, 0, 1, 0.5 }, p.sample(.{ 1, 0 }));
    try std.testing.expectEqual([4]f64{ 0.5, 1, 0.5, 0.5 }, p.sample(.{ 1.5, 0 }));
    p.end = .{ 0, 0 };
    for (0..2) |k| {
        p.kind = @intCast(k);
        try std.testing.expectEqual([4]f64{ 1, 0, 0, 0 }, p.sample(.{ 3, 4 }));
    }
    p.kind = 2;
    p.start = .{ 1, 2 };
    p.end = .{ 2, 3 };
    p.rotation = std.math.pi / 2.0;
    p = p.prepare(.{ 2, 0, 0, 2, 4, 1 });
    try std.testing.expectEqual([4]f64{ 0.5, 1, 0.5, 0.5 }, p.sample(.{ 12, 5 }));
    p.stops = &.{};
    try std.testing.expectEqual([4]f64{ 0, 0, 0, 0 }, p.sample(.{ 0, 0 }));
}

test "multiply sees per-sample backdrop through a gradient stroke" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 2, 1);
    rect(&f, 0, 0, 0.5, 1);
    f.fill(1, 0, 0, 1, false);
    f.move(0, 0.5);
    f.line(2, 0.5);
    f.strokePaint(.{ .kind = 0, .end = .{ 2, 0 }, .stops = &.{ 0, 1, 0, 1, 0, 0, 0, 1, 1, 1 }, .mode = 24 }, 1, 0, 0);
    // Red times cyan is black on the left half, transparent backdrop elsewhere.
    try std.testing.expectEqualSlices(u8, &.{ 0, 96, 32, 255, 0, 64, 191, 255 }, f.resolve());
}

test "cubic strip has tangent butt ends and no authored interior joins" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var baseline: []const u8 = undefined;
    for (0..3) |join| {
        var f = Frame.init(arena.allocator(), 16, 16);
        f.move(2, 12);
        f.cubic(2, 0, 14, 0, 14, 12);
        f.stroke(.{ 1, 0, 0, 0.5 }, 2, @intCast(join), 0);
        const rgba = f.resolve();
        if (join == 0) baseline = rgba else try std.testing.expectEqualSlices(u8, baseline, rgba);
        try std.testing.expectEqual(@as(u8, 128), rgba[(3 * 16 + 8) * 4 + 3]);
        try std.testing.expectEqual(@as(u8, 0), rgba[(12 * 16 + 2) * 4 + 3]);
        for (0..256) |i| try std.testing.expect(rgba[i * 4 + 3] <= 128);
    }
}

test "inner offset preserves parent and distinguishes local from world" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (0..3) |i| {
        var f = Frame.init(arena.allocator(), 6, 1);
        const verbs = &[_]f64{ 0, 1, 1, 1, 5 };
        const pts = &[_]f64{ 0, 0, 2, 0, 2, 1, 0, 1 };
        f.clip(verbs, &.{ 1.5, 0, 5, 0, 5, 1, 1.5, 1 }, false, false);
        f.push(.{ 2, 0, 0, 1, 1, 0 });
        f.inner(verbs, pts, .{ if (i == 2) 0 else 1, 0 }, i == 1);
        f.pop();
        rect(&f, 0, 0, 6, 1);
        f.fill(1, 0, 0, 1, false);
        f.unclip();
        rect(&f, 4, 0, 2, 1);
        f.fill(0, 1, 0, 1, false);
        f.unclip();
        const pixels = f.resolve();
        try std.testing.expectEqual(@as(u8, if (i == 2) 0 else 128), pixels[7]);
        try std.testing.expectEqual(@as(u8, if (i == 0) 255 else 0), pixels[11]);
        try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255, 0, 0, 0, 0 }, pixels[16..]);
    }
}

test "native image placement and fitted coverage retain premultiplied UVs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // Top row red and fully transparent green. Bottom blue and white.
    const uri = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAF0lEQVR4nAXBAQEAAACCIPo/2kAkRhUHPN4G+/eGpGgAAAAASUVORK5CYII=";
    var f = Frame.init(arena.allocator(), 3, 2);
    f.push(.{ 1, 0, 0, 1, 2, 1 });
    f.image(uri, 0, 0, 0.5, 0.5, 1, false, 3, 0);
    f.pop();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 255, 255, 255, 255 }, f.resolve());
    var g = Frame.init(arena.allocator(), 3, 1);
    g.push(.{ 1, 0, 0, 1, 0.5, 0 });
    g.image(uri, 2, 2, 0, 0, 0.5, true, 3, 0);
    g.pop();
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 255, 0, 0, 64, 0, 0, 0, 0 }, g.resolve());
}

test "four bone slots deform a shared edge before one translucent fill" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 5, 2);
    // (15*0 + 30*1 + 60*3 + 150*2)/255 = 2 pixels.
    f.skinnedMesh(.{
        .bones = &.{ 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 1, 0, 1, 0, 0, 1, 3, 0, 1, 0, 0, 1, 2, 0 },
        .verts = &.{ 0, 0, 2, 0, 2, 2, 0, 2 },
        .indices = &([_]i64{ 3, 1, 0, 2 } ** 4),
        .weights = &([_]f64{ 150, 30, 15, 60 } ** 4),
        .triangles = &.{ 0, 1, 2, 2, 3, 0 },
    });
    f.fill(1, 0, 0, 0.5, false);
    const pixels = f.resolve();
    for (0..10) |i| {
        const expected: [4]u8 = if (i % 5 == 2 or i % 5 == 3) .{ 255, 0, 0, 128 } else @splat(0);
        try std.testing.expectEqual(expected, pixels[4 * i ..][0..4].*);
    }
}

// A finished source owns its resolved bytes independently of the frame
// arena. Source mesh consumption releases the ID after all triangles.
pub const Sources = struct {
    alloc: Allocator,
    saved: ?Frame = null,
    active: ?usize = null,
    images: std.AutoHashMapUnmanaged(usize, Image) = .empty,

    pub fn begin(s: *Sources, f: *Frame, id: usize, w: usize, h: usize) void {
        if (s.active != null or f.transforms.items.len != 0 or f.clips.items.len != 0) @panic("sw: invalid source scope");
        if (s.images.get(id)) |im| if (im.width != w or im.height != h) @panic("sw: source size changed");
        s.saved = f.*;
        s.active = id;
        f.* = Frame.init(f.alloc, w, h);
    }
    pub fn end(s: *Sources, f: *Frame, id: usize) void {
        if (s.active != id) @panic("sw: mismatched source end");
        const data = f.resolve();
        const entry = s.images.getOrPut(s.alloc, id) catch unreachable;
        if (entry.found_existing) s.alloc.free(entry.value_ptr.pixels);
        entry.value_ptr.* = .{ .width = f.width, .height = f.height, .channels = 4, .pixels = s.alloc.dupe(u8, data) catch unreachable };
        f.* = s.saved.?;
        s.saved = null;
        s.active = null;
    }
    pub fn release(s: *Sources, id: usize) void {
        if (s.active == id) @panic("sw: release of active source");
        const entry = s.images.fetchRemove(id) orelse return;
        s.alloc.free(entry.value.pixels);
        if (s.images.count() == 0) {
            s.images.deinit(s.alloc);
            s.images = .empty;
        }
    }
    pub fn draw(s: *Sources, f: *Frame, id: usize, mesh: Frame.Mesh, uvs: []const f64) void {
        if (s.active == id) @panic("sw: source feedback");
        const im = s.images.get(id) orelse @panic("sw: missing source");
        defer s.release(id);
        f.textureMesh(mesh, uvs, im, 1, 3, 0);
    }
};

test "source redraw, affine UV orientation, diagonal ownership and release" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 3, 2);
    var sources = Sources{ .alloc = std.testing.allocator };
    for (0..2) |i| {
        sources.begin(&f, 7, 2, 2);
        if (i == 0) {
            rect(&f, 0, 0, 2, 2);
            f.fill(0, 1, 0, 1, false);
        } else {
            rect(&f, 0, 0, 2, 1);
            f.fill(1, 0, 0, 0.5, false);
            rect(&f, 0, 1, 1, 1);
            f.fill(0, 0, 1, 0.5, false);
        }
        sources.end(&f, 7);
    }
    const mesh = Frame.Mesh{ .bones = &.{ 1, 0, 0, 1, 0, 0 }, .verts = &.{ 0, 0, 2, 0, 2, 2, 0, 2 }, .indices = &([_]i64{0} ** 16), .weights = &([_]f64{ 255, 0, 0, 0 } ** 4), .triangles = &.{ 0, 1, 2, 0, 3, 2, 0, 0, 0 } };
    f.push(.{ 1, 0, 0, 1, 1, 0 });
    sources.draw(&f, 7, mesh, &.{ 0, 1, 1, 1, 1, 0, 0, 0 });
    f.pop();
    try std.testing.expectEqual(@as(usize, 0), sources.images.count());
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0, 0, 0, 255, 128, 0, 0, 0, 0, 0, 0, 0, 0, 255, 0, 0, 128, 255, 0, 0, 128 }, f.resolve());
}

test "resolved sources survive frame teardown and release independently" {
    var sources = Sources{ .alloc = std.testing.allocator };
    {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var frame = Frame.init(arena.allocator(), 1, 1);
        for (1..3) |id| {
            sources.begin(&frame, id, 1, 1);
            rect(&frame, 0, 0, 1, 1);
            frame.fill(0, 1, 0, 1, false);
            sources.end(&frame, id);
        }
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, frame.resolve());
    }
    sources.release(1);
    try std.testing.expect(!sources.images.contains(1));
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, sources.images.get(2).?.pixels);
    sources.release(2);
    try std.testing.expectEqual(@as(usize, 0), sources.images.count());
}

test "cached cubic replay preserves device edges and rejects changed subdivisions and Q12 ties" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const path = [_]Segment{ .{ .move = .{ 0, 0 } }, .{ .cubic = .{ .{ 0, 8 }, .{ 8, 8 }, .{ 8, 0 } } }, .close };
    var local = Memo.Local{ .alloc = alloc, .budget = 1024 * 1024 };
    try local.build(&path, identity);
    for ([_]Matrix{ .{ 1, 0, 0, 1, 2, -4 }, .{ 0, 1, 1, 0, 4, 1 } }) |m| {
        var actual = Geometry{ .alloc = alloc };
        try std.testing.expect(local.replay(&actual, m));
        var reference = Geometry{ .alloc = alloc };
        reference.curve(map(m, .{ 0, 0 }), map(m, .{ 0, 8 }), map(m, .{ 8, 8 }), map(m, .{ 8, 0 }), 0);
        reference.line(map(m, .{ 8, 0 }), map(m, .{ 0, 0 }));
        try std.testing.expectEqualDeep(reference.edges.items, actual.edges.items);
    }
    try std.testing.expect(!local.valid(.{ 4, 0, 0, 4, 0, 0 }));
    try std.testing.expect(!local.valid(.{ 0.25, 0, 0, 0.25, 0, 0 }));
    var tied = Geometry{ .alloc = alloc };
    try std.testing.expect(!local.replay(&tied, .{ 1, 0, 0, 1, 0.5 / 4096.0, 0 }));
}

test "inner inverse preserves double-wound overlap under world translation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 6, 1);
    f.inner(&.{ 0, 1, 1, 1, 5, 0, 1, 1, 1, 5 }, &.{
        0, 0, 6, 0, 6, 1, 0, 1,
        1, 0, 3, 0, 3, 1, 1, 1,
    }, .{ 1, 0 }, true);
    rect(&f, 0, 0, 6, 1);
    f.fill(1, 0, 0, 1, false);
    f.unclip();
    const pixels = f.resolve();
    for ([_]u8{ 255, 0, 255, 255, 0, 0 }, 0..) |a, i|
        try std.testing.expectEqual(a, pixels[4 * i + 3]);
}

test "blur samples outside the viewport before hard clipping" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var f = Frame.init(arena.allocator(), 8, 8);
    f.clip(&.{ 0, 1, 1, 1, 5 }, &.{ 0, 0, 1, 0, 1, 8, 0, 8 }, true, false);
    f.outer = 2;
    rect(&f, -6, -5, 6, 18);
    f.fill(1, 0, 0, 1, false);
    f.outer = 0;
    f.unclip();
    const bytes = f.resolve();
    // sigma=1, x=0 receives the negative half of the kernel (0.30047).
    for (0..8) |y| {
        try std.testing.expectEqual(@as(u8, 77), bytes[32 * y + 3]);
        try std.testing.expectEqual(@as(u8, 0), bytes[32 * y + 7]);
    }
}
