// Pair spacing for printable Latin text at default font coordinates.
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
    return o + 4 <= d.len and std.mem.eql(u8, d[o..o + 4], &tag);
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

fn pairPosAdjust(d: []const u8, pp: usize, first: u16, second: u16) ?i32 {
    const cov = off16(d, pp, 2) orelse return null;
    const covIdx = coverageIndex(d, cov, first) orelse return null;
    const fmt = be16(d, pp) orelse return null;
    const vf1 = be16(d, pp + 4) orelse return null;
    const vf2 = be16(d, pp + 6) orelse return null;
    // Static horizontal advance, optionally followed by its device offset.
    // Device/variation deltas and second-glyph positioning need a shaper.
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
                const val1 = rec + 2;
                return @as(i16, @bitCast(be16(d, val1) orelse return null));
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
        return @as(i16, @bitCast(be16(d, rec) orelse return null));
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
    gpos: Gpos,
    pairs: []const u8,

    pub fn init(d: []const u8) ?Kerning {
        return .{ .gpos = Gpos.init(d) orelse return null };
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
        const pairs = switch (self) {
            .gpos => |g| return g.adjust(first, second),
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

const Gpos = struct {
    data: []const u8,
    feature: usize,
    lookups: usize,

    pub fn init(d: []const u8) ?Gpos {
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
            if (!tagIs(d, features + record, "kern".*)) continue;
            const feature = off16(d, features, record + 4) orelse return null;
            return .{ .data = d, .feature = feature, .lookups = lookups };
        }
        return null;
    }

    pub fn adjust(self: Gpos, first: u16, second: u16) i32 {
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
                if (pairPosAdjust(d, sub, first, second)) |delta| {
                    total += delta;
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
