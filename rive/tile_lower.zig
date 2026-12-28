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

// Freeze the mask ancestry of a closed straight-line scene. Each clip has
// its own slot, including the two operands of an inner exclusion.
pub fn layout(a: std.mem.Allocator, calls: anytype) []const u8 {
    var code = std.ArrayList(u8).empty;
    const out = code.writer(a);
    var stack = std.ArrayList(usize).empty;
    defer stack.deinit(a);
    var transforms = std.ArrayList(bool).empty;
    defer transforms.deinit(a);
    var path_fixed = true;
    var painted = false;
    // worldStroke may override the current matrix until the next stroke.
    var stroke_basis_fixed = true;
    var count: usize = 0;
    tryWrite: {
        out.writeAll("const __tileLayout = [_]@import(\"rive/tile_plan.zig\").Slot{\n") catch unreachable;
        for (calls, 0..) |call, ordinal| {
            const seg = call.path.segments;
            if (seg.len != 2) break :tryWrite;
            const is = std.mem.eql;
            // Track device geometry separately from paint and clip ancestry.
            // Unknown expressions (including animation bindings) stay live.
            const placed = transforms.getLastOrNull() orelse true;
            var literal = true;
            var opacity_fixed = true;
            var arrays = true;
            var shifted = true;
            for (call.args) |arg| {
                if (is(u8, arg.name, "f")) continue;
                if (is(u8, arg.name, "verbs") or is(u8, arg.name, "pts")) {
                    arrays = arrays and (std.mem.startsWith(u8, arg.value, "&__clip_") or std.mem.startsWith(u8, arg.value, "&__feather_")) and
                        std.mem.indexOfAny(u8, arg.value, " .[()+-*/") == null;
                }
                if (is(u8, arg.name, "bytes") and std.mem.startsWith(u8, arg.value, "\"data:image/")) continue;
                if (is(u8, arg.name, "o")) {
                    _ = std.fmt.parseFloat(f64, arg.value) catch {
                        opacity_fixed = false;
                        continue;
                    };
                    continue;
                }
                if (is(u8, arg.value, "false") or is(u8, arg.value, "true")) continue;
                _ = std.fmt.parseFloat(f64, arg.value) catch {
                    if (is(u8, arg.name, "offX") or is(u8, arg.name, "offY")) shifted = false;
                    literal = false;
                    continue;
                };
            }
            if (is(u8, seg[0], "transform")) {
                if (is(u8, seg[1], "push")) transforms.append(a, placed and literal) catch unreachable else _ = transforms.pop().?;
                continue;
            }
            if (is(u8, seg[0], "path")) {
                if (is(u8, seg[1], "worldStroke")) {
                    stroke_basis_fixed = placed and literal;
                    continue;
                }
                if (is(u8, seg[1], "move")) {
                    if (painted) path_fixed = true;
                    painted = false;
                }
                path_fixed = path_fixed and literal and (is(u8, seg[1], "move") or is(u8, seg[1], "line") or is(u8, seg[1], "cubic") or is(u8, seg[1], "close"));
                continue;
            }
            const mask = is(u8, seg[0], "clip");
            const feather = is(u8, seg[0], "feather");
            if ((mask or feather) and is(u8, seg[1], "pop")) {
                _ = stack.pop() orelse @panic("tile compile clip underflow");
                continue;
            }
            const inner = feather and is(u8, seg[1], "pushInner");
            const paint = is(u8, seg[0], "draw") and !is(u8, seg[1], "skinnedMesh");
            if (is(u8, seg[0], "script")) break :tryWrite;
            if (!mask and !inner and !paint) continue;
            const stroke = paint and std.mem.startsWith(u8, seg[1], "stroke");
            const outline = stroke and path_fixed and stroke_basis_fixed and literal;
            if (stroke) stroke_basis_fixed = true;
            var parent = stack.getLastOrNull() orelse 0;
            for (0..@as(usize, if (inner) 2 else 1)) |i| {
                const fixed = if (mask)
                    arrays and (placed or !std.mem.startsWith(u8, seg[1], "pushLocal"))
                else if (inner)
                    arrays and placed and (i == 0 or shifted)
                else
                    placed and (outline or (path_fixed and std.mem.startsWith(u8, seg[1], "fill")) or (literal and is(u8, seg[1], "image")));
                // A literal unclipped paint has invariant device bounds,
                // membership and color. Clip stacks stay conservative.
                const constant = paint and parent == 0 and fixed and literal and opacity_fixed;
                out.print(".{{.ordinal={d},.parent={d},.fixed={},.constant={},.role=.{s}}},\n", .{ ordinal, parent, fixed, constant, if (paint) "paint" else "clip" }) catch unreachable;
                count += 1;
                parent = count;
            }
            painted = paint;
            if (!paint) path_fixed = true;
            if (!paint) stack.append(a, count) catch unreachable;
        }
        if (stack.items.len != 0) @panic("tile compile unbalanced clips");
        out.writeAll("};\n") catch unreachable;
        std.debug.print("tile static layout {d} slots\n", .{count});
        return code.toOwnedSlice(a) catch unreachable;
    }
    @panic("tiles: unsupported dynamic scene topology");
}

// Bake authored constants once. Live transforms can change device sigma.
pub fn kernels(a: std.mem.Allocator, calls: anytype) []const u8 {
    var code = std.ArrayList(u8).empty;
    const out = code.writer(a);
    out.writeAll("const __kernels = [_]@import(\"rive/gaussian.zig\").Entry{") catch unreachable;
    var seen = std.AutoHashMap(u64, void).init(a);
    defer seen.deinit();
    const Basis = [4]f64;
    var transforms = std.ArrayList(?Basis).empty;
    defer transforms.deinit(a);
    for (calls) |call| {
        const seg = call.path.segments;
        if (seg.len != 2) continue;
        const basis: ?Basis = if (transforms.items.len == 0) .{ 1, 0, 0, 1 } else transforms.getLast();
        if (std.mem.eql(u8, seg[0], "transform")) {
            if (std.mem.eql(u8, seg[1], "pop")) {
                _ = transforms.pop();
            } else if (std.mem.eql(u8, seg[1], "push")) {
                const next: ?Basis = blk: {
                    const m = basis orelse break :blk null;
                    var n: Basis = undefined;
                    for ("abcd", 0..) |key, i| {
                        n[i] = for (call.args) |arg| {
                            if (std.mem.eql(u8, arg.name, &.{key})) break std.fmt.parseFloat(f64, arg.value) catch break :blk null;
                        } else break :blk null;
                    }
                    break :blk .{ m[0] * n[0] + m[2] * n[1], m[1] * n[0] + m[3] * n[1], m[0] * n[2] + m[2] * n[3], m[1] * n[2] + m[3] * n[3] };
                };
                transforms.append(a, next) catch unreachable;
            }
            continue;
        }
        if (!std.mem.eql(u8, seg[0], "feather")) continue;
        const m = basis orelse continue;
        const scale = @sqrt(@max(m[0] * m[0] + m[1] * m[1], m[2] * m[2] + m[3] * m[3]));
        for (call.args) |arg| {
            if (!std.mem.eql(u8, arg.name, "strength")) continue;
            const s = scale * (std.fmt.parseFloat(f64, arg.value) catch continue);
            if (!(s > 0 and s <= 4096) or (seen.getOrPut(@bitCast(s)) catch unreachable).found_existing) continue;
            out.print(".{{.strength={d},.weights=&@import(\"rive/gaussian.zig\").kernel({d})}},", .{ s, s }) catch unreachable;
        }
    }
    out.writeAll("};\n") catch unreachable;
    return code.items;
}
