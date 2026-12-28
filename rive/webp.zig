// Static WebP only. Resolve libwebp's public simple decoder API lazily so
// PNG-only scenes have no external codec dependency.
const std = @import("std");

pub fn isWebP(bytes: []const u8) bool {
    return bytes.len >= 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP");
}

pub fn mime(bytes: []const u8) []const u8 {
    if (isWebP(bytes)) return "webp";
    return if (std.mem.startsWith(u8, bytes, "\x89PNG")) "png" else "jpeg";
}

fn openDecoder() !std.DynLib {
    const paths: []const []const u8 = switch (@import("builtin").os.tag) {
        .macos => &.{ "/opt/homebrew/lib/libwebpdecoder.3.dylib", "/usr/local/lib/libwebpdecoder.3.dylib", "/opt/homebrew/lib/libwebp.7.dylib", "/usr/local/lib/libwebp.7.dylib" },
        .linux => &.{ "libwebpdecoder.so.3", "libwebp.so.7" },
        else => return error.WebPDecoderUnavailable,
    };
    for (paths) |path| return std.DynLib.open(path) catch continue;
    return error.WebPDecoderUnavailable;
}

pub fn decode(alloc: std.mem.Allocator, raw: []const u8) !@import("sw_image.zig") {
    if (!isWebP(raw) or raw.len < 21 or std.mem.readInt(u32, raw[4..8], .little) != raw.len - 8)
        return error.InvalidWebP;
    if (std.mem.eql(u8, raw[12..16], "VP8X") and raw[20] & 2 != 0)
        return error.AnimatedWebP;
    var lib = try openDecoder();
    defer lib.close();
    const info = lib.lookup(*const fn ([*]const u8, usize, *c_int, *c_int) callconv(.c) c_int, "WebPGetInfo") orelse return error.WebPDecoderUnavailable;
    const rgba = lib.lookup(*const fn ([*]const u8, usize, [*]u8, usize, c_int) callconv(.c) ?[*]u8, "WebPDecodeRGBAInto") orelse return error.WebPDecoderUnavailable;
    var w: c_int = 0;
    var h: c_int = 0;
    if (info(raw.ptr, raw.len, &w, &h) == 0) return error.InvalidWebP;
    if (w <= 0 or h <= 0 or w > 8192 or h > 8192) return error.InvalidDimensions;
    // Straight RGBA. Image.texel premultiplies before bilinear filtering.
    const pixels = try alloc.alloc(u8, @intCast(w * h * 4));
    errdefer alloc.free(pixels);
    _ = rgba(raw.ptr, raw.len, pixels.ptr, pixels.len, w * 4) orelse return error.InvalidWebP;
    return .{ .width = @intCast(w), .height = @intCast(h), .channels = 4, .pixels = pixels };
}
