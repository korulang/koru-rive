// Conservative pixel support for the 4x4 coverage offset grid. Positions
// are already projected. Constant triangle colors and device-space paints
// can only change at edges when every vertex moves by <= 3/16 pixel.
const std = @import("std");
const Plan = @This();
const side = 32;
pub const cell = 8;
const limit = 256;
const Point = @Vector(2, f64);
fine: [1024]u64 = undefined,
words: [1 + limit * limit]u32 = undefined,
count: usize = 0,
cols: usize = 0,
rows: usize = 0,
scale: Point = @splat(0),
valid: bool = false,
budget: usize = 0,

pub fn begin(self: *Plan, width: usize, height: usize) void {
    self.valid = false;
    if (width == 0 or height == 0 or width > limit * side or height > limit * side) return;
    self.cols = (width + side - 1) / side;
    self.rows = (height + side - 1) / side;
    self.scale = .{ @as(f64, @floatFromInt(width)) / 2, @as(f64, @floatFromInt(height)) / 2 };
    self.count = 0;
    self.budget = 1 << 20;
    self.words[0] = @intCast(self.cols);
    @memset(self.words[1..][0 .. self.rows * self.cols], 0);
    self.valid = true;
}

pub fn directory(self: *const Plan) ?[]const u32 {
    const n = self.rows * self.cols;
    if (!self.valid or self.count == 0 or self.count * 2 >= n) return null;
    return self.words[0 .. 1 + n];
}

fn edge(self: *Plan, a: Point, b: Point) bool {
    const d = b - a;
    const span = @reduce(.Max, @abs(d));
    if (!std.math.isFinite(span) or span > 65536) return false;
    const steps: usize = @intFromFloat(@max(1, @ceil(span / 8)));
    if (steps > self.budget) return false;
    self.budget -= steps;
    const step = d / @as(Point, @splat(@floatFromInt(steps)));
    const high = self.scale * @as(Point, @splat(2));
    for (0..steps) |j| {
        const p = a + step * @as(Point, @splat(@floatFromInt(j)));
        // A pixel includes its sample locations, offset and rounding margin.
        const min = @min(p, p + step) - @as(Point, @splat(1));
        const max = @max(p, p + step) + @as(Point, @splat(1));
        if (@reduce(.Or, min >= high) or @reduce(.Or, max < @as(Point, @splat(0)))) continue;
        const lo: @Vector(2, usize) = @intFromFloat(@max(min, @as(Point, @splat(0))) / @as(Point, @splat(side)));
        const hi: @Vector(2, usize) = @intFromFloat(@min(max, high) / @as(Point, @splat(side)));
        const loCell: @Vector(2, usize) = @intFromFloat(@max(min, @as(Point, @splat(0))) / @as(Point, @splat(cell)));
        const hiCell: @Vector(2, usize) = @intFromFloat(@min(max, high) / @as(Point, @splat(cell)));
        for (lo[1]..@min(hi[1] + 1, self.rows)) |y| {
            for (lo[0]..@min(hi[0] + 1, self.cols)) |x| {
                const slot = &self.words[1 + self.cols * y + x];
                if (slot.* == 0) {
                    self.count += 1;
                    slot.* = @intCast(self.count);
                    if (self.count <= self.fine.len) self.fine[self.count - 1] = 0;
                }
                if (slot.* <= self.fine.len) {
                    const dim = side / cell;
                    const x0 = (@max(loCell[0], x * dim) - x * dim);
                    const x1 = (@min(hiCell[0] + 1, (x + 1) * dim) - x * dim);
                    const run = ((@as(u64, 1) << @intCast(x1 - x0)) - 1) << @intCast(x0);
                    for (@max(loCell[1], y * dim)..@min(hiCell[1] + 1, (y + 1) * dim)) |cy| {
                        self.fine[slot.* - 1] |= run << @intCast((cy % dim) * dim);
                    }
                }
            }
        }
    }
    return true;
}

pub fn include(self: *Plan, verts: anytype) void {
    if (!self.valid) return;
    self.valid = false;
    if (verts.len % 3 != 0) return;
    for (verts, 0..) |v, i| {
        const next = verts[if (i % 3 == 2) i - 2 else i + 1];
        if (v.r != next.r or v.g != next.g or v.b != next.b or v.a != next.a) return;
        if (!std.math.isFinite(v.x) or !std.math.isFinite(v.y) or @abs(v.x) > 8 or @abs(v.y) > 8) return;
        const a = self.scale * (Point{ v.x, -v.y } + @as(Point, @splat(1)));
        const b = self.scale * (Point{ next.x, -next.y } + @as(Point, @splat(1)));
        if (!std.math.isFinite(next.x) or !std.math.isFinite(next.y)) return;
        if (!self.edge(a, b)) return;
    }
    self.valid = true;
}

test "tile seams, outside strokes, reset and dense fallback" {
    var p = Plan{};
    p.begin(130, 129);
    try std.testing.expect(p.edge(.{ 32, 30 }, .{ 32, 33 }));
    try std.testing.expectEqual(4, p.count);
    try std.testing.expect(p.edge(.{ -4, 0 }, .{ -2, 70 }));
    try std.testing.expectEqual(4, p.count);
    try std.testing.expect(p.edge(.{ 129, 128 }, .{ 130, 128 }));
    try std.testing.expect(p.directory().?[25] != 0);
    p.begin(64, 32);
    try std.testing.expectEqual(0, p.count);
    try std.testing.expect(p.edge(.{ 2, 4 }, .{ 4, 2 }));
    try std.testing.expect(p.directory() == null);
}
