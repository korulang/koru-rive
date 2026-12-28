// Frame-owned, noninterlaced 8/16-bit truecolor PNG and static WebP. No platform drawing APIs.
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
    const webp = @import("webp.zig");
    if (webp.isWebP(raw)) return webp.decode(alloc, raw);
    if (raw.len < 33 or !std.mem.startsWith(u8, raw, "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")) return error.UnsupportedFormat;
    const w: usize = word(raw[16..]);
    const h: usize = word(raw[20..]);
    if (w == 0 or h == 0 or w > 8192 or h > 8192) return error.InvalidDimensions;
    const depth = raw[24];
    if ((depth != 8 and depth != 16) or raw[26] != 0 or raw[27] != 0 or raw[28] != 0) return error.UnsupportedPng;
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
        // iCCP is ancillary. Check framing and CRC above, but leave samples
        // in their encoded space. ICC color management is outside this decoder.
        if (std.mem.eql(u8, tag, "IDAT")) try compressed.appendSlice(alloc, rest[8 .. 8 + len]) else if (std.mem.eql(u8, tag, "tRNS") or std.mem.eql(u8, tag, "acTL")) return error.UnsupportedPng;
        rest = rest[len + 12 ..];
    }
    var input = std.Io.Reader.fixed(compressed.items);
    const flate = std.compress.flate;
    var z = flate.Decompress.init(&input, .zlib, try alloc.alloc(u8, flate.max_window_len));
    const bpp = n * (depth / 8);
    const stride = w * bpp;
    const pixels = try alloc.alloc(u8, stride * h);
    for (0..h) |y| {
        const filter = try z.reader.takeByte();
        const row = pixels[y * stride ..][0..stride];
        try z.reader.readSliceAll(row);
        for (row, 0..) |*v, x| {
            const a = if (x >= bpp) row[x - bpp] else 0;
            const b = if (y > 0) pixels[(y - 1) * stride + x] else 0;
            const c = if (y > 0 and x >= bpp) pixels[(y - 1) * stride + x - bpp] else 0;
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
    // Filters see both bytes of the preceding sample and previous row.
    // Compact only after unfiltering, rounding 0...65535 to 0...255.
    const out = pixels[0 .. w * h * n];
    if (depth == 16) {
        for (out, 0..) |*v, i| {
            const sample16: u32 = std.mem.readInt(u16, pixels[i * 2 ..][0..2], .big);
            v.* = @intCast((sample16 + 128) / 257);
        }
    }
    return .{ .width = w, .height = h, .channels = n, .pixels = out };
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

test "profiled RGBA16 unfilters Sub and Up before reducing precision" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const im = try decode(arena.allocator(), "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAIAAAACEAYAAAAiJtFnAAAAGGlDQ1Bwcm9maWxlAAB4nMtMz8svSk0BAAu2AumGHBaHAAAAF0lEQVR4nGNk+P+foaHh/39GKGBiRAMAkaYFGPaLxhUAAAAASUVORK5CYII=");
    try std.testing.expectEqualSlices(u8, &.{
        1, 254, 128, 255, 1, 0, 129, 0,
        1, 0,   129, 0,   2, 1, 130, 1,
    }, im.pixels);
}

test "embedded WebP lossless VP8L and lossy VP8 with separate alpha" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // Two texels of the same color with different coverage. RGB must
    // stay straight even when the first texel is only half opaque.
    const lossless = try decode(arena.allocator(), "data:image/webp;base64,UklGRiAAAABXRUJQVlA4TBQAAAAvAQAAEA8wdTMxy/8DjAdUIKL/AQ==");
    try std.testing.expectEqualSlices(u8, &.{ 19, 117, 203, 128, 19, 117, 203, 255 }, lossless.pixels);
    const lossy = try decode(arena.allocator(), "data:image/webp;base64,UklGRlwAAABXRUJQVlA4WAoAAAAQAAAAAQAAAAAAQUxQSAMAAAAAgP8AVlA4IDIAAAAQAgCdASoCAAEAAMASJaACdLoB+AH6AAPIAP7zaZf/MuZRSsP+Zef/kb+PnRv/KBAAAA==");
    for ([_]Image{ lossless, lossy }) |im| {
        try std.testing.expect(im.width == 2 and im.height == 1 and im.channels == 4);
        try std.testing.expect(im.pixels[3] == 128 and im.pixels[7] == 255);
        for (im.pixels, lossless.pixels) |v, expected| try std.testing.expect(@abs(@as(i16, v) - expected) <= 3);
    }
}

test "WebP rejects truncated and animated containers" {
    const webp = @import("webp.zig");
    try std.testing.expectError(error.InvalidWebP, webp.decode(std.testing.allocator, "RIFF\x30\x00\x00\x00WEBPVP8L"));
    try std.testing.expectError(error.AnimatedWebP, webp.decode(std.testing.allocator, "RIFF\x16\x00\x00\x00WEBPVP8X\x0a\x00\x00\x00\x02" ++ "\x00" ** 9));
}
