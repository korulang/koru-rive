//! Backend-independent subset of Rive's GPU canvas. One cleared RGBA8
//! pass and one srcOver image per draw. Inputs are borrowed until next draw.
const std = @import("std");
pub const Shader = struct {
    name: []const u8,
    // RSTB target mapping is resolved when the scene is compiled.
    metallib: []const u8,
    spirv: []const u8 = &.{},
    entries: []const u8 = &.{},

    // Like Rive resolveStageEntry, a bare shader selects the first entry
    // of the requested stage. Explicit names are logical, never MSL names.
    pub fn resolve(shader: Shader, stage: u8, logical: ?[]const u8) ![]const u8 {
        var r = Reader{ .data = shader.entries };
        while (r.data.len != 0) {
            const kind = try r.read(u8);
            const key = try r.take(try r.read(u16));
            const physical = try r.take(try r.read(u16));
            if (kind == stage and (logical == null or logical.?.len == 0 or std.mem.eql(u8, logical.?, key))) return physical;
        }
        return error.MissingEntry;
    }
};
pub const Pipeline = struct {
    shader: *const Shader,
    fragment: ?*const Shader = null,
    vertex_entry: []const u8 = "vs_main",
    fragment_entry: []const u8 = "fs_main",
    layout: enum { none, instance_float4, strip_float2_uv },
    blend: enum { replace, additive },
};
pub const Draw = struct {
    pipeline: Pipeline,
    clear: [4]f64 = @splat(0),
    width: u32,
    height: u32,
    uniform: []const u8,
    instances: []const u8,
    vertices: u32,
    count: u32,
    scale: [2]f64,
    opacity: f64,

    pub fn validate(d: Draw) error{Invalid}!void {
        if (d.width == 0 or d.height == 0 or d.width > 4096 or d.height > 4096 or
            d.uniform.len > 4096 or d.count == 0 or d.count > 2048 or
            !std.math.isFinite(d.opacity) or d.opacity < 0 or d.opacity > 1) return error.Invalid;
        for (d.clear) |c| if (!std.math.isFinite(c) or c < 0 or c > 1) return error.Invalid;
        for (d.scale) |s| if (!std.math.isFinite(s) or s <= 0) return error.Invalid;
        switch (d.pipeline.layout) {
            .none => if (d.vertices != 3 or d.count != 1 or d.instances.len != 0) return error.Invalid,
            .strip_float2_uv => if (d.uniform.len != 16 or d.vertices != 4 or d.count != 1 or d.instances.len != 64) return error.Invalid,
            .instance_float4 => if (d.uniform.len == 0 or d.vertices != 6 or d.instances.len != 16 * d.count) return error.Invalid,
        }
    }
};

// File-level admission precedes shader or bytecode decoding. A caller
// can explicitly pin any reviewed file. Keep the original orb shorthand.
pub fn trusted(bytes: []const u8, pin: []const u8) bool {
    const expected = if (std.mem.eql(u8, pin, "1")) "07622607ea72eb73d975a40ec6383d989e415689a43b97dfcd9cdfffd80c6d18" else pin;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), expected);
}

// A v4 RSTB variant contains an entry table and a length-prefixed module.
const Reader = struct {
    data: []const u8,
    fn take(r: *Reader, n: usize) ![]const u8 {
        if (n > r.data.len) return error.Truncated;
        defer r.data = r.data[n..];
        return r.data[0..n];
    }
    fn read(r: *Reader, comptime T: type) !T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
};
pub const Variant = struct { source: []const u8, entries: []const u8 };
pub fn variant(bytes: []const u8, target: u8) !Variant {
    var r = Reader{ .data = bytes };
    if (!std.mem.eql(u8, try r.take(7), "\x00BTSR\x04\x00")) return error.Unsupported;
    const n = try r.read(u8);
    const tags = try r.read(u8);
    var selected: ?Reader = null;
    for (0..n) |_| {
        const key = try r.read(u8);
        const range = try r.take(8);
        if (key == target) selected = .{ .data = range };
    }
    for (0..tags) |_| {
        _ = try r.read(u8);
        _ = try r.take(try r.read(u16));
    }
    var range = selected orelse return error.Missing;
    _ = try r.take(try range.read(u32));
    var blob = Reader{ .data = try r.take(try range.read(u32)) };
    const count = try blob.read(u8);
    if (count == 0) return error.NoEntries;
    const entries = blob.data;
    for (0..count) |_| {
        if (try blob.read(u8) > 1) return error.Unsupported;
        for (0..2) |_| {
            const name = try blob.take(try blob.read(u16));
            if (name.len == 0 or std.mem.indexOfScalar(u8, name, 0) != null) return error.Invalid;
        }
    }
    const entry_len = entries.len - blob.data.len;
    const source = try blob.take(try blob.read(u32));
    if (blob.data.len != 0 or source.len == 0) return error.Invalid;
    return .{ .source = source, .entries = entries[0..entry_len] };
}

pub fn module(bytes: []const u8, target: u8) ![]const u8 {
    return (try variant(bytes, target)).source;
}

test "invalid variant extents and missing modules fail before compilation" {
    try std.testing.expectError(error.Truncated, module("\x00BTSR\x04\x00\x01\x00\x02", 2));
    try std.testing.expectError(error.Missing, module("\x00BTSR\x04\x00\x00\x00", 5));
}

test "reject a truncated instance stream and invalid canvas sizes" {
    const shader = Shader{ .name = "test", .metallib = "", .spirv = "" };
    var d = Draw{
        .pipeline = .{ .shader = &shader, .layout = .instance_float4, .blend = .additive },
        .width = 1600,
        .height = 900,
        .uniform = &@as([32]u8, @splat(0)),
        .instances = &@as([320]u8, @splat(0)),
        .vertices = 6,
        .count = 20,
        .scale = .{ 1, 1 },
        .opacity = 1,
    };
    try d.validate();
    d.count += 1;
    try std.testing.expectError(error.Invalid, d.validate());
    d.count -= 1;
    d.height = 0;
    try std.testing.expectError(error.Invalid, d.validate());
}

test "logical stage entry selection and rejection" {
    const shader = Shader{ .name = "test", .metallib = "", .entries = "\x01\x01\x00a\x02\x00f1\x01\x01\x00b\x02\x00f2" };
    try std.testing.expectEqualStrings("f1", try shader.resolve(1, null));
    try std.testing.expectEqualStrings("f2", try shader.resolve(1, "b"));
    try std.testing.expectError(error.MissingEntry, shader.resolve(0, "a"));
    try std.testing.expectError(error.MissingEntry, shader.resolve(1, "f1"));
}

test "trust is bound to the exact bytes" {
    const pin = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    try std.testing.expect(trusted("abc", pin));
    try std.testing.expect(!trusted("abd", pin));
    try std.testing.expect(!trusted("abc", "1"));
}

test "position and UV strip consumes four vertices and one uniform vector" {
    const shader = Shader{ .name = "test", .metallib = "" };
    var d = Draw{ .pipeline = .{ .shader = &shader, .layout = .strip_float2_uv, .blend = .replace }, .width = 175, .height = 175, .uniform = &@as([16]u8, @splat(0)), .instances = &@as([64]u8, @splat(0)), .vertices = 4, .count = 1, .scale = .{ 1, 1 }, .opacity = 1 };
    try d.validate();
    d.instances = d.instances[0..48];
    try std.testing.expectError(error.Invalid, d.validate());
}
