// One decoder process per fixture so corrupt files cannot hide other results.
const std = @import("std");
const core = @import("core");
const compiler = @import("script_compiler");
const Str = []const u8;
const Count = struct { key: u64, name: ?Str, count: usize = 0 };
const Board = struct { object: ?usize = null, name: ?Str = null, types: []Count = &.{} };
const Asset = struct { object: usize, key: u64, name: ?Str, payload: ?Str };
const Script = struct { object: usize, board: usize, key: u64, asset: u64, emission: ?Str = null, draw_calls: ?Str = null };

// Exercise only the frontend. Never run emitted code or compile untrusted shaders.
fn emission(a: std.mem.Allocator, objects: []const core.RivObj, assets: []const Asset, script: *Script) !Str {
    if (script.asset >= assets.len) return "Missing asset";
    const asset = assets[script.asset];
    if (asset.key != 529 or asset.payload == null) return "Missing payload";
    const bytes = field(objects[asset.object + 1], 212).?;
    if (bytes.len < 3) return "Invalid header";
    if (bytes[0] & 128 != 0) return "Signed header";
    if (bytes[1] != 6 and bytes[1] != 7) return std.fmt.allocPrint(a, "Luau v{d}", .{bytes[1]});
    var diag = compiler.Diagnostic{};
    const src = compiler.compileWithDiagnostic(a, bytes, 0, script.key == 603, &diag) catch |err| {
        if (diag.symbol().len == 0) return @errorName(err);
        return std.fmt.allocPrint(a, "{s} · {s}", .{ @errorName(err), diag.symbol() });
    };
    a.free(src);
    script.draw_calls = if (diag.uses_gpu)
        (if (diag.draws_paths) "GPU and drawPath" else "GPU")
    else if (diag.calls_draw)
        (if (diag.draws_paths) "draw and drawPath" else "draw")
    else if (diag.draws_paths)
        "drawPath"
    else
        "no drawPath or GPU calls";
    return "Emitted Zig";
}
const Input = struct { parent: i64, name: ?Str, key: u64 };

fn field(obj: core.RivObj, key: u16) ?Str {
    for (obj.props) |p| if (p.key == key and p.value == .bytes) return p.value.bytes;
    return null;
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const args = try std.process.argsAlloc(a);
    const data = try std.fs.cwd().readFileAlloc(a, args[1], 1 << 28);
    const dec = core.decode(a, data) orelse return error.DecodeFailed;
    var boards: std.ArrayList(Board) = .empty;
    var assets: std.ArrayList(Asset) = .empty;
    var scripts: std.ArrayList(Script) = .empty;
    var inputs: std.ArrayList(Input) = .empty;
    var counts = std.AutoArrayHashMap(u64, Count).init(a);
    try boards.append(a, .{});
    for (dec.objects, 0..) |o, i| {
        if (o.type_key == 1) {
            boards.items[boards.items.len - 1].types = try a.dupe(Count, counts.values());
            counts.clearRetainingCapacity();
            try boards.append(a, .{ .object = i, .name = field(o, 4) });
        }
        const entry = try counts.getOrPut(o.type_key);
        if (!entry.found_existing) entry.value_ptr.* = .{ .key = o.type_key, .name = o.type_name };
        entry.value_ptr.count += 1;
        // Rive file.cpp includes ScriptModuleAsset, unlike spike3/fileAssetAt.
        switch (o.type_key) {
            103, 104, 105, 141, 406, 649, 529, 970, 1071 => {
                var payload: ?Str = null;
                var name: ?Str = null;
                for (o.props) |p| {
                    if (std.mem.eql(u8, p.name, "Asset.name") and p.value == .bytes) name = p.value.bytes;
                }
                if ((o.type_key == 529 or o.type_key == 970) and i + 1 < dec.objects.len and dec.objects[i + 1].type_key == 106) {
                    if (field(dec.objects[i + 1], 212)) |bytes| {
                        const enc = std.base64.standard.Encoder;
                        payload = enc.encode(try a.alloc(u8, enc.calcSize(bytes.len)), bytes);
                    }
                }
                try assets.append(a, .{ .object = i, .key = o.type_key, .name = name, .payload = payload });
            },
            else => {},
        }
        var asset: ?u64 = switch (o.type_key) {
            603, 629, 637, 640, 646, 647, 972 => 0,
            else => null,
        };
        for (o.props) |p| {
            if (std.mem.endsWith(u8, p.name, ".scriptAssetId") and p.value == .uint) asset = p.value.uint;
        }
        if (asset) |slot| try scripts.append(a, .{ .object = i, .board = boards.items.len - 1, .key = o.type_key, .asset = slot });
        if (std.mem.startsWith(u8, o.type_name orelse "", "ScriptInput"))
            try inputs.append(a, .{ .parent = o.parent_obj, .name = field(o, 4), .key = o.type_key });
    }
    boards.items[boards.items.len - 1].types = counts.values();
    for (scripts.items) |*script| {
        if (script.key == 603 or script.key == 637)
            script.emission = try emission(a, dec.objects, assets.items, script);
    }
    const json = try std.json.Stringify.valueAlloc(a, .{ .boards = boards.items, .assets = assets.items, .scripts = scripts.items, .inputs = inputs.items }, .{});
    try std.fs.File.stdout().writeAll(json);
}
