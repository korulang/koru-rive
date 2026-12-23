// Pair spacing for printable Latin text including variable pair advances.
// All offsets are relative to the bounded table, never the whole font.
const std = @import("std");

fn be16(d: []const u8, o: usize) ?u16 {
    if (o > d.len or d.len - o < 2) return null;
    return (@as(u16, d[o]) << 8) | d[o + 1];
}
fn be32(d: []const u8, o: usize) ?u32 {
    if (o > d.len or d.len - o < 4) return null;
    return (@as(u32, d[o]) << 24) | (@as(u32, d[o + 1]) << 16) | (@as(u32, d[o + 2]) << 8) | d[o + 3];
}
fn off16(d: []const u8, base: usize, rel: usize) ?usize {
    return base + @as(usize, be16(d, base + rel) orelse return null);
}
fn off32(d: []const u8, base: usize, rel: usize) ?usize {
    return base + @as(usize, be32(d, base + rel) orelse return null);
}

fn tagIs(d: []const u8, o: usize, tag: [4]u8) bool {
    return o + 4 <= d.len and std.mem.eql(u8, d[o .. o + 4], &tag);
}

// Coverage table -> coverage index of gid (the index PairPos fmt1 uses to
// pick its PairSet), or null when absent. Formats 1 (array) and 2 (ranges).
fn coverageIndex(d: []const u8, cov: usize, gid: u16) ?u16 {
    const fmt = be16(d, cov) orelse return null;
    if (fmt == 1) {
        const n = be16(d, cov + 2) orelse return null;
        var i: u16 = 0;
        while (i < n) : (i += 1) {
            const g = be16(d, cov + 4 + @as(usize, i) * 2) orelse return null;
            if (g == gid) return i;
        }
        return null;
    }
    if (fmt == 2) {
        const n = be16(d, cov + 2) orelse return null;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const r = cov + 4 + i * 6;
            const start = be16(d, r) orelse return null;
            const end = be16(d, r + 2) orelse return null;
            const covIdx = be16(d, r + 4) orelse return null;
            if (gid >= start and gid <= end)
                return std.math.add(u16, covIdx, gid - start) catch null;
        }
        return null;
    }
    return null;
}

// ClassDef table -> class value for gid. Class 0 is the catch-all row and
// is a valid matrix index, so misses return 0, not failure.
fn classOf(d: []const u8, cd: usize, gid: u16) ?u16 {
    const fmt = be16(d, cd) orelse return null;
    if (fmt == 1) {
        const start = be16(d, cd + 2) orelse return null;
        const n = be16(d, cd + 4) orelse return null;
        if (gid < start or gid - start >= n) return 0;
        return be16(d, cd + 6 + @as(usize, gid - start) * 2);
    }
    if (fmt == 2) {
        const n = be16(d, cd + 2) orelse return null;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const r = cd + 4 + i * 6;
            const start = be16(d, r) orelse return null;
            const end = be16(d, r + 2) orelse return null;
            if (gid >= start and gid <= end) return be16(d, r + 4);
        }
    }
    return if (fmt == 2) 0 else null;
}

// One normalized axis is active, as in ttf.setWeight. GPOS VariationIndex
// records address rows of the GDEF ItemVariationStore, not the gvar tuples.
pub const Variation = struct {
    store: []const u8,
    regions: []const u8,
    axes: usize,
    axis: usize,
    coord: f32,

    pub fn init(gdef: []const u8, axes: usize, axis: usize, coord: f32) ?Variation {
        if (axis >= axes or axes > 64 or coord == 0 or be32(gdef, 0) != 0x00010003) return null;
        const offset = be32(gdef, 14) orelse return null;
        if (offset < 18 or offset >= gdef.len) return null;
        const store = gdef[offset..];
        if (be16(store, 0) != 1) return null;
        const ro = be32(store, 2) orelse return null;
        if (ro == 0 or ro >= store.len) return null;
        const regions = store[ro..];
        if ((be16(regions, 0) orelse return null) != axes) return null;
        return .{ .store = store, .regions = regions, .axes = axes, .axis = axis, .coord = @floor(coord * 16384 + 0.5) };
    }

    fn scalar(self: Variation, region: usize) ?f32 {
        if (region >= (be16(self.regions, 2) orelse return null)) return null;
        const base = 4 + region * self.axes * 6;
        if (base + self.axes * 6 > self.regions.len) return null;
        var factor: f32 = 1;
        for (0..self.axes) |i| {
            const p = base + i * 6;
            const peak: f32 = @floatFromInt(@as(i16, @bitCast(be16(self.regions, p + 2).?)));
            if (peak == 0) continue;
            if (i != self.axis) return 0;
            const x = self.coord;
            if (x == peak) continue;
            const lo: f32 = @floatFromInt(@as(i16, @bitCast(be16(self.regions, p).?)));
            const hi: f32 = @floatFromInt(@as(i16, @bitCast(be16(self.regions, p + 4).?)));
            if (lo > peak or peak > hi or (lo < 0 and hi > 0)) continue;
            if (x <= lo or x >= hi) return 0;
            factor = if (x < peak) (x - lo) / (peak - lo) else (hi - x) / (hi - peak);
        }
        return factor;
    }

    fn delta(self: Variation, outer: usize, inner: usize) ?i32 {
        return @intFromFloat(@floor((self.rawDelta(outer, inner) orelse return null) + 0.5));
    }

    fn rawDelta(self: Variation, outer: usize, inner: usize) ?f32 {
        const d = self.store;
        if (outer >= (be16(d, 6) orelse return null)) return null;
        const p: usize = be32(d, 8 + outer * 4) orelse return null;
        if (p == 0 or inner >= (be16(d, p) orelse return null)) return null;
        const flags = be16(d, p + 2) orelse return null;
        const words: usize = flags & 0x7fff;
        const count: usize = be16(d, p + 4) orelse return null;
        if (words > count) return null;
        // LONG_WORDS switches the two signed widths from 16/8 to 32/16.
        const unit: usize = if (flags & 0x8000 != 0) 2 else 1;
        const stride = (words + count) * unit;
        var pos = p + 6 + count * 2 + inner * stride;
        if (pos + stride > d.len) return null;
        var sum: f32 = 0;
        for (0..count) |i| {
            const region = be16(d, p + 6 + i * 2).?;
            const width = if (i < words) 2 * unit else unit;
            const value: i32 = switch (width) {
                1 => @as(i8, @bitCast(d[pos])),
                2 => @as(i16, @bitCast(be16(d, pos).?)),
                4 => @bitCast(be32(d, pos).?),
                else => unreachable,
            };
            sum += @as(f32, @floatFromInt(value)) * (self.scalar(region) orelse return null);
            pos += width;
        }
        if (!std.math.isFinite(sum) or @abs(sum) >= 2147483648.0) return null;
        return sum;
    }
};

// Rive sets HarfBuzz's font scale to 2048. Integer design metrics
// use its truncated 16.16 multiplier, while VariationIndex adjustments
// use the floating multiplier and are rounded separately.
pub const Grid = struct {
    upem: u16,
    pub const size = 2048;

    pub fn units(self: Grid, value: i32) i32 {
        const mul = (size << 16) / @as(u32, self.upem);
        return @intCast((@as(i64, value) * mul + 32768) >> 16);
    }

    fn pair(self: Grid, value: i32, variation: ?Variation, device: ?[2]u16) i32 {
        const base = self.units(value);
        const v = variation orelse return base;
        const index = device orelse return base;
        const delta = v.rawDelta(index[0], index[1]) orelse return base;
        const scaled = delta * (@as(f32, size) / @as(f32, @floatFromInt(self.upem)));
        if (@abs(scaled) >= 2147483648.0) return base;
        return base +| @as(i32, @intFromFloat(@round(scaled)));
    }
};

fn pairAdvance(d: []const u8, base: usize, rec: usize, format: u16, variation: ?Variation, grid: ?Grid) ?i32 {
    const advance: i32 = @as(i16, @bitCast(be16(d, rec) orelse return null));
    const index: ?[2]u16 = device: {
        if (format != 0x44) break :device null;
        const pos = base + @as(usize, be16(d, rec + 2) orelse break :device null);
        if (pos == base or be16(d, pos + 4) != 0x8000) break :device null;
        break :device .{ be16(d, pos).?, be16(d, pos + 2).? };
    };
    if (grid) |scale| return scale.pair(advance, variation, index);
    const v = variation orelse return advance;
    const ids = index orelse return advance;
    return advance +| (v.delta(ids[0], ids[1]) orelse 0);
}

fn pairPosAdjust(d: []const u8, pp: usize, first: u16, second: u16, variation: ?Variation, grid: ?Grid) ?i32 {
    const cov = off16(d, pp, 2) orelse return null;
    const covIdx = coverageIndex(d, cov, first) orelse return null;
    const fmt = be16(d, pp) orelse return null;
    const vf1 = be16(d, pp + 4) orelse return null;
    const vf2 = be16(d, pp + 6) orelse return null;
    // Static horizontal advance, optionally followed by its device offset.
    // Device offsets are relative to the PairSet for format 1 and PairPos for format 2.
    if ((vf1 != 4 and vf1 != 0x44) or vf2 != 0) return null;
    const size: usize = if (vf1 == 4) 2 else 4;
    if (fmt == 1) {
        const pairSetCount = be16(d, pp + 8) orelse return null;
        if (covIdx >= pairSetCount) return null;
        const ps = off16(d, pp, 10 + @as(usize, covIdx) * 2) orelse return null;
        const n = be16(d, ps) orelse return null;
        const stride = 2 + size;
        var i: usize = 0;
        while (i < n) : (i += 1) {
            const rec = ps + 2 + i * stride;
            const g2 = be16(d, rec) orelse return null;
            if (g2 == second) {
                return pairAdvance(d, ps, rec + 2, vf1, variation, grid);
            }
        }
        // First glyph covered but the pair is absent: this subtable does not
        // match, so the lookup falls through to the next subtable.
        return null;
    }
    if (fmt == 2) {
        const cd1 = off16(d, pp, 8) orelse return null;
        const cd2 = off16(d, pp, 10) orelse return null;
        const c1n = be16(d, pp + 12) orelse return null;
        const c2n = be16(d, pp + 14) orelse return null;
        const c1 = classOf(d, cd1, first) orelse return null;
        const c2 = classOf(d, cd2, second) orelse return null;
        if (c1 >= c1n or c2 >= c2n) return null;
        const stride = size;
        const rec = pp + 16 + (@as(usize, c1) * @as(usize, c2n) + @as(usize, c2)) * stride;
        return pairAdvance(d, pp, rec, vf1, variation, grid);
    }
    return null;
}

// Select the default Latin language system once per font. A kern feature
// belonging to a different script must not move these glyphs.
fn tagged(d: []const u8, list: usize, tag: [4]u8) ?usize {
    const n = be16(d, list) orelse return null;
    for (0..n) |i| {
        const offset = 2 + i * 6;
        if (tagIs(d, list + offset, tag)) return off16(d, list, offset + 4);
    }
    return null;
}

pub const Kerning = union(enum) {
    gpos: LayoutFeature,
    pairs: []const u8,

    pub fn init(d: []const u8) ?Kerning {
        return .{ .gpos = LayoutFeature.init(d, "kern".*) orelse return null };
    }

    // Only version 0 with one horizontal format-0 subtable. Exclude
    // cross-stream, minimum, override and multi-table composition.
    pub fn legacy(d: []const u8) ?Kerning {
        if (d.len < 18 or be32(d, 0) != 1 or be16(d, 4) != 0 or be16(d, 8) != 1) return null;
        const size: usize = be16(d, 6).?;
        const count: usize = be16(d, 10).?;
        if (size > d.len - 4 or size < 14 + count * 6) return null;
        return .{ .pairs = d[18..][0 .. count * 6] };
    }

    pub fn adjust(self: Kerning, first: u16, second: u16) i32 {
        return self.adjustAt(first, second, null);
    }

    pub fn adjustAt(self: Kerning, first: u16, second: u16, variation: ?Variation) i32 {
        return self.adjustScaled(first, second, variation, null);
    }

    pub fn adjustScaled(self: Kerning, first: u16, second: u16, variation: ?Variation, grid: ?Grid) i32 {
        const pairs = switch (self) {
            .gpos => |g| return g.adjust(first, second, variation, grid),
            .pairs => |p| p,
        };
        const key = (@as(u32, first) << 16) | second;
        var lo: usize = 0;
        var hi = pairs.len / 6;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const pair = be32(pairs, mid * 6).?;
            if (pair == key) return @as(i16, @bitCast(be16(pairs, mid * 6 + 4).?));
            if (pair < key) lo = mid + 1 else hi = mid;
        }
        return 0;
    }
};

pub const LayoutFeature = struct {
    data: []const u8,
    feature: usize,
    lookups: usize,

    pub fn init(d: []const u8, tag: [4]u8) ?LayoutFeature {
        const scripts = off16(d, 0, 4) orelse return null;
        const features = off16(d, 0, 6) orelse return null;
        const lookups = off16(d, 0, 8) orelse return null;
        const script = tagged(d, scripts, "latn".*) orelse tagged(d, scripts, "DFLT".*) orelse return null;
        const lang = off16(d, script, 0) orelse return null;
        if (lang == script) return null;
        const n = be16(d, lang + 4) orelse return null;
        const count = be16(d, features) orelse return null;
        for (0..n) |i| {
            const index: usize = be16(d, lang + 6 + i * 2) orelse return null;
            if (index >= count) return null;
            const record = 2 + index * 6;
            if (!tagIs(d, features + record, tag)) continue;
            const feature = off16(d, features, record + 4) orelse return null;
            return .{ .data = d, .feature = feature, .lookups = lookups };
        }
        return null;
    }

    fn lookupAt(self: LayoutFeature, index: usize, kind: u16) ?usize {
        const d = self.data;
        if (index >= (be16(d, self.lookups) orelse return null)) return null;
        const pos = off16(d, self.lookups, 2 + index * 2) orelse return null;
        if (be16(d, pos) != kind or be16(d, pos + 2) != 0) return null;
        return pos;
    }

    // GSUB calt subset: one unfiltered chaining lookup, format 3,
    // one input followed by lookahead, invoking a single substitution.
    pub fn alternate(self: LayoutFeature, gid: u16, following: []const u16) ?u16 {
        const d = self.data;
        if (be16(d, self.feature + 2) != 1) return null;
        const chain = self.lookupAt(be16(d, self.feature + 4) orelse return null, 6) orelse return null;
        rules: for (0..be16(d, chain + 4) orelse return null) |i| {
            const r = off16(d, chain, 6 + 2 * i) orelse return null;
            if (be16(d, r) != 3 or be16(d, r + 2) != 0 or be16(d, r + 4) != 1) continue;
            _ = coverageIndex(d, off16(d, r, 6) orelse return null, gid) orelse continue;
            const n: usize = be16(d, r + 8) orelse return null;
            if (n > following.len) continue;
            for (following[0..n], 0..) |next, j| {
                _ = coverageIndex(d, off16(d, r, 10 + 2 * j) orelse return null, next) orelse continue :rules;
            }
            const rec = r + 10 + 2 * n;
            if (be16(d, rec) != 1 or be16(d, rec + 2) != 0) return null;
            const single = self.lookupAt(be16(d, rec + 4) orelse return null, 1) orelse return null;
            for (0..be16(d, single + 4) orelse return null) |j| {
                const sub = off16(d, single, 6 + 2 * j) orelse return null;
                const k: usize = coverageIndex(d, off16(d, sub, 2) orelse return null, gid) orelse continue;
                return switch (be16(d, sub) orelse return null) {
                    1 => gid +% (be16(d, sub + 4) orelse return null),
                    2 => if (k < (be16(d, sub + 4) orelse return null)) be16(d, sub + 6 + 2 * k) else null,
                    else => null,
                };
            }
            return null;
        }
        return null;
    }

    pub fn adjust(self: LayoutFeature, first: u16, second: u16, variation: ?Variation, grid: ?Grid) i32 {
        const d = self.data;
        const count = be16(d, self.lookups) orelse return 0;
        const n = be16(d, self.feature + 2) orelse return 0;
        var total: i32 = 0;
        for (0..n) |i| {
            const index: usize = be16(d, self.feature + 4 + 2 * i) orelse return 0;
            if (index >= count) return 0;
            const lookup = off16(d, self.lookups, 2 + index * 2) orelse return 0;
            const kind = be16(d, lookup) orelse return 0;
            if (kind != 2 and kind != 9) continue;
            const subCount = be16(d, lookup + 4) orelse return 0;
            for (0..subCount) |j| {
                var sub = off16(d, lookup, 6 + j * 2) orelse return 0;
                if (kind == 9) {
                    if (be16(d, sub) != 1 or be16(d, sub + 2) != 2) continue;
                    sub = off32(d, sub, 4) orelse return 0;
                }
                if (pairPosAdjust(d, sub, first, second, variation, grid)) |delta| {
                    total +|= delta;
                    break;
                }
            }
        }
        return total;
    }
};

test "legacy pairs respect subtable bounds and coverage" {
    var d = [_]u8{ 0, 0, 0, 1, 0, 0, 0, 20, 0, 1, 0, 1, 0, 6, 0, 0, 0, 0, 0, 2, 0, 3, 255, 253 };
    const kern = Kerning.legacy(&d).?;
    try std.testing.expectEqual(-3, kern.adjust(2, 3));
    try std.testing.expectEqual(0, kern.adjust(3, 2));
    for (0..d.len) |len| try std.testing.expect(Kerning.legacy(d[0..len]) == null);
    d[7] = 19;
    try std.testing.expect(Kerning.legacy(&d) == null);
    d[7] = 20;
    d[9] = 5;
    try std.testing.expect(Kerning.legacy(&d) == null);
}

test "PairSet devices use the set base, partial variation data keeps static kerning" {
    // One axis, one region peaking at +1. Item 1 has delta -30.
    const gdef = [_]u8{
        0,    1, 0,    3, 0, 0,  0, 0, 0, 0, 0, 0,  0,  0,   0, 0, 0, 18,
        0,    1, 0,    0, 0, 12, 0, 1, 0, 0, 0, 22, 0,  1,   0, 1, 0, 0,
        0x40, 0, 0x40, 0, 0, 2,  0, 0, 0, 1, 0, 0,  10, 226,
    };
    var pp = [_]u8{
        0,    1, 0, 26, 0,    0x44, 0, 0, 0, 1, 0, 12,
        0,    1, 0, 4,  0xff, 0xf6, 0, 8, 0, 0, 0, 1,
        0x80, 0, 0, 1,  0,    1,    0, 3,
    };
    const v = Variation.init(&gdef, 1, 0, 0.5).?;
    try std.testing.expectEqual(-25, pairPosAdjust(&pp, 0, 3, 4, v, null).?);
    for (0..gdef.len) |n| {
        const truncated = Variation.init(gdef[0..n], 1, 0, 0.5);
        try std.testing.expectEqual(-10, pairPosAdjust(&pp, 0, 3, 4, truncated, null).?);
    }
    pp[23] = 2; // Bad inner index.
    try std.testing.expectEqual(-10, pairPosAdjust(&pp, 0, 3, 4, v, null).?);
    pp[23] = 1;
    pp[24] = 0; // Non-variation Device table.
    pp[25] = 1;
    try std.testing.expectEqual(-10, pairPosAdjust(&pp, 0, 3, 4, v, null).?);
}

test "variation rows combine long and short deltas before rounding" {
    // Two regions, one flat on the active axis and one at half support.
    const regions = [_]u8{ 0, 1, 0, 2, 0, 0, 0, 0, 0, 0, 0xc0, 0, 0xc0, 0, 0, 0 };
    const store = [_]u8{
        0, 1, 0,    0,    0, 0, 0, 1, 0, 0, 0, 12,
        0, 1, 0x80, 1,    0, 2, 0, 0, 0, 1, 0, 1,
        0, 0, 0xff, 0xfd,
    };
    var v = Variation{ .store = &store, .regions = &regions, .axes = 1, .axis = 0, .coord = -8192 };
    try std.testing.expectEqual(65535, v.delta(0, 0).?);
    var negative = store;
    @memset(negative[22..26], 0);
    v.store = &negative;
    try std.testing.expectEqual(-1, v.delta(0, 0).?);
}
