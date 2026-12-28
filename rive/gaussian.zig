// Discrete pixel-centre Gaussian, truncated to Rive's 1.5-strength outset.
// The caller supplies a halo on all four sides. No edge renormalization.
const std = @import("std");
const Alloc = std.mem.Allocator;

pub fn radius(strength: f64) usize {
    if (!(strength >= 0 and strength <= 4096)) @panic("invalid or excessive device feather");
    return @intFromFloat(@ceil(1.5 * strength));
}

fn weights(out: []f64, strength: f64) void {
    if (strength == 0) {
        out[0] = 1;
        return;
    }
    const r = out.len / 2;
    var mass: f64 = 0;
    for (out, 0..) |*w, i| {
        const x = (@as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(r))) * 2 / strength;
        w.* = @exp(-0.5 * x * x);
        mass += w.*;
    }
    for (out) |*w| w.* /= mass;
}

pub fn kernel(comptime strength: f64) [2 * radius(strength) + 1]f64 {
    @setEvalBranchQuota(1000000);
    var k: [2 * radius(strength) + 1]f64 = undefined;
    weights(&k, strength);
    return k;
}

pub fn live(a: Alloc, strength: f64) []const f64 {
    const k = a.alloc(f64, 2 * radius(strength) + 1) catch unreachable;
    weights(k, strength);
    return k;
}

pub fn filter(comptime separable: bool, a: Alloc, padded: []const f64, w: usize, h: usize, k: []const f64) []f64 {
    const stride = w + k.len - 1;
    const rows = h + k.len - 1;
    std.debug.assert(padded.len == stride * rows);
    const out = a.alloc(f64, w * h) catch unreachable;
    @memset(out, 0);
    if (separable) {
        const tmp = a.alloc(f64, w * rows) catch unreachable;
        defer a.free(tmp);
        @memset(tmp, 0);
        for (0..rows) |y| {
            for (k, 0..) |v, i| {
                for (tmp[y * w ..][0..w], padded[y * stride + i ..][0..w]) |*d, p| d.* += p * v;
            }
        }
        for (k, 0..) |v, i| {
            for (out, tmp[i * w ..][0..out.len]) |*d, p| d.* += p * v;
        }
    } else {
        for (0..h) |y| {
            for (k, 0..) |u, j| {
                for (k, 0..) |v, i| {
                    for (out[y * w ..][0..w], padded[(y + j) * stride + i ..][0..w]) |*d, p| d.* += p * (u * v);
                }
            }
        }
    }
    return out;
}

pub const Entry = struct { strength: f64, weights: []const f64 };

test "nonuniform input, direct versus separable and dynamic versus baked" {
    const a = std.testing.allocator;
    const k = comptime kernel(3.25);
    const dynamic = live(a, 3.25);
    defer a.free(dynamic);
    for (k, dynamic) |v, w| try std.testing.expectApproxEqAbs(v, w, 1e-15);
    var input: [(17 + k.len - 1) * (13 + k.len - 1)]f64 = undefined;
    for (&input, 0..) |*v, i| v.* = @as(f64, @floatFromInt(i * 71 % 103)) / 102;
    const ref = filter(false, a, &input, 17, 13, &k);
    defer a.free(ref);
    const got = filter(true, a, &input, 17, 13, &k);
    defer a.free(got);
    for (ref, got) |v, w| try std.testing.expectApproxEqAbs(v, w, 2e-15);
}

pub fn main() !void {
    const a = std.heap.page_allocator;
    const w = 256;
    const h = 128;
    inline for (.{ 4.0, 12.0 }) |strength| {
        const k = comptime kernel(strength);
        const input = try a.alloc(f64, (w + k.len - 1) * (h + k.len - 1));
        defer a.free(input);
        for (input, 0..) |*v, i| v.* = @as(f64, @floatFromInt(i * 71 % 103)) / 102;
        inline for (.{ false, true }) |sep| {
            var times: [21]u64 = undefined;
            for (&times) |*t| {
                var clock = try std.time.Timer.start();
                const out = filter(sep, a, input, w, h, &k);
                t.* = clock.read();
                std.mem.doNotOptimizeAway(out);
                a.free(out);
            }
            std.mem.sort(u64, &times, {}, std.sort.asc(u64));
            std.debug.print("taps={} separable={} median_us={}\n", .{ k.len, sep, times[10] / 1000 });
        }
    }
}
