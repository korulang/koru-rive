// zig run --dep core -Mroot=oracle/inventory.zig -Mcore=rive/rive_core.zig -- rive-cpp/tests/unit_tests/assets/*.riv
// One JSON record per file. Presence in the object graph does not imply drawing support.
const std = @import("std");
const core = @import("core");

pub fn main() !void {
    var args = std.process.args();
    _ = args.skip();
    var buf: [8192]u8 = undefined;
    var writer = std.fs.File.stdout().writer(&buf);
    const out = &writer.interface;
    while (args.next()) |path| {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try std.fs.cwd().readFileAlloc(a, path, 512 * 1024 * 1024);
        const name = std.fs.path.basename(path);
        const scene = core.decode(a, bytes) orelse {
            try out.print("{f}\n", .{std.json.fmt(.{ .file = name, .err = "decode" }, .{})});
            continue;
        };
        var types = std.json.ObjectMap.init(a);
        for (scene.objects) |obj| {
            const label = obj.type_name orelse try std.fmt.allocPrint(a, "unknown_{d}", .{obj.type_key});
            const gop = try types.getOrPut(label);
            if (!gop.found_existing) gop.value_ptr.* = .{ .integer = 0 };
            gop.value_ptr.integer += 1;
        }
        try out.print("{f}\n", .{std.json.fmt(.{ .file = name, .objects = scene.objects.len, .artboards = scene.artboards.len, .types = std.json.Value{ .object = types } }, .{})});
    }
    try out.flush();
}
