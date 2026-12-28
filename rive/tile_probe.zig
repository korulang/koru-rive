const std = @import("std");
const sw = @import("sw_raster.zig");
fn rect(f: *sw.Frame, x: f64, y: f64, w: f64, h: f64) void {
    f.move(x, y);
    f.line(x + w, y);
    f.line(x + w, y + h);
    f.line(x, y + h);
    f.close();
}
fn scene(f: *sw.Frame, flip: bool) void {
    // Eight distinct layer stacks in one pixel force multiple batches.
    for (1..8) |i| {
        rect(f, 8, 8, @as(f64, @floatFromInt(i)) / 8, 1);
        f.fill(0.2, 0.6, 0.9, 0.25, false);
    }
    rect(f, -30, -30, 100, 100);
    rect(f, 3.5, 2, 12, 13);
    f.fill(1, 0, 0, 0.5, true);
    const verbs = &[_]f64{ 0, 1, 1, 1, 5 };
    const a = &[_]f64{ 0, 0, 16.5, 0, 16.5, 18, 0, 18 };
    f.clip(verbs, a, false, false);
    rect(f, 0, 0, 20, 20);
    f.fill(0, 1, 0, 0.5, false);
    f.clip(verbs, a, false, false);
    rect(f, 0, 0, 20, 20);
    f.fill(0, 0, 1, 0.5, false);
    f.unclip();
    f.clip(verbs, &.{ 16.5, 0, 20, 0, 20, 18, 16.5, 18 }, false, false);
    rect(f, 0, 0, 20, 20);
    f.fill(1, 1, 1, 1, false);
    f.unclip();
    rect(f, 0, 0, 20, 20);
    if (flip) f.fillGroup(2, .{ .{ 1, 0, 0, 0.25 }, .{ 0, 0, 1, 0.5 } }, false) else f.fillGroup(2, .{ .{ 0, 0, 1, 0.5 }, .{ 1, 0, 0, 0.25 } }, false);
    f.unclip();
    // Screen across an opaque/translucent boundary within one pixel.
    rect(f, 17, 0, 1.5, 2);
    f.fill(0.25, 0.75, 0.5, 1, false);
    rect(f, 17, 0, 2, 2);
    f.fillPaint(.{ .rgba = .{ 0.75, 0.5, 0.25, 0.5 }, .mode = 14 }, false);
    f.inner(verbs, a, .{ 1.25, 0 }, true);
    for (14..29) |mode| {
        rect(f, 0, 0, 19, 18);
        f.fillPaint(.{ .rgba = .{ 0.5, 0.125, 0.75, 0.25 }, .mode = @intCast(mode) }, false);
    }
    f.unclip();
    rect(f, 0, 0, 19, 18);
    f.fillPaint(.{ .rgba = .{ 0.25, 0, 0, 0.125 }, .mode = 12, .amount = 0.01 }, false);
}
pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var previous: ?[]u8 = null;
    for ([_]bool{ false, true }) |flip| {
        var host = sw.Frame.init(a, 19, 18);
        var gpu = sw.Frame.init(a, 19, 18);
        var plan = @import("tile_plan.zig").Plan{ .a = a, .verify = true };
        gpu.plan = &plan;
        scene(&host, flip);
        scene(&gpu, flip);
        // Force a command-buffer boundary after every tile in one order.
        if (flip) plan.strip_limit = plan.shapes.items.len;
        const actual = plan.resolve(19, 18, @embedFile("tiles.metallib"));
        try std.testing.expectEqualSlices(u8, host.resolve(), actual);
        if (previous) |p| try std.testing.expect(!std.mem.eql(u8, p, actual));
        previous = actual;
    }
    try checkRetention(a);
    try checkGradient(a);
    try checkImages(a);
    try checkPrefix(a);
    std.debug.print("PASS masks and RGBA both orders\n", .{});
}

fn overlay(f: *sw.Frame, x: f64, alpha: f64) void {
    rect(f, 0, 0, 32, 16);
    f.fill(0.2, 0.7, 0.4, 1, false);
    rect(f, x, 0, 8, 16);
    f.fill(1, 0, 0, alpha, false);
}

fn checkRetention(a: std.mem.Allocator) !void {
    const tiles = @import("tile_plan.zig");
    const layout = [_]tiles.Slot{
        .{ .ordinal = 0, .role = .paint, .parent = 0, .fixed = true, .constant = true },
        .{ .ordinal = 1, .role = .paint, .parent = 0 },
    };
    // Leave both an opaque background and a transparent tile, then hide.
    for ([_]f64{ 0, 0, 32, 32, 16, 16 }, [_]f64{ 1, 0.5, 1, 0, 1, 0 }) |x, alpha| {
        var host = sw.Frame.init(a, 48, 16);
        var gpu = sw.Frame.init(a, 48, 16);
        var plan = tiles.Plan{ .a = a, .layout = &layout };
        gpu.plan = &plan;
        overlay(&host, x, alpha);
        overlay(&gpu, x, alpha);
        try std.testing.expectEqualSlices(u8, host.resolve(), plan.resolve(48, 16, @embedFile("tiles.metallib")));
    }
}

// Warm one ordinal, reveal new pixels, change individual shade inputs,
// then return to the original descriptor. A slot-only key goes stale.
fn checkGradient(a: std.mem.Allocator) !void {
    const tiles = @import("tile_plan.zig");
    const layout = [_]tiles.Slot{.{ .ordinal = 0, .role = .paint, .parent = 0 }};
    for (0..9) |i| {
        var host = sw.Frame.init(a, 32, 16);
        var gpu = sw.Frame.init(a, 32, 16);
        var plan = tiles.Plan{ .a = a, .layout = &layout };
        gpu.plan = &plan;
        const stops = [_]f64{ 1, 0, 0, 1, 0, 0, if (i == 4) 1 else 0, 1, 1, 1 };
        for ([_]*sw.Frame{ &host, &gpu }) |f| {
            if (i == 5) f.push(.{ 1, 0, 0, 1, 4, 0 });
            rect(f, 0, 0, if (i < 3) 16 else 32, 16);
            f.fillPaint(.{
                .kind = if (i == 6) 1 else 0,
                .mode = if (i == 7) 14 else 3,
                .opacity = if (i == 3) 1 else 0.5,
                .end = .{ 32, 0 },
                .stops = &stops,
            }, false);
            if (i == 5) f.pop();
        }
        try std.testing.expectEqualSlices(u8, host.resolve(), plan.resolve(32, 16, @embedFile("tiles.metallib")));
    }
}

// A second image can evict a borrowed decode before the strip submits.
fn checkImages(a: std.mem.Allocator) !void {
    const red: []const u8 = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
    const blue: []const u8 = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC";
    for ([_][]const u8{ red, red, red, blue, blue }, [_][]const u8{ red, red, blue, blue, red }) |left, right| {
        var host = sw.Frame.init(a, 16, 8);
        var gpu = sw.Frame.init(a, 16, 8);
        var plan = @import("tile_plan.zig").Plan{ .a = a };
        gpu.plan = &plan;
        for ([_]*sw.Frame{ &host, &gpu }) |f| {
            f.image(left, 8, 8, 0, 0, 1, false, 3, 1);
            f.image(right, 8, 8, -1, 0, 1, false, 3, 1);
        }
        try std.testing.expectEqualSlices(u8, host.resolve(), plan.resolve(16, 8, @embedFile("tiles.metallib")));
    }
}

// A hidden paint starts contributing below a moving layer. The fractional
// boundary must retain separate sample colors even on a warm prefix hit.
fn checkPrefix(a: std.mem.Allocator) !void {
    const tiles = @import("tile_plan.zig");
    const layout = [_]tiles.Slot{
        .{ .ordinal = 0, .role = .paint, .parent = 0, .fixed = true },
        .{ .ordinal = 1, .role = .paint, .parent = 0, .fixed = true },
        .{ .ordinal = 2, .role = .paint, .parent = 0 },
    };
    for (0..6) |i| {
        var host = sw.Frame.init(a, 16, 16);
        var gpu = sw.Frame.init(a, 16, 16);
        var plan = tiles.Plan{ .a = a, .layout = &layout };
        gpu.plan = &plan;
        for ([_]*sw.Frame{ &host, &gpu }) |f| {
            rect(f, 0, 0, 10.625, 16);
            f.fill(1, 0, 0, 0.75, false);
            rect(f, 0, 0, 16, 16);
            f.fill(0, 1, 0, if (i < 3) 0 else 0.5, false);
            rect(f, @floatFromInt(i), 0, 12, 16);
            f.fill(0, 0, 1, 0.25, false);
        }
        try std.testing.expectEqualSlices(u8, host.resolve(), plan.resolve(16, 16, @embedFile("tiles.metallib")));
    }
}
