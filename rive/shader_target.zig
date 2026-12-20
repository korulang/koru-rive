//! Build-target dispatcher for embedded Rive shader assets.
//! Selected by `rive.shader_target` from the active realization part's `std/build:config`.
const std = @import("std");

pub fn compile(allocator: std.mem.Allocator, target: []const u8, msl_source: []const u8) ![]const u8 {
    if (std.mem.eql(u8, target, "metal")) {
        return @import("metal_build.zig").compile(allocator, msl_source);
    }
    if (std.mem.eql(u8, target, "recorder")) {
        return allocator.dupe(u8, "");
    }
    std.debug.panic("unsupported rive.shader_target '{s}'", .{target});
}
