// Mirrors blendB and blendCompose in metal/path.metal. Straight source,
// premultiplied destination. Amount only affects the additive operation.
const std = @import("std");
const RGB = @Vector(3, f32);
const Color = [4]f32;
fn splat(x: f32) RGB {
    return @splat(x);
}
fn lum(c: RGB) f32 {
    return @reduce(.Add, c * RGB{ 0.3, 0.59, 0.11 });
}
fn setLum(rgb: RGB, l: f32) RGB {
    var c = rgb + splat(l - lum(rgb));
    const n = @reduce(.Min, c);
    const x = @reduce(.Max, c);
    if (n < 0) c = splat(l) + (c - splat(l)) * splat(l / (l - n));
    if (x > 1) c = splat(l) + (c - splat(l)) * splat((1 - l) / (x - l));
    return c;
}
fn sat(c: RGB) f32 {
    return @reduce(.Max, c) - @reduce(.Min, c);
}
fn setSat(c: RGB, s: f32) RGB {
    if (sat(c) == 0) return c;
    return (c - splat(@reduce(.Min, c))) * splat(s / sat(c));
}
fn hard(b: f32, s: f32) f32 {
    return if (s <= 0.5) 2 * b * s else b + (2 * s - 1) - b * (2 * s - 1);
}
fn channel(mode: i64, b: f32, s: f32) f32 {
    return switch (mode) {
        14 => b + s - b * s,
        15 => hard(s, b),
        16 => @min(b, s),
        17 => @max(b, s),
        18 => if (b == 0) 0 else if (s == 1) 1 else @min(1, b / (1 - s)),
        19 => if (b == 1) 1 else if (s == 0) 0 else 1 - @min(1, (1 - b) / s),
        20 => hard(b, s),
        21 => if (s <= 0.5) b - (1 - 2 * s) * b * (1 - b) else b + (2 * s - 1) * ((if (b <= 0.25) b * ((16 * b - 12) * b + 4) else @sqrt(b)) - b),
        22 => @abs(b - s),
        23 => b + s - 2 * b * s,
        24 => b * s,
        else => s,
    };
}
fn blend(mode: i64, b: RGB, s: RGB) RGB {
    return switch (mode) {
        25 => setLum(setSat(s, sat(b)), lum(b)),
        26 => setLum(setSat(b, sat(s)), lum(b)),
        27 => setLum(s, lum(b)),
        28 => setLum(b, lum(s)),
        else => .{ channel(mode, b[0], s[0]), channel(mode, b[1], s[1]), channel(mode, b[2], s[2]) },
    };
}
pub fn compose(dst: *Color, src: [4]f64, mode: i64, amount: f64) void {
    const a: f32 = @floatCast(src[3]);
    const alpha = dst[3];
    if (mode == 3 or mode == 12) {
        const attenuation = if (mode == 12 and amount > 0) 0 else a;
        for (0..3) |i| dst[i] = @as(f32, @floatCast(src[i] * src[3])) + dst[i] * (1 - attenuation);
        dst[3] = attenuation + alpha * (1 - attenuation);
        return;
    }
    const s: RGB = .{ @floatCast(src[0]), @floatCast(src[1]), @floatCast(src[2]) };
    const b: RGB = if (alpha > 0.000001) RGB{ dst[0], dst[1], dst[2] } / splat(alpha) else @splat(0);
    const c = splat(a * (1 - alpha)) * s + splat(a * alpha) * blend(mode, b, s) + splat((1 - a) * alpha) * b;
    dst.* = .{ c[0], c[1], c[2], a + alpha * (1 - a) };
}

test "separable modes and HSL primaries" {
    // Backdrop 1/4, source 3/4, ordered by Rive mode 14 through 24.
    for ([_]f32{ 0.8125, 0.375, 0.25, 0.75, 1, 0, 0.625, 0.375, 0.5, 0.625, 0.1875 }, 14..) |v, m|
        try std.testing.expectEqual(v, channel(@intCast(m), 0.25, 0.75));
    const r = RGB{ 1, 0, 0 };
    const g = RGB{ 0, 1, 0 };
    const expected = [_]RGB{ .{ 0, 0.3 / 0.59, 0 }, r, .{ 0, 0.3 / 0.59, 0 }, .{ 1, 0.29 / 0.7, 0.29 / 0.7 } };
    for (expected, 25..) |want, m| {
        const got = blend(@intCast(m), r, g);
        for (0..3) |i| try std.testing.expectApproxEqAbs(want[i], got[i], 0.000001);
    }
    try std.testing.expectEqual(@as(f32, 0), channel(18, 0, 1));
    try std.testing.expectEqual(@as(f32, 1), channel(19, 1, 0));
}

test "translucent multiply and binary additive attenuation" {
    for ([_]i64{ 24, 12, 12, 12 }, [_]f64{ 1, 0, 0.01, 1 }, [_]Color{
        .{ 0.25, 0.25, 0, 0.75 }, .{ 0.25, 0.5, 0, 0.75 }, .{ 0.5, 0.5, 0, 0.5 }, .{ 0.5, 0.5, 0, 0.5 },
    }) |mode, amt, want| {
        var dst = Color{ 0.5, 0, 0, 0.5 };
        compose(&dst, .{ 0, 1, 0, 0.5 }, mode, amt);
        try std.testing.expectEqual(want, dst);
    }
}
