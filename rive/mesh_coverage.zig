//! Center-sampled coverage for an isolated image triangle in a multisample
//! render pass. Pixel-aligned runs keep the texture gradients affine.
const std = @import("std");

pub const Vertex = struct { x: f64, y: f64, u: f64, v: f64 };

fn project(comptime T: type, a: Vertex, b: Vertex, c: Vertex, det: f64, x: f64, y: f64, w: f64, h: f64) T {
    const s = ((x - a.x) * (c.y - a.y) - (y - a.y) * (c.x - a.x)) / det;
    const t = ((y - a.y) * (b.x - a.x) - (x - a.x) * (b.y - a.y)) / det;
    return .{
        .x = @floatCast(2 * x / w - 1),
        .y = @floatCast(1 - 2 * y / h),
        .u = @floatCast(a.u + s * (b.u - a.u) + t * (c.u - a.u)),
        .v = @floatCast(a.v + s * (b.v - a.v) + t * (c.v - a.v)),
    };
}

pub fn runs(comptime T: type, alloc: std.mem.Allocator, p: [3]Vertex, width: usize, height: usize) ![]T {
    const a, const b, const c = p;
    const det = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
    if (det == 0 or !std.math.isFinite(det)) return &.{};
    const w: f64 = @floatFromInt(width);
    const h: f64 = @floatFromInt(height);
    var out = std.ArrayList(T).empty;
    errdefer out.deinit(alloc);
    var y = @max(0, @ceil(@min(a.y, b.y, c.y) - 0.5));
    while (y + 0.5 < @min(h, @max(a.y, b.y, c.y))) : (y += 1) {
        var lo = w;
        var hi: f64 = 0;
        for (p, 0..) |v, i| {
            const q = p[(i + 1) % 3];
            const top, const bottom = if (v.y < q.y) .{ v, q } else .{ q, v };
            if (y + 0.5 < top.y or y + 0.5 >= bottom.y) continue;
            const x = top.x + (y + 0.5 - top.y) * (bottom.x - top.x) / (bottom.y - top.y);
            lo = @min(lo, x);
            hi = @max(hi, x);
        }
        // Include centers on the left edge, exclude those on the right.
        const l = @max(0, @ceil(lo - 0.5));
        const r = @min(w, @ceil(hi - 0.5));
        if (l >= r) continue;
        const tl = project(T, a, b, c, det, l, y, w, h);
        const tr = project(T, a, b, c, det, r, y, w, h);
        const bl = project(T, a, b, c, det, l, y + 1, w, h);
        const br = project(T, a, b, c, det, r, y + 1, w, h);
        try out.appendSlice(alloc, &.{ tl, tr, bl, tr, br, bl });
    }
    return out.toOwnedSlice(alloc);
}

test "triangle runs exclude right-edge centers, preserve UV and ignore winding" {
    const a = Vertex{ .x = 0, .y = 0, .u = 0, .v = 0 };
    const b = Vertex{ .x = 0, .y = 4, .u = 0, .v = 1 };
    const c = Vertex{ .x = 4, .y = 4, .u = 1, .v = 1 };
    const d = Vertex{ .x = 4, .y = 0, .u = 1, .v = 0 };
    const alloc = std.testing.allocator;
    for ([_][3]Vertex{ .{ a, b, c }, .{ a, c, b } }) |tri| {
        const v = try runs(Vertex, alloc, tri, 4, 4);
        defer alloc.free(v);
        try std.testing.expectEqual(18, v.len);
        for (0..3) |i| {
            try std.testing.expectEqual(@as(f64, @floatFromInt(i + 1)) / 4, v[i * 6 + 1].u);
            try std.testing.expectEqual(v[i * 6 + 1].u, v[i * 6].v);
        }
    }
    const v = try runs(Vertex, alloc, .{ a, c, d }, 4, 4);
    defer alloc.free(v);
    try std.testing.expectEqual(24, v.len);
    for (0..4) |i| try std.testing.expectEqual(@as(f64, @floatFromInt(i)) / 4, v[i * 6].u);
}
