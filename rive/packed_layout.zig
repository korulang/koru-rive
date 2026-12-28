// Packed flex layout. Slot values belong to the mounted occurrence and
// are sampled under its animation mask, including discrete style changes.
const std = @import("std");
pub const Container = struct { dir: u32, gapHS: u32, gapVS: u32, padLS: u32, padRS: u32, padTS: u32, padBS: u32, algn: u32 };
pub const Kid = struct { idx: u32, sw: f64, sh: f64, wu: f64, hu: f64, hasStyle: f64, wS: u32, hS: u32, display: u32, margin: u32 };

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
    if (cw <= 0 or ch <= 0) return .{ 0, 0, 0, 0 };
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
            nFill += 1;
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
        groupMain += if (msA[k] == 1) fillShare else if (mu == 2) mdA[k] * availMain / 100 else mdA[k];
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
        const mainSz = if (msA[k] == 1) fillShare else if (mu == 2) mdA[k] * availMain / 100 else mdA[k];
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

test "Summary sides and ListItem margin use the occurrence mask" {
    const Slots = struct {
        fn read(slot: u32, _: void, mask: u64) f64 {
            const right = mask == 1;
            return switch (slot) {
                598 => if (right) 3 else 2,
                632 => if (right) 3 else 5,
                508 => if (right) 20 else 0,
                7 => 30,
                8 => 10,
                else => 0,
            };
        }
    };
    const row = Container{ .dir = 598, .algn = 0, .gapHS = 0, .gapVS = 0, .padLS = 0, .padRS = 0, .padTS = 0, .padBS = 0 };
    const label = Kid{ .idx = 1, .sw = 0, .sh = 0, .wu = 1, .hu = 1, .hasStyle = 1, .wS = 7, .hS = 8, .display = 0, .margin = 0 };
    const kids = [_]Kid{ label, .{ .idx = 2, .sw = 0, .sh = 0, .wu = 1, .hu = 1, .hasStyle = 1, .wS = 7, .hS = 8, .display = 0, .margin = 0 } };
    try std.testing.expectEqual(@as(f64, 0), rect(row, &kids, {}, 0, 100, 40, 1, Slots.read)[0]);
    try std.testing.expectEqual(@as(f64, 70), rect(row, &kids, {}, 1, 100, 40, 1, Slots.read)[0]);
    const column = comptime blk: {
        var c = row;
        c.dir = 0;
        c.algn = 632;
        break :blk c;
    };
    try std.testing.expectEqual(@as(f64, 70), rect(column, &kids, {}, 0, 100, 40, 1, Slots.read)[0]);
    try std.testing.expectEqual(@as(f64, 0), rect(column, &kids, {}, 1, 100, 40, 1, Slots.read)[0]);
    const item = comptime blk: {
        var child = label;
        child.margin = 508;
        break :blk child;
    };
    try std.testing.expectEqual(@as(f64, 20), rect(column, &.{item}, {}, 1, 100, 40, 1, Slots.read)[0]);
}
