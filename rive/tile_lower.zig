const std = @import("std");
pub fn lower(comptime ast: type, allocator: std.mem.Allocator, owned: []const ast.Invocation, tiles: bool) []const ast.Invocation {
    // Count source-proven literal point verbs separately from placement.
    // Keep the complete ordinal stream so branch-local counts remain auditable.
    if (std.posix.getenv("SPIKE3_PLAN_CENSUS") != null) {
        var depth: isize = 0;
        for (owned, 0..) |inv, ordinal| {
            const name = std.mem.join(allocator, ".", inv.path.segments) catch unreachable;
            var expressions: usize = 0;
            for (inv.args) |arg| {
                if (std.mem.eql(u8, arg.name, "f")) continue;
                _ = std.fmt.parseFloat(f64, arg.value) catch {
                    expressions += 1;
                    continue;
                };
            }
            std.debug.print("PLAN {d} {s} depth={d} nonnumeric={d}\n", .{ ordinal, name, depth, expressions });
            if (std.mem.startsWith(u8, name, "clip.push") or std.mem.eql(u8, name, "feather.pushInner")) depth += 1;
            if (std.mem.eql(u8, name, "clip.pop") or std.mem.eql(u8, name, "feather.pop")) depth -= 1;
        }
    }

    var planned = owned;
    // Only fold complete literal runs beginning with a move. Live operands
    // stay at their original call sites, including all placement expressions.
    if (tiles) {
        var calls = std.ArrayList(ast.Invocation).empty;
        var i: usize = 0;
        while (i < owned.len) {
            const first = owned[i];
            var j = i;
            var literal = std.ArrayList(u8).empty;
            defer literal.deinit(allocator);
            run: while (j < owned.len) : (j += 1) {
                const v = owned[j];
                const seg = v.path.segments;
                if (seg.len != 2 or !std.mem.eql(u8, seg[0], "path")) break;
                const move = std.mem.eql(u8, seg[1], "move");
                if ((j == i) != move) break;
                const n: usize = if (move or std.mem.eql(u8, seg[1], "line")) 2 else if (std.mem.eql(u8, seg[1], "cubic")) 6 else if (std.mem.eql(u8, seg[1], "close")) 0 else break;
                if (v.args.len != n + 1 or !std.mem.eql(u8, v.args[0].name, "f")) break;
                for (v.args[1..]) |arg| {
                    _ = std.fmt.parseFloat(f64, arg.value) catch break :run;
                }
                literal.appendSlice(allocator, if (move) ".{.move=.{" else if (n == 0) ".close," else if (n == 2) ".{.line=.{" else ".{.cubic=.{.{") catch unreachable;
                for (v.args[1..], 0..) |arg, k| {
                    if (k > 0) literal.appendSlice(allocator, if (k % 2 == 0) "},.{" else ",") catch unreachable;
                    literal.appendSlice(allocator, arg.value) catch unreachable;
                }
                if (n > 0) literal.appendSlice(allocator, if (n == 6) "}}}," else "}},") catch unreachable;
            }
            if (j <= i + 1) {
                calls.append(allocator, first) catch unreachable;
                i += 1;
                continue;
            }
            var call = first;
            call.path.segments = &.{ "path", "literal" };
            const args = allocator.alloc(ast.Arg, 2) catch unreachable;
            args[0] = first.args[0];
            args[1] = .{ .name = "segments", .value = std.fmt.allocPrint(allocator, "&[_]TileSegment{{{s}}}", .{literal.items}) catch unreachable };
            call.args = args;
            calls.append(allocator, call) catch unreachable;
            i = j;
        }
        std.debug.print("tile lowering {d} -> {d} calls\n", .{ owned.len, calls.items.len });
        planned = calls.toOwnedSlice(allocator) catch unreachable;
    }
    return planned;
}
