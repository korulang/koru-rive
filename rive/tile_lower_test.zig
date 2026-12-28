const std = @import("std");
const Arg = struct { name: []const u8, value: []const u8 };
const Call = struct { path: struct { segments: []const []const u8 }, args: []const Arg };

fn call(a: []const u8, b: []const u8, args: []const Arg) Call {
    return .{ .path = .{ .segments = &.{ a, b } }, .args = args };
}

test "paint parameters do not move masks and world offsets do not freeze local paths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const args = &[_]Arg{
        .{ .name = "verbs", .value = "&__feather_0_verbs" },
        .{ .name = "pts", .value = "&__feather_0_pts" },
        .{ .name = "spaceWorld", .value = "1" },
    };
    const code = @import("tile_lower.zig").layout(arena.allocator(), &[_]Call{
        comptime call("path", "move", &.{.{ .name = "x", .value = "0" }}),
        comptime call("draw", "fill", &.{.{ .name = "a", .value = "live(s)" }}),
        comptime call("transform", "push", &.{.{ .name = "e", .value = "live(s)" }}),
        comptime call("feather", "pushInner", args),
        comptime call("feather", "pop", &.{}),
        comptime call("clip", "push", args[0..2]),
        comptime call("clip", "pop", &.{}),
        comptime call("transform", "pop", &.{}),
        comptime call("path", "move", &.{.{ .name = "x", .value = "live(s)" }}),
        comptime call("draw", "fill", &.{}),
        comptime call("path", "move", &.{.{ .name = "x", .value = "0" }}),
        comptime call("draw", "stroke", &.{.{ .name = "thickness", .value = "9" }}),
        comptime call("draw", "stroke", &.{.{ .name = "thickness", .value = "live(s)" }}),
        comptime call("path", "worldStroke", &.{.{ .name = "a", .value = "live(s)" }}),
        comptime call("draw", "stroke", &.{.{ .name = "thickness", .value = "9" }}),
    });
    var lines = std.mem.splitScalar(u8, code, '\n');
    _ = lines.next();
    for ([_]bool{ true, false, false, true, false, true, false, false }) |fixed| {
        try std.testing.expect(std.mem.indexOf(u8, lines.next().?, if (fixed) ".fixed=true," else ".fixed=false,") != null);
    }
}

test "an image can have fixed geometry with live opacity" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const code = @import("tile_lower.zig").layout(arena.allocator(), &[_]Call{
        comptime call("draw", "image", &.{.{ .name = "o", .value = "live(s)" }}),
        comptime call("draw", "image", &.{.{ .name = "o", .value = "1.0" }}),
    });
    var lines = std.mem.splitScalar(u8, code, '\n');
    _ = lines.next();
    try std.testing.expect(std.mem.indexOf(u8, lines.next().?, ".fixed=true,.constant=false,") != null);
    try std.testing.expect(std.mem.indexOf(u8, lines.next().?, ".fixed=true,.constant=true,") != null);
}

test "bake device-space Gaussian kernels only for literal transform chains" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const push = comptime call("transform", "push", &.{
        .{ .name = "a", .value = "0" },       .{ .name = "b", .value = "2" },
        .{ .name = "c", .value = "-2" },      .{ .name = "d", .value = "0" },
        .{ .name = "e", .value = "live(s)" },
    });
    const blur = comptime call("feather", "outer", &.{.{ .name = "strength", .value = "2.5" }});
    const code = @import("tile_lower.zig").kernels(arena.allocator(), &[_]Call{
        push,                                                                         push, blur, blur, comptime call("transform", "pop", &.{}),
        comptime call("transform", "push", &.{.{ .name = "a", .value = "live(s)" }}), blur,
    });
    try std.testing.expectEqual(1, std.mem.count(u8, code, ".kernel("));
    try std.testing.expect(std.mem.indexOf(u8, code, ".kernel(10)") != null);
}
