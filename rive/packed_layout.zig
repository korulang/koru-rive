// Packed flex layout. Slot values belong to the mounted occurrence and
// are sampled under its animation mask, including discrete style changes.
const std = @import("std");
pub const Container = struct { dir: u32, gapHS: u32, gapVS: u32, padLS: u32, padRS: u32, padTS: u32, padBS: u32, algn: u32 };
pub const Kid = struct { idx: u32, sw: f64, sh: f64, wu: f64, hu: f64, hasStyle: f64, wS: u32, hS: u32, display: u32, margin: u32, fx: f64 = 1, fy: f64 = 1 };

pub fn rect(comptime ct: Container, comptime kids: []const Kid, s: anytype, anim: u64, pw: f64, ph: f64, child: u32, comptime read: anytype) [4]f64 {
    const dir = read(ct.dir, s, anim);
    const horiz = dir == 2 or dir == 3;
    const reverse = dir == 3 or dir == 1;
    const alignment: u64 = @intFromFloat(@max(0, read(ct.algn, s, anim)));
    const gapH = read(ct.gapHS, s, anim);
    const gapV = read(ct.gapVS, s, anim);
    const padL = read(ct.padLS, s, anim);
    const padR = read(ct.padRS, s, anim);
    const padT = read(ct.padTS, s, anim);
    const padB = read(ct.padBS, s, anim);
    const cw = pw - padL - padR;
    const ch = ph - padT - padB;
    if (cw < 0 or ch < 0 or (cw == 0 and ch == 0)) return .{ 0, 0, 0, 0 };
    const availMain = if (horiz) cw else ch;
    const crossExtent = if (horiz) ch else cw;
    const gap = if (horiz) gapH else gapV;
    const NK = kids.len;
    if (NK == 0) return .{ 0, 0, 0, 0 };
    var visible: [NK]bool = undefined;
    var count: usize = 0;
    var msA: [NK]f64 = undefined;
    var csA: [NK]f64 = undefined;
    var mdA: [NK]f64 = undefined;
    var cdA: [NK]f64 = undefined;
    for (kids, 0..) |kd, k| {
        visible[k] = read(kd.display, s, anim) != 1;
        if (!visible[k]) continue;
        count += 1;
        const md0 = if (horiz) read(kd.wS, s, anim) else read(kd.hS, s, anim);
        const cd0 = if (horiz) read(kd.hS, s, anim) else read(kd.wS, s, anim);
        var ms = if (horiz) kd.sw else kd.sh;
        var cs = if (horiz) kd.sh else kd.sw;
        if (kd.hasStyle == 0 and md0 == 0 and cd0 == 0) {
            ms = 1;
            cs = 1;
        }
        msA[k] = ms;
        csA[k] = cs;
        mdA[k] = md0;
        cdA[k] = cd0;
    }
    var margins: f64 = 0;
    var totalFixedMain: f64 = 0;
    var nFill: f64 = 0;
    for (0..NK) |k| {
        if (!visible[k]) continue;
        const kd = kids[k];
        const mu = if (horiz) kd.wu else kd.hu;
        if (horiz) margins += read(kd.margin, s, anim);
        if (msA[k] == 1) {
            nFill += if (horiz) kd.fx else kd.fy;
        } else {
            totalFixedMain += if (mu == 2) mdA[k] * availMain / 100 else mdA[k];
        }
    }
    const gapsTotal = if (count > 1) gap * @as(f64, @floatFromInt(count - 1)) else 0;
    var leftover = availMain - totalFixedMain - gapsTotal - margins;
    if (leftover < 0) leftover = 0;
    const fillShare = if (nFill > 0) leftover / nFill else 0;
    const xj: u64 = switch (alignment) {
        0, 3, 6 => 0,
        1, 4, 7 => 1,
        2, 5, 8 => 2,
        else => 0,
    };
    const yj: u64 = switch (alignment) {
        0, 1, 2 => 0,
        3, 4, 5 => 1,
        6, 7, 8 => 2,
        else => 0,
    };
    const mainAl = if (horiz) xj else yj;
    const crossAl = if (horiz) yj else xj;
    var groupMain: f64 = gapsTotal + margins;
    for (0..NK) |k| {
        if (!visible[k]) continue;
        const kd = kids[k];
        const mu = if (horiz) kd.wu else kd.hu;
        groupMain += if (msA[k] == 1) fillShare * (if (horiz) kd.fx else kd.fy) else if (mu == 2) mdA[k] * availMain / 100 else mdA[k];
    }
    const mainShift = switch (mainAl) {
        1 => (availMain - groupMain) / 2,
        2 => availMain - groupMain,
        else => 0,
    };
    var acc: f64 = 0;
    for (kids, 0..) |kd, k| {
        if (!visible[k]) continue;
        const mu = if (horiz) kd.wu else kd.hu;
        const cu = if (horiz) kd.hu else kd.wu;
        const mainSz = if (msA[k] == 1) fillShare * (if (horiz) kd.fx else kd.fy) else if (mu == 2) mdA[k] * availMain / 100 else mdA[k];
        const left = read(kd.margin, s, anim);
        const crossAvail = if (horiz) crossExtent else crossExtent - left;
        const crossSz = if (csA[k] == 1) crossAvail else if (cu == 2) cdA[k] * crossExtent / 100 else cdA[k];
        if (kd.idx == child) {
            const crossShift = switch (crossAl) {
                1 => (crossAvail - crossSz) / 2,
                2 => crossAvail - crossSz,
                else => 0,
            };
            const at = if (reverse) availMain - mainShift - acc - mainSz else mainShift + acc;
            const ox = padL + (if (horiz) at + (if (reverse) 0 else left) else left + crossShift);
            const oy = padT + (if (horiz) crossShift else at);
            const w = if (horiz) mainSz else crossSz;
            const h = if (horiz) crossSz else mainSz;
            return .{ ox, oy, w, h };
        }
        acc += mainSz + gap + (if (horiz) left else 0);
    }
    return .{ 0, 0, 0, 0 };
}

test "Summary sides and ListItem margin use their selected animation tracks" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Slots = struct {
        tracks: []const core.KfTrack,
        fn fromAsset(alloc: std.mem.Allocator, name: []const u8) !@This() {
            const path = try std.fmt.allocPrint(alloc, "rive-cpp/tests/unit_tests/assets/{s}.riv", .{name});
            const data = std.fs.cwd().readFileAlloc(alloc, path, 16 << 20) catch |err| switch (err) {
                error.FileNotFound => return error.SkipZigTest,
                else => return err,
            };
            const d = core.decode(alloc, data).?;
            return .{ .tracks = core.extractTracks(alloc, &d) };
        }
        fn read(slot: u32, self: @This(), owner: u64) f64 {
            if (slot == 7) return 30;
            if (slot == 8) return 10;
            if (slot == 0) return 0;
            for (self.tracks) |*track| {
                if (track.owner == owner and track.prop_key == slot) return core.evalKf(track, 0);
            }
            unreachable;
        }
    };
    const summary = try Slots.fromAsset(a, "superbowl");
    const menu = try Slots.fromAsset(a, "game_menu_ad_police_files");
    // LinearAnimation object indices in the pinned files.
    const left = 3366;
    const right = 3359;
    const idle = 616;
    const click = 646;
    const row = Container{ .dir = 598, .algn = 0, .gapHS = 0, .gapVS = 0, .padLS = 0, .padRS = 0, .padTS = 0, .padBS = 0 };
    const label = Kid{ .idx = 1, .sw = 0, .sh = 0, .wu = 1, .hu = 1, .hasStyle = 1, .wS = 7, .hS = 8, .display = 0, .margin = 0 };
    const kids = [_]Kid{ label, .{ .idx = 2, .sw = 0, .sh = 0, .wu = 1, .hu = 1, .hasStyle = 1, .wS = 7, .hS = 8, .display = 0, .margin = 0 } };
    try std.testing.expectEqual(@as(f64, 0), rect(row, &kids, summary, left, 100, 40, 1, Slots.read)[0]);
    try std.testing.expectEqual(@as(f64, 70), rect(row, &kids, summary, right, 100, 40, 1, Slots.read)[0]);
    const column = comptime blk: {
        var c = row;
        c.dir = 0;
        c.algn = 632;
        break :blk c;
    };
    try std.testing.expectEqual(@as(f64, 70), rect(column, &kids, summary, left, 100, 40, 1, Slots.read)[0]);
    try std.testing.expectEqual(@as(f64, 0), rect(column, &kids, summary, right, 100, 40, 1, Slots.read)[0]);
    const item = comptime blk: {
        var child = label;
        child.margin = 508;
        break :blk child;
    };
    const list = comptime blk: {
        var c = column;
        c.algn = 0;
        break :blk c;
    };
    try std.testing.expectEqual(@as(f64, 0), rect(list, &.{item}, menu, idle, 100, 40, 1, Slots.read)[0]);
    try std.testing.expectEqual(@as(f64, 20), rect(list, &.{item}, menu, click, 100, 40, 1, Slots.read)[0]);
}

pub fn fitScale(fit: u64, x: f32, y: f32) [2]f32 {
    const k = switch (fit) {
        1 => @min(x, y),
        2 => @max(x, y),
        3 => x,
        4 => y,
        5 => 1,
        6 => @min(1, x, y),
        else => return .{ x, y },
    };
    return .{ k, k };
}

pub fn leafBody(a: std.mem.Allocator, parent: i64, node: []const u8, off: [2]f32, w: f32, h: f32, ox: f32, oy: f32, ax: f32, ay: f32) []const u8 {
    return std.fmt.allocPrint(a,
        \\    const r = __lrectL_{d}(s,anim);
        \\    return __packed_layout.contain(r,{s},.{{{d},{d}}},.{{{d},{d}}},.{{{d},{d}}},.{{{d},{d}}});
    , .{ parent, node, off[0], off[1], w, h, ox, oy, ax, ay }) catch unreachable;
}

pub fn contain(r: [4]f64, node: [6]f64, off: [2]f64, size: [2]f64, origin: [2]f64, alignment: [2]f64) [6]f64 {
    const scale = @min(r[2] / size[0], r[3] / size[1]);
    var m = node;
    for (0..2) |i| {
        const shift = (r[i + 2] - size[i] * scale) * (1 + alignment[i]) / 2 + origin[i] * size[i] * scale;
        m[4] += node[2 * i] * shift;
        m[5] += node[2 * i + 1] * shift;
        m[4 + i] += r[i] - off[i];
    }
    for (m[0..4]) |*v| v.* *= scale;
    return m;
}

fn num(props: anytype, key: u16) ?f32 {
    for (props) |p| if (p.key == key) return switch (p.value) {
        .uint => |v| @floatFromInt(v),
        .dbl => |v| v,
        else => null,
    };
    return null;
}

// Absolute boxes use the live containing block without joining its flex row.
pub fn emitAbsolute(out: anytype, pre: []const u8, props: anytype, style: anytype) !void {
    try out.print("    const p = {s}(s,anim);\n", .{pre});
    for (0..2) |i| {
        const k: u16 = @intCast(i);
        try out.print("    const a{d} = __packed_layout.absoluteAxis(p[{d}],p[{d}],{d},{d},", .{ i, i, i + 2, num(props, 7 + k) orelse 0, num(style, 607 + k) orelse 1 });
        for (0..2) |side| {
            const edge: u16 = @intCast(2 * i + side);
            const unit = num(style, 621 + edge);
            const value = num(style, 516 + edge);
            if (unit != null or value != null) try out.print(".{{{d},{d}}}", .{ value orelse 0, unit orelse 1 }) else try out.writeAll("null");
            try out.writeAll(if (side == 0) "," else ");\n");
        }
    }
    try out.writeAll("    return .{a0[0],a1[0],a0[1],a1[1]};\n}\n");
}

pub fn absoluteAxis(pos: f64, span: f64, size: f64, unit: f64, leading: ?[2]f64, trailing: ?[2]f64) [2]f64 {
    const start = if (leading) |e| if (e[1] == 2) span * e[0] / 100 else e[0] else 0;
    const end = if (trailing) |e| if (e[1] == 2) span * e[0] / 100 else e[0] else 0;
    const length = if (unit == 2) span * size / 100 else if (leading != null and trailing != null and size == 0) @max(0, span - start - end) else size;
    return .{ pos + if (leading == null and trailing != null) span - end - length else start, length };
}

test "bottom-pinned zero-height overlay keeps its overflowing leaf centered" {
    const Slots = struct {
        fn read(i: u32, _: void, _: u64) f64 {
            return ([_]f64{ 0, 2, 7, 171.82422, 134.83203 })[i];
        }
    };
    const holder = Container{ .dir = 1, .algn = 2, .gapHS = 0, .gapVS = 0, .padLS = 0, .padRS = 0, .padTS = 0, .padBS = 0 };
    const child = Kid{ .idx = 1, .sw = 0, .sh = 0, .wu = 1, .hu = 1, .hasStyle = 1, .wS = 3, .hS = 4, .display = 0, .margin = 0 };
    const x = absoluteAxis(10, 88, 100, 2, .{ 0, 1 }, .{ 0, 1 });
    const y = absoluteAxis(20, 73, 0, 1, null, .{ 0, 1 });
    var r = rect(holder, &.{child}, {}, 0, x[1], y[1], 1, Slots.read);
    r[0] += x[0];
    r[1] += y[0];
    const m = contain(r, .{ 1, 0, 0, 1, 0, 30 }, .{ 0, 0 }, .{ 200, 200 }, .{ 0, 0 }, .{ 0, 0 });
    try std.testing.expectApproxEqAbs(0.67416015, m[0], 1e-6);
    try std.testing.expectApproxEqAbs(54, m[4] + 100 * m[0], 1e-6);
    try std.testing.expectApproxEqAbs(55.583985, m[5] + 100 * m[3], 1e-6);
}

test "fractional fills share the row in proportion to their weights" {
    const Slots = struct {
        fn read(i: u32, _: void, _: u64) f64 {
            return if (i == 1) 2 else 0;
        }
    };
    const row = Container{ .dir = 1, .algn = 0, .gapHS = 0, .gapVS = 0, .padLS = 0, .padRS = 0, .padTS = 0, .padBS = 0 };
    const cell = Kid{ .idx = 1, .sw = 1, .sh = 1, .wu = 3, .hu = 3, .hasStyle = 1, .wS = 0, .hS = 0, .display = 0, .margin = 0 };
    const first = comptime blk: {
        var kid = cell;
        kid.idx = 0;
        kid.fx = 2;
        break :blk kid;
    };
    const cells = [_]Kid{ first, cell, cell, cell, cell, cell };
    const r = rect(row, &cells, {}, 0, 405, 31, 1, Slots.read);
    try std.testing.expectApproxEqAbs(810.0 / 7.0, r[0], 1e-6);
    try std.testing.expectApproxEqAbs(405.0 / 7.0, r[2], 1e-6);
}

// Only fixed point dimensions can be normalized once at compile time.
pub fn fixedBox(props: anytype, style: anytype) ?[2]f32 {
    var size: [2]f32 = undefined;
    for (0..2) |i| {
        const k: u16 = @intCast(i);
        if ((num(style, 655 + k) orelse 0) != 0 or (num(style, 607 + k) orelse 1) != 1) return null;
        size[i] = num(props, 7 + k) orelse return null;
        if (size[i] <= 0) return null;
    }
    return size;
}

fn pinned(st: anytype, i: u16) bool {
    return num(st, 621 + i) != null or num(st, 516 + i) != null;
}

pub fn pinnedOrigin(props: anytype, st: anytype, w: f32, h: f32) [2]f32 {
    var result: [2]f32 = undefined;
    for (0..2) |i| {
        const axis: u16 = @intCast(i);
        const start = axis * 2;
        result[i] = if (pinned(st, start)) num(st, 516 + start) orelse 0 else if (pinned(st, start + 1))
            (if (i == 0) w else h) - (num(st, 517 + start) orelse 0) - (num(props, 7 + axis) orelse 0)
        else
            0;
    }
    return result;
}

pub fn pinnedRoot(st: anytype, parent: [2]f32) ?[4]f32 {
    if ((num(st, 597) orelse 0) != 2) return null;
    var r: [4]f32 = undefined;
    for (0..2) |i| {
        const axis: u16 = @intCast(i);
        if ((num(st, 607 + axis) orelse 1) != 3) return null;
        const start = 2 * axis;
        if (!pinned(st, start) or !pinned(st, start + 1)) return null;
        const lead = [2]f64{ num(st, 516 + start) orelse 0, num(st, 621 + start) orelse 1 };
        const tail = [2]f64{ num(st, 517 + start) orelse 0, num(st, 622 + start) orelse 1 };
        const a = absoluteAxis(0, parent[i], 0, 3, lead, tail);
        r[i] = @floatCast(a[0]);
        r[i + 2] = @floatCast(a[1]);
    }
    return r;
}

pub fn targetWorld(box: [4]f64, size: [2]f64, ox: f64, oy: f64) [6]f64 {
    return .{ 1, 0, 0, 1, box[0] - size[0] * ox, box[1] - size[1] * oy };
}

// TransformConstraint.targetTransform applies the normalized anchor in
// target space, before either source or destination space conversion.
pub fn anchor(world: [6]f64, box: [4]f64, ox: f64, oy: f64) [6]f64 {
    const x = box[2] * ox;
    const y = box[3] * oy;
    var m = world;
    m[4] += world[0] * x + world[2] * y;
    m[5] += world[1] * x + world[3] * y;
    return m;
}

test "constraint target uses frame origin once and anchors in local axes" {
    const box = [4]f64{ 70, 90, 30, 20 };
    const m = targetWorld(box, .{ 100, 120 }, 0.5, 0.5);
    try std.testing.expectEqual([6]f64{ 1, 0, 0, 1, 35, 50 }, anchor(m, box, 0.5, 1));
    try std.testing.expectEqual([6]f64{ 0, 1, -1, 0, 0, 45 }, anchor(.{ 0, 1, -1, 0, 20, 30 }, box, 0.5, 1));
}

/// Text::localBounds offsets the measured box by the text origin. Attach
/// the normalized constraint in local coordinates before space conversion.
pub fn textTarget(a: std.mem.Allocator, world: []const u8, props: anytype, size: [2]f32, x: []const u8, y: []const u8, comptime literal: anytype) []const u8 {
    return std.fmt.allocPrint(a, "__mm6({s}, .{{1,0,0,1,({s} - {s}) * {s},({s} - {s}) * {s}}})", .{
        world, x,                                    literal(a, num(props, 366) orelse 0), literal(a, size[0]),
        y,     literal(a, num(props, 367) orelse 0), literal(a, size[1]),
    }) catch unreachable;
}

/// In a single-child flex line that fills both axes the outer box is
/// already solved. Point margins inset the child's border box on each side.
pub fn insetFill(box: [4]f32, style: anytype) [4]f32 {
    var margins: [4]f32 = undefined;
    for (&margins, 0..) |*edge, i| {
        edge.* = num(style, @intCast(508 + i)) orelse 0;
        if (edge.* != 0 and (num(style, @intCast(613 + i)) orelse 0) != 1) return box;
    }
    return .{ box[0] + margins[0], box[1] + margins[2], @max(0, box[2] - margins[0] - margins[1]), @max(0, box[3] - margins[2] - margins[3]) };
}
