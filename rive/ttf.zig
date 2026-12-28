// Minimal TrueType (glyf/loca) glyph-outline parser for Rive text. Handles
// simple glyphs and translations of simple components. Big-endian per TTF.
const std = @import("std");
const Variation = @import("kerning.zig").Variation;
const Grid = @import("kerning.zig").Grid;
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
    weight: ?Weight = null,
    kerning: ?Kerning = null,
    multi_run: bool = false,
    grid: ?Grid = null,
    calt: ?@import("kerning.zig").LayoutFeature = null,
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
        const tag = data[rec .. rec + 4];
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

// Keep the embedded face's .notdef when a unified Han ideograph is
// missing. Limit this to the two unified blocks covered by BMP cmap
// lookup. All other misses retain their existing skip behavior.
pub fn runGlyphIndex(font: *const Font, cp: u21) ?u16 {
    if (glyphIndex(font, cp)) |gid| return gid;
    return switch (cp) {
        0x3400...0x4DBF, 0x4E00...0x9FFF => 0,
        else => null,
    };
}

// Compile a single active wght axis. Other axes stay at their defaults.
// The font slices borrow the decoded asset and never enter the player.
const Weight = struct { axis: usize, coordinate: f32, gvar: []const u8, positioning: ?Variation };

fn tableBytes(data: []const u8, tag: *const [4]u8) ?[]const u8 {
    for (0..u16be(data, 4)) |i| {
        const p = 12 + i * 16;
        if (p + 16 > data.len) break;
        if (!std.mem.eql(u8, data[p..][0..4], tag)) continue;
        const offset: usize = u32be(data, p + 8);
        const len: usize = u32be(data, p + 12);
        if (offset + len <= data.len) return data[offset..][0..len];
    }
    return null;
}

fn fixed16(d: []const u8, p: usize) f32 {
    return @as(f32, @floatFromInt(@as(i32, @bitCast(u32be(d, p))))) / 65536;
}
fn fixed14(d: []const u8, p: usize) f32 {
    return @as(f32, @floatFromInt(i16be(d, p))) / 16384;
}

fn mapCoordinate(d: []const u8, axis: usize, value: f32) f32 {
    var p: usize = 8;
    for (0..u16be(d, 6)) |i| {
        const count: usize = u16be(d, p);
        p += 2;
        if (p + count * 4 > d.len) return value;
        if (i == axis and count > 1) {
            for (1..count) |j| {
                const q = p + j * 4;
                const a = fixed14(d, q - 4);
                const b = fixed14(d, q);
                if (a <= value and value <= b and b > a)
                    return std.math.lerp(fixed14(d, q - 2), fixed14(d, q + 2), (value - a) / (b - a));
            }
        }
        p += count * 4;
    }
    return value;
}

pub fn setWeight(font: *Font, value: f32) void {
    font.grid = null;
    font.calt = null;
    font.weight = null;
    const f = tableBytes(font.data, "fvar") orelse return;
    const g = tableBytes(font.data, "gvar") orelse return;
    const axes: usize = u16be(f, 8);
    if (axes != u16be(g, 4) or axes > 64) return;
    for (0..axes) |axis| {
        const p = @as(usize, u16be(f, 4)) + axis * u16be(f, 10);
        if (p + 16 > f.len or !std.mem.eql(u8, f[p..][0..4], "wght")) continue;
        const base = fixed16(f, p + 8);
        const limit = fixed16(f, if (value < base) p + 4 else p + 12);
        if (value == base or limit == base) return;
        var coord = std.math.clamp((value - base) / @abs(limit - base), -1, 1);
        if (tableBytes(font.data, "avar")) |map| coord = mapCoordinate(map, axis, coord);
        font.weight = .{
            .axis = axis,
            .coordinate = coord,
            .gvar = g,
            .positioning = if (tableBytes(font.data, "GDEF")) |d| Variation.init(d, axes, axis, coord) else null,
        };
        return;
    }
}

const DeltaStream = struct {
    data: []const u8,
    remaining: usize = 0,
    width: usize = 0,

    fn next(self: *DeltaStream) ?f32 {
        if (self.remaining == 0) {
            if (self.data.len == 0) return null;
            const ctrl = self.data[0];
            self.data = self.data[1..];
            self.remaining = (ctrl & 63) + 1;
            self.width = switch (ctrl >> 6) {
                0 => 1,
                1 => 2,
                2 => 0,
                else => 4,
            };
        }
        if (self.width > self.data.len) return null;
        defer self.data = self.data[self.width..];
        self.remaining -= 1;
        return switch (self.width) {
            0 => 0,
            1 => @floatFromInt(@as(i8, @bitCast(self.data[0]))),
            2 => @floatFromInt(i16be(self.data, 0)),
            else => @floatFromInt(@as(i32, @bitCast(u32be(self.data, 0)))),
        };
    }
};

fn variationOffset(g: []const u8, id: usize) usize {
    const offset: usize = if (u16be(g, 14) & 1 != 0) u32be(g, 20 + id * 4) else @as(usize, u16be(g, 20 + id * 2)) * 2;
    return @as(usize, u32be(g, 16)) + offset;
}

// A zero count denotes all points. Otherwise point numbers are cumulative
// unsigned deltas across byte and word runs. Keep the cursor copyable so
// shared lists can be replayed without allocating in advance().
const PointNumbers = struct {
    data: []const u8 = &.{},
    count: usize = 0,
    index: usize = 0,
    point: usize = 0,
    remaining: usize = 0,
    wide: bool = false,

    fn read(data: *[]const u8, limit: usize) ?PointNumbers {
        if (data.len == 0) return null;
        var count: usize = data.*[0];
        data.* = data.*[1..];
        if (count & 128 != 0) {
            if (data.len == 0) return null;
            count = (count & 127) * 256 + data.*[0];
            data.* = data.*[1..];
        }
        if (count > limit) return null;
        const list = PointNumbers{ .data = data.*, .count = count };
        var scan = list;
        for (0..count) |_| {
            const pt = scan.next() orelse return null;
            if (pt >= limit) return null;
        }
        if (scan.remaining != 0) return null;
        data.* = scan.data;
        return list;
    }

    fn next(self: *PointNumbers) ?usize {
        if (self.remaining == 0) {
            if (self.data.len == 0) return null;
            self.wide = self.data[0] & 128 != 0;
            self.remaining = (self.data[0] & 127) + 1;
            self.data = self.data[1..];
        }
        const len: usize = if (self.wide) 2 else 1;
        if (self.data.len < len) return null;
        const diff: usize = if (self.wide) u16be(self.data, 0) else self.data[0];
        if (diff == 0 and self.index != 0) return null;
        self.data = self.data[len..];
        self.point += diff;
        self.remaining -= 1;
        self.index += 1;
        return self.point;
    }
};

const Delta = struct { x: f32 = 0, y: f32 = 0, touched: bool = false };

fn interpolate(v: f32, a: f32, b: f32, da: f32, db: f32) f32 {
    if (a == b) return if (da == db) da else 0;
    if (v <= @min(a, b)) return if (a < b) da else db;
    if (v >= @max(a, b)) return if (a > b) da else db;
    return da + (db - da) * ((v - a) / (b - a));
}

// IUP works on each closed contour independently, in original coordinates.
// With one touched point the whole contour inherits its translation.
fn interpolateContour(pts: []const Pt, deltas: []Delta) void {
    const start = for (deltas, 0..) |d, i| {
        if (d.touched) break i;
    } else return;
    var a = start;
    while (true) {
        var b = (a + 1) % pts.len;
        while (!deltas[b].touched) b = (b + 1) % pts.len;
        var i = (a + 1) % pts.len;
        while (i != b) : (i = (i + 1) % pts.len) {
            deltas[i].x = interpolate(pts[i].x, pts[a].x, pts[b].x, deltas[a].x, deltas[b].x);
            deltas[i].y = interpolate(pts[i].y, pts[a].y, pts[b].y, deltas[a].y, deltas[b].y);
        }
        if (b == start) break;
        a = b;
    }
}

const Drawing = struct { contours: []Contour, alloc: std.mem.Allocator };

fn vary(font: *const Font, gid: u16, drawing: ?Drawing) f32 {
    const w = font.weight orelse return 0;
    const g = w.gvar;
    if (gid >= u16be(g, 12)) return 0;
    const start = variationOffset(g, gid);
    const end = variationOffset(g, @as(usize, gid) + 1);
    if (start + 4 > end or end > g.len) return 0;
    const d = g[start..end];
    const range = glyphRange(font, gid) orelse return 0;
    const base = font.glyf_off + range.start;
    const nc = if (range.end > range.start) i16be(font.data, base) else 0;
    if (nc < 0) return 0;
    const n: usize = if (nc == 0) 0 else @as(usize, u16be(font.data, base + 8 + 2 * @as(usize, @intCast(nc)))) + 1;
    const flags = u16be(d, 0);
    const axes: usize = u16be(g, 4);
    var header: usize = 4;
    var data: usize = u16be(d, 2);
    var shared = PointNumbers{};
    if (flags & 0x8000 != 0) {
        if (data >= d.len) return 0;
        var tail = d[data..];
        shared = PointNumbers.read(&tail, n + 4) orelse return 0;
        data = d.len - tail.len;
    }
    // Sum before modifying any points. Later tuples can interpolate
    // between different anchors on the same original outline.
    const scratch = if (drawing) |draw| draw.alloc.alloc(Delta, 2 * n) catch return 0 else null;
    defer if (scratch) |buf| drawing.?.alloc.free(buf);
    if (scratch) |buf| @memset(buf[n..], .{});
    var adjustment: f32 = 0;
    tuples: for (0..flags & 0xfff) |_| {
        if (header + 4 > d.len) break;
        const size: usize = u16be(d, header);
        const index = u16be(d, header + 2);
        header += 4;
        if (data + size > d.len) break;
        var packedData = d[data..][0..size];
        data += size;
        const embedded = index & 0x8000 != 0;
        const peakPos = if (embedded) header else @as(usize, u32be(g, 8)) + (index & 0xfff) * axes * 2;
        const source = if (embedded) d else g;
        if (embedded) header += axes * 2;
        if (index & 0x4000 != 0) {
            header += axes * 4;
            continue;
        }
        if (peakPos + axes * 2 > source.len) continue;
        for (0..axes) |axis| {
            if (axis != w.axis and i16be(source, peakPos + axis * 2) != 0) continue :tuples;
        }
        const peak = fixed14(source, peakPos + w.axis * 2);
        if (peak * w.coordinate <= 0 or @abs(w.coordinate) > @abs(peak)) continue;
        var points = shared;
        if (index & 0x2000 != 0)
            points = PointNumbers.read(&packedData, n + 4) orelse continue;
        const count = if (points.count == 0) n + 4 else points.count;
        const scalar = w.coordinate / peak;
        var xs = DeltaStream{ .data = packedData };
        var ys = xs;
        for (0..count) |_| _ = ys.next() orelse continue :tuples;
        if (ys.remaining != 0) continue;
        if (scratch) |buf| @memset(buf[0..n], .{});
        var width: f32 = 0;
        for (0..count) |i| {
            const id = if (points.count == 0) i else points.next().?;
            const x = xs.next().?;
            const y = ys.next() orelse continue :tuples;
            // Phantom points never inherit outline deltas.
            if (id == n) width -= x;
            if (id == n + 1) width += x;
            if (id < n) {
                if (scratch) |buf| buf[id] = .{ .x = x, .y = y, .touched = true };
            }
        }
        if (ys.remaining != 0) continue;
        adjustment += width * scalar;
        if (scratch) |buf| {
            if (points.count != 0) {
                var offset: usize = 0;
                for (drawing.?.contours) |ct| {
                    interpolateContour(ct.pts, buf[offset..][0..ct.pts.len]);
                    offset += ct.pts.len;
                }
            }
            for (buf[0..n], buf[n..]) |delta, *sum| {
                sum.x += delta.x * scalar;
                sum.y += delta.y * scalar;
            }
        }
    }
    if (scratch) |buf| {
        var i = n;
        for (drawing.?.contours) |ct| {
            for (ct.pts) |*pt| {
                pt.x += buf[i].x;
                pt.y += buf[i].y;
                i += 1;
            }
        }
    }
    return adjustment;
}

pub fn advance(font: *const Font, gid: u16) f32 {
    const d = font.data;
    if (font.num_hmetrics == 0) return 0;
    const n = @min(gid, font.num_hmetrics - 1);
    return @as(f32, @floatFromInt(u16be(d, font.hmtx_off + @as(usize, n) * 4))) + vary(font, gid, null);
}

// Use the same grid for the entire run. Keep raw design units for
// callers that have no shaping context, including legacy pair users.
pub fn useRunGrid(font: *Font) void {
    if (font.units_per_em < 16) return;
    font.grid = .{ .upem = font.units_per_em };
    // Default and static faces use the same metrics grid. Keep contextual
    // glyph substitution limited to the existing varied-face path.
    if (font.weight == null) return;
    if (tableBytes(font.data, "GSUB")) |d| font.calt = @import("kerning.zig").LayoutFeature.init(d, "calt".*);
}

pub fn runUnits(font: *const Font) f32 {
    return if (font.grid != null) Grid.size else @floatFromInt(font.units_per_em);
}

pub fn runMetric(font: *const Font, value: i16) f32 {
    return if (font.grid) |grid| @floatFromInt(grid.units(value)) else @floatFromInt(value);
}

// A translated copy with USE_MY_METRICS reuses the original varied
// outline and advance. Other composite substitutions need a full decoder.
const RunGlyph = struct { id: u16, x: f32 = 0, y: f32 = 0 };

pub fn runGlyph(font: *const Font, gid: u16, bytes: []const u8, index: usize) RunGlyph {
    const original: RunGlyph = .{ .id = gid };
    const calt = font.calt orelse return original;
    if (index >= bytes.len or !std.ascii.isPrint(bytes[index])) return original;
    var next: [2]u16 = undefined;
    var n: usize = 0;
    for (bytes[index + 1 ..]) |byte| {
        if (n == next.len or !std.ascii.isPrint(byte)) break;
        next[n] = glyphIndex(font, byte) orelse break;
        n += 1;
    }
    const alt = calt.alternate(gid, next[0..n]) orelse return original;
    if (alt >= font.num_glyphs) return original;
    const r = glyphRange(font, alt) orelse return original;
    if (r.end < r.start + 16 or font.glyf_off + r.end > font.data.len) return original;
    const d = font.data[font.glyf_off + r.start .. font.glyf_off + r.end];
    const flags = u16be(d, 10);
    if (i16be(d, 0) != -1 or u16be(d, 12) != gid or flags & 0x202 != 0x202 or flags & 0x8e8 != 0) return original;
    if (flags & 1 != 0) {
        if (d.len < 18) return original;
        return .{ .id = alt, .x = @floatFromInt(i16be(d, 14)), .y = @floatFromInt(i16be(d, 16)) };
    }
    return .{ .id = alt, .x = @floatFromInt(@as(i8, @bitCast(d[14]))), .y = @floatFromInt(@as(i8, @bitCast(d[15]))) };
}

// Measure and draw with the same step between visible origins. Applying
// the full legacy pair to the preceding step also preserves line width.
pub fn runAdvance(font: *const Font, gid: u16, bytes: []const u8, index: usize) f32 {
    const raw = advance(font, gid);
    // Rive shapes on a 2048-unit grid. Snap each step before accumulating
    // sibling run origins, including spaces and the last glyph of each run.
    // Without either run context, leave advances in design units.
    const snap = font.multi_run and font.units_per_em != 0;
    const scale = if (snap) 2048.0 / @as(f32, @floatFromInt(font.units_per_em)) else 1;
    const base: f32 = if (font.grid) |grid|
        @floatFromInt(grid.units(@intFromFloat(@round(raw))))
    else if (snap) @round(@round(raw) * scale) / scale else raw;
    const kern = font.kerning orelse return base;
    if (index + 1 >= bytes.len or !std.ascii.isPrint(bytes[index]) or !std.ascii.isPrint(bytes[index + 1])) return base;
    const next = glyphIndex(font, bytes[index + 1]) orelse return base;
    if (gid == 0 or next == 0) return base;
    const variation = if (font.weight) |w| w.positioning else null;
    if (font.grid) |grid| {
        const left = runGlyph(font, gid, bytes, index).id;
        const right = runGlyph(font, next, bytes, index + 1).id;
        return base + @as(f32, @floatFromInt(kern.adjustScaled(left, right, variation, grid)));
    }
    const pair: f32 = @floatFromInt(kern.adjustAt(gid, next, variation));
    if (!snap) return base + pair;

    // HarfBuzz scales the static advance and its device delta separately.
    const fixed: f32 = if (variation != null) @floatFromInt(kern.adjust(gid, next)) else pair;
    return base + (@round(fixed * scale) + @round((pair - fixed) * scale)) / scale;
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

/// Flatten XY translations at compile time. Reject point attachments, transforms
/// and recursive components as a unit rather than emitting a partial glyph.
pub fn glyphOutline(font: *const Font, gid: u16, alloc: std.mem.Allocator) ?Outline {
    return readOutline(font, gid, alloc, true);
}

fn readOutline(font: *const Font, gid: u16, alloc: std.mem.Allocator, allow_components: bool) ?Outline {
    if (gid >= font.num_glyphs) return null;
    const r = glyphRange(font, gid) orelse return null;
    if (r.end < r.start + 10 or font.glyf_off + r.end > font.data.len) return null;
    const d = font.data[0 .. font.glyf_off + r.end];
    const gbase = font.glyf_off + r.start;
    const ncont = i16be(d, gbase);
    if (ncont < 0) {
        if (!allow_components or ncont != -1) return null;
        var contours: std.ArrayList(Contour) = .empty;
        var pos = gbase + 10;
        var count: usize = 0;
        while (count < 64) : (count += 1) {
            if (pos + 6 > d.len) return null;
            const flags = u16be(d, pos);
            if (flags & 2 == 0 or flags & 0xc8 != 0) return null;
            const child = u16be(d, pos + 2);
            const words = flags & 1 != 0;
            if (words and pos + 8 > d.len) return null;
            const x: i16 = if (words) i16be(d, pos + 4) else @as(i8, @bitCast(d[pos + 4]));
            const y: i16 = if (words) i16be(d, pos + 6) else @as(i8, @bitCast(d[pos + 5]));
            const part = readOutline(font, child, alloc, false) orelse return null;
            for (part.contours) |c| {
                for (c.pts) |*pt| {
                    pt.x += @floatFromInt(x);
                    pt.y += @floatFromInt(y);
                }
            }
            contours.appendSlice(alloc, part.contours) catch return null;
            if (flags & 0x20 == 0) return .{ .contours = contours.items };
            pos += if (words) @as(usize, 8) else 6;
        }
        return null;
    }
    if (ncont == 0) return .{ .contours = &.{} };
    const nc: usize = @intCast(ncont);
    if (gbase + 12 + 2 * nc > d.len) return null;
    var ends = alloc.alloc(u16, nc) catch return null;
    var p: usize = gbase + 10;
    var k: usize = 0;
    while (k < nc) : (k += 1) {
        ends[k] = u16be(d, p);
        if (k > 0 and ends[k] <= ends[k - 1]) return null;
        p += 2;
    }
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
            while (rr < rep and fi < npts) : (rr += 1) {
                flags[fi] = f;
                fi += 1;
            }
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
    _ = vary(font, gid, .{ .contours = out, .alloc = alloc });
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

test "missing BMP unified ideographs retain the face's glyph zero and advance" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/text_language.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            const font = parse(prop.value.bytes) orelse continue;
            for ([_]u21{ '直', '骨', '角', 0x3400, 0x4DBF, 0x4E00, 0x9FFF }) |cp| {
                try std.testing.expect(glyphIndex(&font, cp) == null);
                try std.testing.expectEqual(@as(?u16, 0), runGlyphIndex(&font, cp));
            }
            const gid = runGlyphIndex(&font, '直') orelse return error.MissingGlyph;
            try std.testing.expectEqual(@as(f32, 809), runAdvance(&font, gid, "直骨角", 0));
            const outline = glyphOutline(&font, gid, alloc) orelse return error.MissingOutline;
            try std.testing.expectEqual(@as(usize, 4), outline.contours.len);
            for ([_]u21{ 'R', ' ', '\n', '\r', '\t', 0x200D, 0xFE0F, 0xE0100, 0x33FF, 0x4DC0, 0x4DFF, 0xA000 }) |cp| {
                try std.testing.expectEqual(glyphIndex(&font, cp), runGlyphIndex(&font, cp));
            }
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "legacy horizontal kern matches HarfBuzz origins and total width" {
    // Differences of consecutive (pen + x_offset), with line width as the
    // last endpoint. HarfBuzz distributes each adjustment over both glyphs.
    for (1..3) |face| {
        try checkSteps("rive-cpp/tests/unit_tests/assets/new_text.riv", face, "AVATAR To", &.{ 909, 909, 889, 834, 950, 1069, 471, 813, 930 });
    }
}

test "clock variable fonts apply weight to outlines and advances" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/echo_show_demo.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    // First point and rounded horizontal metric of '2' from fontTools
    // instantiateVariableFont. JetBrains Mono has a non-linear avar map.
    const samples = [_]struct { weight: f32, x: f32, width: f32 }{
        .{ .weight = 700, .x = 79.1295, .width = 600 },
        .{ .weight = 500, .x = 196.799, .width = 1727 },
        .{ .weight = 400, .x = 473.75, .width = 554 },
    };
    var ordinal: usize = 0;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            var font = parse(prop.value.bytes) orelse continue;
            const sample = samples[ordinal];
            const gid = glyphIndex(&font, '2') orelse return error.MissingGlyph;
            setWeight(&font, sample.weight);
            const outline = glyphOutline(&font, gid, alloc) orelse return error.MissingOutline;
            try std.testing.expectApproxEqAbs(sample.x, outline.contours[0].pts[0].x, 0.01);
            try std.testing.expectEqual(sample.width, @round(advance(&font, gid)));
            ordinal += 1;
            if (ordinal == samples.len) return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "Manrope variable GPOS advances follow weight and reset to default" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/bankcard.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    const text = "Create your card";
    // hb-shape with default settings and --variations=wght=700.
    const normal = [_]u16{ 1400, 650, 1126, 1084, 728, 1146, 400, 972, 1148, 1146, 670, 400, 1078, 1084, 650, 1152 };
    const bold = [_]u16{ 1477, 778, 1184, 1152, 811, 1204, 400, 1079, 1236, 1251, 798, 400, 1134, 1152, 778, 1234 };
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            var font = parse(prop.value.bytes) orelse continue;
            for ([_]f32{ 200, 700, 200 }) |weight| {
                setWeight(&font, weight);
                const steps = if (weight == 700) bold else normal;
                for (text, steps, 0..) |byte, step, index| {
                    const gid = glyphIndex(&font, byte) orelse return error.MissingGlyph;
                    try std.testing.expectEqual(@as(f32, @floatFromInt(step)), @round(runAdvance(&font, gid, text, index)));
                }
            }
            // Same face on Rive's 2048 grid. The "te" pair contributes
            // -31 and -26 separately. Combining them first would yield 831.
            setWeight(&font, 700);
            font.multi_run = true;
            const grid = [_]u16{ 1512, 797, 1213, 1180, 830, 1233, 410, 1105, 1266, 1281, 817, 410, 1162, 1180, 797, 1264 };
            for (text, grid, 0..) |byte, step, index| {
                const gid = glyphIndex(&font, byte) orelse return error.MissingGlyph;
                try std.testing.expectApproxEqAbs(@as(f32, @floatFromInt(step)), runAdvance(&font, gid, text, index) * 1.024, 0.001);
            }
            const space = glyphIndex(&font, ' ') orelse return error.MissingGlyph;
            const savedKerning = font.kerning;
            font.kerning = null;
            try std.testing.expectApproxEqAbs(@as(f32, 410), runAdvance(&font, space, " ", 0) * 1.024, 0.001);
            font.multi_run = false;
            try std.testing.expectEqual(@as(f32, 400), runAdvance(&font, space, " ", 0));
            font.kerning = savedKerning;

            setWeight(&font, 200);
            // Default Manrope still needs the 2048 grid. The same face
            // has an alternate for "(4" when shaping a varied instance.
            useRunGrid(&font);
            try std.testing.expect(font.weight == null and font.calt == null);
            try std.testing.expectEqual(2048, runUnits(&font));
            try std.testing.expectEqual(410, runAdvance(&font, space, " ", 0));
            const paren = glyphIndex(&font, '(').?;
            try std.testing.expectEqual(paren, runGlyph(&font, paren, "(4", 0).id);

            setWeight(&font, 400);
            useRunGrid(&font);
            try std.testing.expectEqual(2183, runMetric(&font, font.ascent));
            try std.testing.expectEqual(-614, runMetric(&font, font.descent));
            const left = glyphIndex(&font, '(').?;
            try std.testing.expectEqual(left, runGlyph(&font, left, "(a", 0).id);
            const caps = runGlyph(&font, left, "(4", 0);
            try std.testing.expectEqual(610, caps.id);
            try std.testing.expectEqual(60, caps.y);
            try std.testing.expectEqual(872, runAdvance(&font, left, "(4", 0));
            setWeight(&font, 600);
            useRunGrid(&font);
            try std.testing.expectEqual(1792, runAdvance(&font, glyphIndex(&font, 'm').?, "me", 0));
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "packed gvar lists retain point deltas across runs and reject bad references" {
    var data: []const u8 = &.{ 0x80, 3, 1, 0, 2, 0x80, 1, 0, 42 };
    var list = PointNumbers.read(&data, 259).?;
    try std.testing.expectEqualSlices(u8, &.{42}, data);
    for ([_]usize{ 0, 2, 258 }) |expected| try std.testing.expectEqual(expected, list.next().?);
    for ([_][]const u8{ &.{ 1, 0, 4 }, &.{ 2, 1, 0, 0 }, &.{ 1, 128, 0 }, &.{ 1, 1, 2 } }) |bad| {
        var bytes = bad;
        try std.testing.expect(PointNumbers.read(&bytes, 4) == null);
    }
}

test "IUP interpolates across the seam and treats equal coordinates per axis" {
    const pts = [_]Pt{
        .{ .x = 2, .y = 0, .on = true },
        .{ .x = 0, .y = 1, .on = true },
        .{ .x = 5, .y = 2, .on = true },
        .{ .x = 4, .y = 1, .on = true },
    };
    var ds = [_]Delta{ .{}, .{ .x = 2, .y = 3, .touched = true }, .{}, .{ .x = 4, .y = 5, .touched = true } };
    interpolateContour(&pts, &ds);
    try std.testing.expectEqual(@as(f32, 3), ds[0].x);
    try std.testing.expectEqual(@as(f32, 4), ds[2].x);
    try std.testing.expectEqual(@as(f32, 0), ds[0].y);
    ds[1].touched = false;
    interpolateContour(&pts, &ds);
    for (ds) |d| {
        try std.testing.expectEqual(@as(f32, 4), d.x);
        try std.testing.expectEqual(@as(f32, 5), d.y);
    }
}

test "Manrope sparse tuple updates both phantom width and omitted outline point" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/bankcard.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            var font = parse(prop.value.bytes) orelse continue;
            const gid = glyphIndex(&font, 'N') orelse return error.MissingGlyph;
            // FontTools IUP gives dx=-58 at point 4 and right phantom dx=134.
            for ([_]f32{ 0, 0.5, 1, 0 }) |u| {
                setWeight(&font, 200 + u * 600);
                const outline = glyphOutline(&font, gid, alloc) orelse return error.MissingOutline;
                try std.testing.expectEqual(1324 + u * 134, advance(&font, gid));
                try std.testing.expectEqual(1100 - u * 58, outline.contours[0].pts[4].x);
            }
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "sparse degree outline interpolates each contour and tracks the variable advance" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/echo_show_demo.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            var font = parse(prop.value.bytes) orelse continue;
            if (font.units_per_em != 2816) continue;
            const gid = glyphIndex(&font, 0x00b0) orelse return error.MissingGlyph;
            try std.testing.expectEqual(@as(f32, 1280), advance(&font, gid));
            setWeight(&font, 500);
            const outline = glyphOutline(&font, gid, alloc) orelse return error.MissingOutline;
            try std.testing.expectEqual(2, outline.contours.len);
            // Inter at wght 500 from fontTools, including both wraparound spans.
            const outer = outline.contours[0].pts;
            const inner = outline.contours[1].pts;
            try std.testing.expectApproxEqAbs(@as(f32, 642.4), outer[0].x, 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 1122.4), outer[0].y, 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 298.755), outer[2].x, 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 642.499), inner[0].x, 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 1350.4), inner[0].y, 0.01);
            try std.testing.expectApproxEqAbs(@as(f32, 400.0), inner[12].x, 0.01);
            // Inter HVAR and the right phantom both add 24 * (500 - 400) / (900 - 400).
            try std.testing.expectApproxEqAbs(@as(f32, 1284.8), advance(&font, gid), 0.001);
            setWeight(&font, 400);
            try std.testing.expectEqual(@as(f32, 1280), advance(&font, gid));
            const reset = glyphOutline(&font, gid, alloc) orelse return error.MissingOutline;
            try std.testing.expectEqual(@as(f32, 640), reset.contours[0].pts[0].x);
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}

test "sparse point runs reject truncation, repeats and out-of-bounds indices" {
    const Check = struct {
        fn decode(bytes: []const u8, d: *[6]Delta) bool {
            var payload = bytes;
            var points = PointNumbers.read(&payload, d.len) orelse return false;
            if (points.count == 0) return false;
            var stream = DeltaStream{ .data = payload };
            d.* = @splat(.{});
            for (0..points.count) |_| {
                const id = points.next() orelse return false;
                d[id] = .{ .x = stream.next() orelse return false, .touched = true };
            }
            if (stream.remaining != 0) return false;
            for (0..points.count) |_| _ = stream.next() orelse return false;
            return stream.remaining == 0;
        }
    };
    var d: [6]Delta = undefined;
    const data = [_]u8{ 2, 0, 0, 0x80, 0, 5, 1, 8, 9, 0x81 };
    for (0..data.len) |n| try std.testing.expect(!Check.decode(data[0..n], &d));
    try std.testing.expect(Check.decode(&data, &d));
    try std.testing.expectEqual(@as(f32, 9), d[5].x);
    try std.testing.expect(!d[1].touched);
    try std.testing.expect(!Check.decode(&.{ 2, 1, 1, 0, 0x81, 0x81 }, &d));
    try std.testing.expect(!Check.decode(&.{ 1, 0, 6, 0x80, 0x80 }, &d));
    try std.testing.expectEqual(@as(f32, 0), interpolate(4, 2, 2, 1, 3));
    try std.testing.expectEqual(@as(f32, 3), interpolate(4, 2, 2, 3, 3));
}

test "Inter Tight composes i and translates the second period in colon" {
    const core = @import("rive_core.zig");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const bytes = try std.fs.cwd().readFileAlloc(alloc, "rive-cpp/tests/unit_tests/assets/spotify_kids_demo.riv", 4 * 1024 * 1024);
    const dec = core.decode(alloc, bytes) orelse return error.DecodeFailed;
    for (dec.objects) |obj| {
        if (obj.type_key != 106) continue;
        for (obj.props) |prop| {
            if (prop.key != 212 or prop.value != .bytes) continue;
            const font = parse(prop.value.bytes) orelse continue;
            const i = glyphOutline(&font, glyphIndex(&font, 'i').?, alloc) orelse return error.MissingOutline;
            try std.testing.expectEqual(2, i.contours.len);
            const colon = glyphOutline(&font, glyphIndex(&font, ':').?, alloc) orelse return error.MissingOutline;
            try std.testing.expectEqual(2, colon.contours.len);
            // fontTools glyf components are period (0,0) and period (0,809).
            for (colon.contours[0].pts, colon.contours[1].pts) |a, b| {
                try std.testing.expectEqual(a.x, b.x);
                try std.testing.expectEqual(a.y + 809, b.y);
            }
            return;
        }
    }
    return error.NoEmbeddedTrueTypeFont;
}
