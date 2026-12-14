// Minimal TrueType (glyf/loca) glyph-outline parser for Rive text. Handles
// simple glyphs (compound glyphs and CFF/OTTO outlines are out of scope for
// now). Big-endian per the TTF spec.
const std = @import("std");
const Kerning = @import("kerning.zig").Kerning;

pub const Pt = struct { x: f32, y: f32, on: bool };

pub const Font = struct {
    data: []const u8,
    num_glyphs: u16,
    units_per_em: u16,
    cmap_off: usize,
    loca_off: usize,
    glyf_off: usize,
    hmtx_off: usize,
    num_hmetrics: u16,
    ascent: i16,
    descent: i16,
    line_gap: i16,
    long_loca: bool,
    kerning: ?Kerning = null,
};

fn u16be(d: []const u8, o: usize) u16 {
    if (o + 2 > d.len) return 0;
    return (@as(u16, d[o]) << 8) | d[o + 1];
}
fn i16be(d: []const u8, o: usize) i16 {
    return @bitCast(u16be(d, o));
}
fn u32be(d: []const u8, o: usize) u32 {
    if (o + 4 > d.len) return 0;
    return (@as(u32, d[o]) << 24) | (@as(u32, d[o + 1]) << 16) | (@as(u32, d[o + 2]) << 8) | d[o + 3];
}

pub fn parse(data: []const u8) ?Font {
    if (data.len < 12) return null;
    const num_tables = u16be(data, 4);
    var head_off: ?usize = null;
    var maxp_off: ?usize = null;
    var hhea_off: ?usize = null;
    var cmap_off: ?usize = null;
    var loca_off: ?usize = null;
    var glyf_off: ?usize = null;
    var gpos: ?[]const u8 = null;
    var legacy: ?[]const u8 = null;
    var hmtx_off: ?usize = null;
    var i: usize = 0;
    while (i < num_tables) : (i += 1) {
        const rec = 12 + i * 16;
        if (rec + 16 > data.len) break;
        const tag = data[rec..rec + 4];
        const off: usize = @intCast(u32be(data, rec + 8));
        const positioning = std.mem.eql(u8, tag, "GPOS");
        if (positioning or std.mem.eql(u8, tag, "kern")) {
            const size: usize = u32be(data, rec + 12);
            const table = if (off <= data.len and size <= data.len - off) data[off..][0..size] else &.{};
            if (positioning) gpos = table else legacy = table;
        }
        if (std.mem.eql(u8, tag, "head")) head_off = off;
        if (std.mem.eql(u8, tag, "maxp")) maxp_off = off;
        if (std.mem.eql(u8, tag, "hhea")) hhea_off = off;
        if (std.mem.eql(u8, tag, "cmap")) cmap_off = off;
        if (std.mem.eql(u8, tag, "loca")) loca_off = off;
        if (std.mem.eql(u8, tag, "glyf")) glyf_off = off;
        if (std.mem.eql(u8, tag, "hmtx")) hmtx_off = off;
    }
    const ho = head_off orelse return null;
    const mo = maxp_off orelse return null;
    return .{
        .data = data,
        .kerning = if (gpos) |g| Kerning.init(g) else if (legacy) |k| Kerning.legacy(k) else null,
        .num_glyphs = u16be(data, mo + 4),
        .units_per_em = u16be(data, ho + 18),
        .cmap_off = cmap_off orelse return null,
        .loca_off = loca_off orelse return null,
        .glyf_off = glyf_off orelse return null,
        .hmtx_off = hmtx_off orelse return null,
        .num_hmetrics = if (hhea_off) |hh| u16be(data, hh + 34) else 0,
        .ascent = if (hhea_off) |hh| i16be(data, hh + 4) else 0,
        .descent = if (hhea_off) |hh| i16be(data, hh + 6) else 0,
        .line_gap = if (hhea_off) |hh| i16be(data, hh + 8) else 0,
        .long_loca = i16be(data, ho + 50) != 0,
    };
}

// cmap format 4 char -> glyph index.
pub fn glyphIndex(font: *const Font, cp: u21) ?u16 {
    const d = font.data;
    const base = font.cmap_off;
    if (base + 4 > d.len) return null;
    const ntables = u16be(d, base + 2);
    var best: ?usize = null;
    var i: usize = 0;
    while (i < ntables) : (i += 1) {
        const rec = base + 4 + i * 8;
        if (rec + 8 > d.len) break;
        const platform = u16be(d, rec);
        const encoding = u16be(d, rec + 2);
        const sub = base + @as(usize, @intCast(u32be(d, rec + 4)));
        if (sub + 2 > d.len) continue;
        if (u16be(d, sub) != 4) continue;
        if (best == null or (platform == 3 and encoding == 1) or (platform == 0)) best = sub;
        if (platform == 3 and encoding == 1) break;
    }
    const s = best orelse return null;
    const segx2 = u16be(d, s + 6);
    const seg = segx2 / 2;
    const end_base = s + 14;
    const start_base = end_base + segx2 + 2;
    const delta_base = start_base + segx2;
    const range_base = delta_base + segx2;
    const c: u16 = @intCast(cp & 0xFFFF);
    var j: usize = 0;
    while (j < seg) : (j += 1) {
        const end = u16be(d, end_base + j * 2);
        if (c > end) continue;
        const start = u16be(d, start_base + j * 2);
        if (c < start) return null;
        const delta = i16be(d, delta_base + j * 2);
        const ro = u16be(d, range_base + j * 2);
        if (ro == 0) return @intCast(@as(u16, @intCast(@as(i32, c) + delta)) & 0xFFFF);
        const addr = range_base + j * 2 + ro + (c - start) * 2;
        if (addr + 2 > d.len) return null;
        const g = u16be(d, addr);
        if (g == 0) return null;
        return @intCast(@as(u16, @intCast(@as(i32, g) + delta)) & 0xFFFF);
    }
    return null;
}

pub fn advance(font: *const Font, gid: u16) f32 {
    const d = font.data;
    if (font.num_hmetrics == 0) return 0;
    const n = @min(gid, font.num_hmetrics - 1);
    return @floatFromInt(u16be(d, font.hmtx_off + @as(usize, n) * 4));
}

// Measure and draw with the same step between visible origins. Applying
// the full legacy pair to the preceding step also preserves line width.
pub fn runAdvance(font: *const Font, gid: u16, bytes: []const u8, index: usize) f32 {
    const base = advance(font, gid);
    const kern = font.kerning orelse return base;
    if (index + 1 >= bytes.len or !std.ascii.isPrint(bytes[index]) or !std.ascii.isPrint(bytes[index + 1])) return base;
    const next = glyphIndex(font, bytes[index + 1]) orelse return base;
    if (gid == 0 or next == 0) return base;
    return base + @as(f32, @floatFromInt(kern.adjust(gid, next)));
}

pub fn glyphRange(font: *const Font, gid: u16) ?struct { start: usize, end: usize } {
    const li: usize = gid;
    var start: usize = undefined;
    var end: usize = undefined;
    if (font.long_loca) {
        start = @intCast(u32be(font.data, font.loca_off + li * 4));
        end = @intCast(u32be(font.data, font.loca_off + (li + 1) * 4));
    } else {
        start = @as(usize, u16be(font.data, font.loca_off + li * 2)) * 2;
        end = @as(usize, u16be(font.data, font.loca_off + (li + 1) * 2)) * 2;
    }
    return .{ .start = start, .end = end };
}

pub const Outline = struct {
    // Contours as ordered point lists (x,y in font units, on-curve flag).
    contours: []Contour,
};
pub const Contour = struct { pts: []Pt };

// Extract a simple glyph's contours. Returns null for compound glyphs.
pub fn glyphOutline(font: *const Font, gid: u16, alloc: std.mem.Allocator) ?Outline {
    const d = font.data;
    const r = glyphRange(font, gid) orelse return null;
    if (r.end <= r.start or r.start + 10 > d.len) return null;
    const gbase = font.glyf_off + r.start;
    const ncont = i16be(d, gbase);
    if (ncont < 0) return null; // compound glyph
    if (ncont == 0) return .{ .contours = &.{} };
    const nc: usize = @intCast(ncont);
    var ends = alloc.alloc(u16, nc) catch return null;
    var p: usize = gbase + 10;
    var k: usize = 0;
    while (k < nc) : (k += 1) { ends[k] = u16be(d, p); p += 2; }
    const npts: usize = @as(usize, ends[nc - 1]) + 1;
    const instr_len = u16be(d, p);
    p += 2 + @as(usize, instr_len);
    var flags = alloc.alloc(u8, npts) catch return null;
    var fi: usize = 0;
    while (fi < npts) {
        if (p >= d.len) return null;
        const f = d[p];
        p += 1;
        flags[fi] = f;
        fi += 1;
        if (f & 0x08 != 0) {
            if (p >= d.len) return null;
            const rep = d[p];
            p += 1;
            var rr: usize = 0;
            while (rr < rep and fi < npts) : (rr += 1) { flags[fi] = f; fi += 1; }
        }
    }
    var xs = alloc.alloc(i32, npts) catch return null;
    var acc: i32 = 0;
    fi = 0;
    while (fi < npts) : (fi += 1) {
        const f = flags[fi];
        var delta: i32 = 0;
        if (f & 0x02 != 0) { // X_SHORT_VECTOR
            if (p >= d.len) return null;
            const v: i32 = d[p];
            p += 1;
            delta = if (f & 0x10 != 0) v else -v; // X_SAME_OR_POSITIVE
        } else if (f & 0x10 == 0) { // not short, not same -> int16
            if (p + 2 > d.len) return null;
            delta = i16be(d, p);
            p += 2;
        }
        acc += delta;
        xs[fi] = acc;
    }
    var ys = alloc.alloc(i32, npts) catch return null;
    acc = 0;
    fi = 0;
    while (fi < npts) : (fi += 1) {
        const f = flags[fi];
        var delta: i32 = 0;
        if (f & 0x04 != 0) { // Y_SHORT_VECTOR
            if (p >= d.len) return null;
            const v: i32 = d[p];
            p += 1;
            delta = if (f & 0x20 != 0) v else -v; // Y_SAME_OR_POSITIVE
        } else if (f & 0x20 == 0) { // not short, not same -> int16
            if (p + 2 > d.len) return null;
            delta = i16be(d, p);
            p += 2;
        }
        acc += delta;
        ys[fi] = acc;
    }
    var out = alloc.alloc(Contour, nc) catch return null;
    var start: usize = 0;
    k = 0;
    while (k < nc) : (k += 1) {
        const end: usize = ends[k];
        const cnt = end + 1 - start;
        var pts = alloc.alloc(Pt, cnt) catch return null;
        var q: usize = 0;
        while (q < cnt) : (q += 1) {
            const idx = start + q;
            pts[q] = .{ .x = @floatFromInt(xs[idx]), .y = @floatFromInt(ys[idx]), .on = (flags[idx] & 0x01) != 0 };
        }
        out[k] = .{ .pts = pts };
        start = end + 1;
    }
    return .{ .contours = out };
}

fn checkSteps(asset: []const u8, face: usize, text: []const u8, expected: []const u16) !void {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, asset, 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    try std.testing.expectEqual(text.len, expected.len);
    var ordinal: usize = 0;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            const font = parse(prop.value.bytes) orelse continue;
            if (ordinal != face) {
                ordinal += 1;
                continue;
            }
            for (text, expected, 0..) |byte, width, index| {
                const gid = glyphIndex(&font, byte) orelse return error.MissingGlyph;
                try std.testing.expectEqual(@as(f32, @floatFromInt(width)), runAdvance(&font, gid, text, index));
            }
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "default Latin GPOS advances agree with HarfBuzz on embedded faces" {
    // hb-shape -O json --no-glyph-names on the first embedded TrueType face.
    const assets = "rive-cpp/tests/unit_tests/assets/";
    const buckets = assets ++ "text_effect_opacity_buckets.riv";
    try checkSteps(buckets, 0, "afafafaf", &.{ 1588, 972, 1588, 972, 1588, 972, 1588, 1016 });
    // 'r' is in the first subtable, but these pairs require the next one.
    try checkSteps(buckets, 0, "rcrdrerfrort", &.{ 1000, 1572, 1000, 1748, 1000, 1640, 1144, 1016, 1000, 1680, 1144, 1024 });
    try checkSteps(assets ++ "new_text.riv", 0, "Text Run", &.{ 555, 499, 494, 361, 330, 722, 585, 619 });
    try checkSteps(assets ++ "new_text.riv", 0, "here is ", &.{ 607, 499, 456, 499, 330, 305, 403, 330 });
    try checkSteps(assets ++ "text_language.riv", 0, "New Artboard", &.{ 749, 474, 767, 206, 585, 425, 328, 516, 524, 554, 397, 560 });
}

test "legacy horizontal kern matches HarfBuzz origins and total width" {
    // Differences of consecutive (pen + x_offset), with line width as the
    // last endpoint. HarfBuzz distributes each adjustment over both glyphs.
    for (1..3) |face| {
        try checkSteps("rive-cpp/tests/unit_tests/assets/new_text.riv", face, "AVATAR To", &.{ 909, 909, 889, 834, 950, 1069, 471, 813, 930 });
    }
}
