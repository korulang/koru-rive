const std = @import("std");
const core = @import("rive_core.zig");

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var args = std.process.args();
    _ = args.next();
    var buf: [16384]u8 = undefined;
    var out = std.fs.File.stdout().writer(&buf);
    const w = &out.interface;
    if (args.next()) |path| {
        const data = try std.fs.cwd().readFileAlloc(a, path, 100 * 1024 * 1024);
        const d = core.decode(a, data) orelse return error.Decode;
        var next: i64 = 0;
        for (d.objects) |o| {
            if (o.slot < 0) continue;
            if (o.slot == 0 and next != 0) {
                try w.writeByte('\n');
                next = 0;
            }
            if (o.slot < next) return error.UnorderedSlot;
            while (next < o.slot) : (next += 1) try w.writeAll("0 0 -1 - ");
            var name: []const u8 = "";
            for (o.props) |p| {
                if (p.key == 4) {
                    switch (p.value) { .bytes => |b| name = b, else => {} }
                    break;
                }
            }
            // NestedArtboard, NestedArtboardLeaf, NestedArtboardLayout.
            // An absent target is kEmptyId in the runtime format. Zero is valid.
            const target: i64 = switch (o.type_key) {
                92, 451, 452 => @intCast(core.propUK(o.props, 197, 0xffffffff)),
                else => -1,
            };
            try w.print("{d} {d} {d} ", .{ o.type_key, o.parent, target });
            if (name.len == 0) try w.writeAll("-") else
                for (name) |ch| try w.print("{x:0>2}", .{ch});
            try w.writeByte(' ');
            next += 1;
        }
        if (next != 0) try w.writeByte('\n');
    } else {
        for (1..65536) |key| {
            const zero = core.claimsArtboardSlot(key, 0);
            const one = core.claimsArtboardSlot(key, 1);
            if (zero or one) try w.print("{d} {d} {d}\n", .{key, @intFromBool(zero), @intFromBool(one)});
        }
    }
    try w.flush();
}
