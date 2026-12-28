//! Headless coverage for direct spike3 calls. Geometry stays local until paint.
//! All allocations belong to one frame arena.
const std = @import("std");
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
const Segment = union(enum) { move: Point, line: Point, cubic: [3]Point, close };
const Pixel = struct {
    base: Color = clear,
    samples: ?*[64]Color = null,

    fn over(dst: *Color, src: Color) void {
        for (0..4) |i| dst[i] = src[i] + dst[i] * (1 - src[3]);
    }

    fn paint(p: *Pixel, mask: u64, src: Color, alloc: Allocator) void {
        if (mask == 0 or src[3] == 0) return;
        if (mask == full and p.samples == null) return over(&p.base, src);
        if (p.samples == null) {
            p.samples = alloc.create([64]Color) catch @panic("sw: sample storage exhausted");
            p.samples.?.* = @splat(p.base);
        }
        var bits = mask;
        while (bits != 0) : (bits &= bits - 1) over(&p.samples.?[@ctz(bits)], src);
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
const Edge = struct { a: Fixed, b: Fixed, delta: i32 };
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
        const p = fixed(a);
        const q = fixed(b);
        if (p[1] == q[1]) return;
        const up = p[1] < q[1];
        g.edges.append(g.alloc, .{ .a = if (up) p else q, .b = if (up) q else p, .delta = if (up) 1 else -1 }) catch unreachable;
    }

    // Each event is the first sample center >= the exact crossing. All
    // crossings in one inter-sample gap can be accumulated in any order.
    fn scan(g: *Geometry, row: []u64, y: usize, odd: bool, scratch: []Cross) void {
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

pub const Frame = struct {
    alloc: Allocator,
    width: usize,
    height: usize,
    pixels: []Pixel,
    transforms: std.ArrayList(Matrix) = .empty,
    clips: std.ArrayList([]ClipTile) = .empty,
    path: std.ArrayList(Segment) = .empty,
    painted: bool = false,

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

    pub fn clip(f: *Frame, verbs: []const f64, pts: []const f64, local: bool, odd: bool) void {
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
        f.raster(f.path.items, if (local) f.ctm() else identity, odd, null);
        f.path.clearRetainingCapacity();
    }
    pub fn unclip(f: *Frame) void {
        _ = f.clips.pop() orelse @panic("sw: clip.pop underflow");
    }

    pub fn close(f: *Frame) void {
        f.path.append(f.alloc, .close) catch unreachable;
    }
    pub fn fill(f: *Frame, r: f64, g: f64, b: f64, a: f64, odd: bool) void {
        f.raster(f.path.items, f.ctm(), odd, .{ @floatCast(r * a), @floatCast(g * a), @floatCast(b * a), @floatCast(a) });
        f.painted = true;
    }

    fn raster(f: *Frame, path: []const Segment, m: Matrix, odd: bool, src: ?Color) void {
        var tmp = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer tmp.deinit();
        const alloc = tmp.allocator();
        var geo = Geometry{ .alloc = alloc };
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
        const crossings = alloc.alloc(Cross, geo.edges.items.len) catch unreachable;
        const strip = alloc.alloc(u64, f.width * tile) catch unreachable;
        const cols = (f.width + tile - 1) / tile;
        const rows = (f.height + tile - 1) / tile;
        const parent = f.clips.getLastOrNull();
        const next = if (src == null) f.alloc.alloc(ClipTile, cols * rows) catch unreachable else null;
        for (0..rows) |ty| {
            const y0 = ty * tile;
            const h = @min(tile, f.height - y0);
            for (0..h) |y| geo.scan(strip[y * f.width ..][0..f.width], y0 + y, odd, crossings);
            for (0..cols) |tx| {
                const index = ty * cols + tx;
                const parent_tile = if (parent) |tiles| tiles[index] else ClipTile.solid;
                var mask: Mask = @splat(0);
                var any: u64 = 0;
                var all: u64 = full;
                for (0..h) |y| {
                    for (0..@min(tile, f.width - tx * tile)) |x| {
                        const k = y * tile + x;
                        const i = y * f.width + tx * tile + x;
                        const bits = strip[i] & switch (parent_tile) {
                            .solid => full,
                            .empty => @as(u64, 0),
                            .mixed => |v| v[k],
                        };
                        if (src) |color| f.pixels[y0 * f.width + i].paint(bits, color, f.alloc) else {
                            mask[k] = bits;
                            any |= bits;
                            all &= bits;
                        }
                    }
                }
                if (next) |tiles| {
                    if (any == 0) tiles[index] = .empty else if (all == full) tiles[index] = .solid else {
                        const copy = f.alloc.create(Mask) catch unreachable;
                        copy.* = mask;
                        tiles[index] = .{ .mixed = copy };
                    }
                }
            }
        }
        if (next) |tiles| f.clips.append(f.alloc, tiles) catch unreachable;
    }
    pub fn resolve(f: *Frame) []u8 {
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
