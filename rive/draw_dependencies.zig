const std = @import("std");

/// A static run attached to a switching drawable must travel with every
/// variant, including the fallback. Splice it before duplicating the anchor
/// (artboard.cpp sortDrawOrder). Leave ambiguous repeated instances and
/// independently animated runs to the normal target placement pass.
pub fn attach(comptime Cmd: type, alloc: std.mem.Allocator, draws: *std.ArrayList(Cmd), evals: anytype) void {
    var anchors = std.AutoHashMap(usize, ?usize).init(alloc);
    defer anchors.deinit();
    for (draws.items, 0..) |dc, i| {
        const entry = anchors.getOrPut(dc.idx) catch unreachable;
        entry.value_ptr.* = if (entry.found_existing) null else i;
    }
    const Placement = struct { anchor: usize, after: bool };
    var followers = std.AutoHashMap(Placement, std.ArrayList(Cmd)).init(alloc);
    defer {
        var lists = followers.valueIterator();
        while (lists.next()) |list| list.deinit(alloc);
        followers.deinit();
    }
    for (draws.items) |dc| {
        const r = dc.run orelse continue;
        if (r.orphan or evals.contains((@as(u64, r.rules) << 16) | 121)) continue;
        const i = (anchors.get(r.anchor) orelse continue) orelse continue;
        const parent = draws.items[i].run orelse continue;
        if (!evals.contains((@as(u64, parent.rules) << 16) | 121)) continue;
        const entry = followers.getOrPut(.{ .anchor = r.anchor, .after = r.after }) catch unreachable;
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        var copy = dc;
        copy.run = parent;
        entry.value_ptr.append(alloc, copy) catch unreachable;
    }
    if (followers.count() == 0) return;
    var out: std.ArrayList(Cmd) = .empty;
    for (draws.items) |dc| {
        if (dc.run) |r| if (!r.orphan and !evals.contains((@as(u64, r.rules) << 16) | 121) and followers.contains(.{ .anchor = r.anchor, .after = r.after })) continue;
        for ([_]bool{ false, true }) |after| {
            if (after) out.append(alloc, dc) catch unreachable;
            if (followers.get(.{ .anchor = dc.idx, .after = after })) |list|
                out.appendSlice(alloc, list.items) catch unreachable;
        }
    }
    draws.deinit(alloc);
    draws.* = out;
}

test "static followers travel on both sides of a switching anchor" {
    const alloc = std.testing.allocator;
    const Run = struct { anchor: usize, after: bool, rules: usize, orphan: bool = false };
    const Cmd = struct { idx: usize, run: ?Run = null };
    var draws: std.ArrayList(Cmd) = .empty;
    defer draws.deinit(alloc);
    var evals = std.AutoHashMap(u64, void).init(alloc);
    defer evals.deinit();
    try evals.put((7 << 16) | 121, {});
    const switching = Run{ .anchor = 6, .after = true, .rules = 7 };
    try draws.appendSlice(alloc, &.{
        .{ .idx = 1, .run = .{ .anchor = 3, .after = true, .rules = 9 } },
        .{ .idx = 2 },
        .{ .idx = 3, .run = switching },
        .{ .idx = 4, .run = .{ .anchor = 3, .after = false, .rules = 8 } },
        .{ .idx = 6 },
    });
    attach(Cmd, alloc, &draws, &evals);
    for (draws.items, [_]usize{ 2, 4, 3, 1, 6 }) |dc, idx| try std.testing.expectEqual(idx, dc.idx);
    for (draws.items[1..4]) |dc| try std.testing.expectEqual(switching, dc.run.?);
}
