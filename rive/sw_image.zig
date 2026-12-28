// Frame-owned, noninterlaced 8-bit truecolor PNG. No platform drawing APIs.
const std = @import("std");
const Image = @This();
width: usize,
height: usize,
channels: usize,
pixels: []const u8,

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i32, a) + b - c;
    const da = @abs(p - a);
    const db = @abs(p - b);
    const dc = @abs(p - c);
    return if (da <= db and da <= dc) a else if (db <= dc) b else c;
}
fn word(s: []const u8) u32 {
    return std.mem.readInt(u32, s[0..4], .big);
}
pub fn decode(alloc: std.mem.Allocator, uri: []const u8) !Image {
    const data = std.mem.trim(u8, uri, "\" \r\n\t");
    const marker = std.mem.indexOf(u8, data, ";base64,") orelse return error.InvalidUri;
    const text = data[marker + 8 ..];
    const decoder = std.base64.standard.Decoder;
    const raw = try alloc.alloc(u8, try decoder.calcSizeForSlice(text));
    try decoder.decode(raw, text);
    if (raw.len < 33 or !std.mem.startsWith(u8, raw, "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")) return error.UnsupportedFormat;
    const w: usize = word(raw[16..]);
    const h: usize = word(raw[20..]);
    if (w == 0 or h == 0 or w > 8192 or h > 8192) return error.InvalidDimensions;
    if (raw[24] != 8 or raw[26] != 0 or raw[27] != 0 or raw[28] != 0) return error.UnsupportedPng;
    const n: usize = switch (raw[25]) {
        2 => 3,
        6 => 4,
        else => return error.UnsupportedColor,
    };
    var compressed: std.ArrayList(u8) = .empty;
    var rest = raw[8..];
    while (true) {
        if (rest.len < 12) return error.InvalidChunk;
        const len: usize = word(rest);
        if (len > rest.len - 12 or std.hash.Crc32.hash(rest[4 .. 8 + len]) != word(rest[8 + len ..])) return error.InvalidChunk;
        const tag = rest[4..8];
        if (std.mem.eql(u8, tag, "IEND")) break;
        if (std.mem.eql(u8, tag, "IDAT")) try compressed.appendSlice(alloc, rest[8 .. 8 + len]) else if (std.mem.eql(u8, tag, "tRNS") or std.mem.eql(u8, tag, "iCCP") or std.mem.eql(u8, tag, "acTL")) return error.UnsupportedPng;
        rest = rest[len + 12 ..];
    }
    var input = std.Io.Reader.fixed(compressed.items);
    const flate = std.compress.flate;
    var z = flate.Decompress.init(&input, .zlib, try alloc.alloc(u8, flate.max_window_len));
    const stride = w * n;
    const pixels = try alloc.alloc(u8, stride * h);
    for (0..h) |y| {
        const filter = try z.reader.takeByte();
        const row = pixels[y * stride ..][0..stride];
        try z.reader.readSliceAll(row);
        for (row, 0..) |*v, x| {
            const a = if (x >= n) row[x - n] else 0;
            const b = if (y > 0) pixels[(y - 1) * stride + x] else 0;
            const c = if (y > 0 and x >= n) pixels[(y - 1) * stride + x - n] else 0;
            v.* +%= switch (filter) {
                0 => @as(u8, 0),
                1 => a,
                2 => b,
                3 => @intCast((@as(u16, a) + b) / 2),
                4 => paeth(a, b, c),
                else => return error.BadFilter,
            };
        }
    }
    if (z.reader.takeByte()) |_| return error.ExtraData else |err| if (err != error.EndOfStream) return err;
    return .{ .width = w, .height = h, .channels = n, .pixels = pixels };
}
const V = @Vector(4, f64);
fn texel(im: Image, x: usize, y: usize) V {
    const p = im.pixels[(y * im.width + x) * im.channels ..];
    const a = if (im.channels == 4) @as(f64, @floatFromInt(p[3])) / 255 else 1;
    return V{ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]), 255 } * @as(V, @splat(a / 255));
}
fn mix(a: V, b: V, t: f64) V {
    return a + (b - a) * @as(V, @splat(t));
}
pub fn sample(im: Image, u: f64, v: f64, opacity: f64) [4]f64 {
    const w: f64 = @floatFromInt(im.width);
    const h: f64 = @floatFromInt(im.height);
    const x = std.math.clamp(u * w - 0.5, 0, w - 1);
    const y = std.math.clamp(v * h - 0.5, 0, h - 1);
    const i: usize = @intFromFloat(x);
    const j: usize = @intFromFloat(y);
    const k = @min(i + 1, im.width - 1);
    const l = @min(j + 1, im.height - 1);
    const t = x - @floor(x);
    const p = mix(mix(im.texel(i, j), im.texel(k, j), t), mix(im.texel(i, l), im.texel(k, l), t), y - @floor(y));
    if (p[3] == 0) return @splat(0);
    return .{ p[0] / p[3], p[1] / p[3], p[2] / p[3], p[3] * opacity };
}
