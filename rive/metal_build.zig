//! Host only. The renderer consumes metallibs, never MSL.
const std = @import("std");
const Alloc = std.mem.Allocator;
const Str = []const u8;

fn compiler(a: Alloc) []const Str {
    if (std.posix.getenv("RIVE_METALC")) |path| return a.dupe(Str, &.{path}) catch @panic("OOM");
    // Xcode's forwarding stub can miss an installed MobileAsset when
    // the system developer frameworks and Xcode are different versions.
    const root = "/var/run/com.apple.security.cryptexd/mnt";
    if (std.fs.openDirAbsolute(root, .{ .iterate = true })) |dir| {
        var d = dir;
        defer d.close();
        var it = d.iterate();
        var found: ?Str = null;
        while (it.next() catch null) |entry| {
            if (!std.mem.startsWith(u8, entry.name, "com.apple.MobileAsset.MetalToolchain-")) continue;
            const path = std.fs.path.join(a, &.{ root, entry.name, "Metal.xctoolchain/usr/bin/metal" }) catch @panic("OOM");
            std.fs.accessAbsolute(path, .{}) catch continue;
            if (found != null) return &.{ "xcrun", "-sdk", "macosx", "metal" };
            found = path;
        }
        if (found) |path| return a.dupe(Str, &.{path}) catch @panic("OOM");
    } else |_| {}
    return &.{ "xcrun", "-sdk", "macosx", "metal" };
}

pub fn add(b: *std.Build, exe: *std.Build.Step.Compile) void {
    const cmd = compiler(b.allocator);
    for ([_]Str{ "path", "texture", "blur", "canvas" }) |name| {
        const step = b.addSystemCommand(cmd);
        step.addFileArg(b.path(b.fmt("rive/metal/{s}.metal", .{name})));
        step.addArg("-o");
        const file = b.fmt("rive-{s}.metallib", .{name});
        exe.root_module.addAnonymousImport(file, .{ .root_source_file = step.addOutputFileArg(file) });
    }
}

pub fn compile(a: Alloc, source: Str) !Str {
    const cwd = std.fs.cwd();
    const tmp = try std.fmt.allocPrint(a, ".zig-cache/rive-{x}", .{std.crypto.random.int(u128)});
    try cwd.makePath(tmp);
    defer cwd.deleteTree(tmp) catch {};
    const input = try std.fs.path.join(a, &.{ tmp, "script.metal" });
    const output = try std.fs.path.join(a, &.{ tmp, "script.metallib" });
    try cwd.writeFile(.{ .sub_path = input, .data = source });
    const argv = try std.mem.concat(a, Str, &.{ compiler(a), &.{ input, "-o", output } });
    const result = try std.process.Child.run(.{ .allocator = a, .argv = argv });
    if (result.term != .Exited or result.term.Exited != 0) {
        std.debug.print("Metal compiler failed: {s}\n", .{result.stderr});
        return error.MetalCompile;
    }
    return cwd.readFileAlloc(a, output, 32 * 1024 * 1024);
}

pub fn addTiles(b: *std.Build, exe: *std.Build.Step.Compile) void {
    const step = b.addSystemCommand(compiler(b.allocator));
    step.addArg("-fno-fast-math");
    step.addArg("-ffp-contract=off");
    step.addFileArg(b.path("rive/metal/tiles.metal"));
    step.addArg("-o");
    exe.root_module.addAnonymousImport("tiles.metallib", .{ .root_source_file = step.addOutputFileArg("tiles.metallib") });
    const host = b.addSystemCommand(&.{ "xcrun", "clang", "-fobjc-arc", "-c" });
    host.addFileArg(b.path("rive/metal/tiles.m"));
    host.addArg("-o");
    exe.addObjectFile(host.addOutputFileArg("tiles.o"));
    exe.linkFramework("Metal");
    exe.linkFramework("Foundation");
    exe.linkSystemLibrary("objc");
}

pub fn addTileWindow(b: *std.Build, exe: *std.Build.Step.Compile) void {
    const step = b.addSystemCommand(compiler(b.allocator));
    step.addFileArg(b.path("rive/metal/canvas.metal"));
    step.addArg("-o");
    exe.root_module.addAnonymousImport("tile-window.metallib", .{ .root_source_file = step.addOutputFileArg("window.metallib") });
    const host = b.addSystemCommand(&.{ "xcrun", "clang", "-fobjc-arc", "-c" });
    host.addFileArg(b.path("rive/metal/tile_window.m"));
    host.addArg("-o");
    exe.addObjectFile(host.addOutputFileArg("window.o"));
}
