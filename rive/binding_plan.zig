// Resolve paths once while the decoder and its arena are alive.
const std = @import("std");
const core = @import("rive_core.zig");
const live = @import("binding.zig");
const compiler = @import("script_compiler.zig");
const Alloc = std.mem.Allocator;
const Obj = core.RivObj;
const Str = []const u8;
const none = std.math.maxInt(u64);
fn prop(o: Obj, k: u16) ?core.PropValue {
    for (o.props) |p| if (p.key == k) return p.value;
    return null;
}
fn u(o: Obj, k: u16, d: u64) u64 {
    const v = prop(o, k) orelse return d;
    return switch (v) {
        .uint => v.uint,
        else => d,
    };
}
fn f(o: Obj, k: u16, d: f32) f32 {
    const v = prop(o, k) orelse return d;
    return switch (v) {
        .dbl => v.dbl,
        else => d,
    };
}
fn bytes(o: Obj, k: u16) Str {
    const v = prop(o, k) orelse return "";
    return switch (v) {
        .bytes => v.bytes,
        else => "",
    };
}
fn get(o: Obj, k: u16, kind: live.Kind) ?live.Value {
    const v = prop(o, k) orelse return .{ .kind = kind, .n = switch (k) {
        16...18 => 1,
        37 => 0xff747474,
        555 => 0xff000000,
        638, 836 => 0xff1d1d1d,
        else => 0,
    } };
    return switch (v) {
        .uint => |n| .{ .kind = kind, .n = @floatFromInt(n) },
        .sint => |n| live.Value.number(@floatFromInt(n)),
        .color => |c| live.Value.color(c),
        .boolean => |b| live.Value.boolean(b),
        .dbl => |n| if (std.math.isFinite(n)) live.Value.number(n) else null,
        .bytes => |s| live.Value.string(s),
    };
}
const Reader = struct {
    data: Str,
    fn take(r: *Reader, n: usize) ?Str {
        if (n > r.data.len) return null;
        const s = r.data[0..n];
        r.data = r.data[n..];
        return s;
    }
    fn next(r: *Reader) ?u32 {
        var x: u32 = 0;
        var shift: u5 = 0;
        while (r.data.len > 0) {
            const b = r.data[0];
            r.data = r.data[1..];
            if (shift == 28 and b > 15) return null;
            x |= @as(u32, b & 127) << shift;
            if (b < 128) return x;
            shift += 7;
        }
        return null;
    }
};
const Manifest = struct {
    names: std.AutoHashMapUnmanaged(u32, Str) = .{},
    paths: std.AutoHashMapUnmanaged(u32, Str) = .{},
    fn read(m: *Manifest, a: Alloc, data: Str) !void {
        var r = Reader{ .data = data };
        while (r.data.len > 0) {
            const section = r.next() orelse return error.InvalidManifest;
            var part = Reader{ .data = r.take(r.next() orelse return error.InvalidManifest) orelse return error.InvalidManifest };
            if (section > 1) continue;
            const n = part.next() orelse return error.InvalidManifest;
            for (0..n) |_| {
                const id = part.next() orelse return error.InvalidManifest;
                const len = part.next() orelse return error.InvalidManifest;
                if (section == 0) try m.names.put(a, id, part.take(len) orelse return error.InvalidManifest) else {
                    const begin = part.data;
                    for (0..len) |_| _ = part.next() orelse return error.InvalidManifest;
                    try m.paths.put(a, id, begin[0 .. begin.len - part.data.len]);
                }
            }
            if (part.data.len != 0) return error.InvalidManifest;
        }
    }
};
const Context = struct { vm: u32, instance: ?usize, parent: ?usize, path: Str, first: usize, end: usize = 0, copy: usize = 0 };
// A scripted data converter admitted into the plan. zig is the generated
// converter struct source (compileConverter output); codegen emits it into
// the scene and wires instance hooks positionally by ordinal. object/asset
// are decoded-stream indexes, kept for input resolution and diagnostics.
pub const ScriptKind = enum { converter, interpolator };
pub const ScriptConv = struct { object: usize, asset: usize, zig: Str, uses_data: bool = false, kind: ScriptKind = .converter };
// An input edge of a scripted converter: edge indexes the plan edge feeding
// the input, name is the script-side input field.
pub const InputBind = struct { converter: usize, edge: usize, object: usize, name: Str };
const Member = struct { name: Str, child: ?usize = null, source: ?usize = null };
const SourceKey = struct { copy: usize, instance: usize, property: usize };
pub const Builder = struct {
    a: Alloc,
    d: *const core.Decoded,
    manifest: Manifest = .{},
    models: std.ArrayList(usize) = .empty,
    converters: std.ArrayList(usize) = .empty,
    interpolators: std.ArrayList(usize) = .empty,
    assets: std.ArrayList(usize) = .empty,
    scripts: std.ArrayList(ScriptConv) = .empty,
    script_inputs: std.ArrayList(InputBind) = .empty,
    contexts: std.ArrayList(Context) = .empty,
    members: std.ArrayList(Member) = .empty,
    sources: std.ArrayList(live.Source) = .empty,
    edges: std.ArrayList(live.Edge) = .empty,
    ops: std.ArrayList(live.Op) = .empty,
    animations: usize = 0,
    skipped: usize = 0,
    row_parent: ?usize = null,
    row_number: usize = 0,
    next_scope: usize = 0,
    lists: std.AutoHashMapUnmanaged(usize, usize) = .{},
    enums: std.AutoHashMapUnmanaged(usize, u64) = .{},
    interned: std.AutoHashMapUnmanaged(SourceKey, usize) = .{},
    next_copy: usize = 1,
    pub fn init(a: Alloc, d: *const core.Decoded) !Builder {
        var b = Builder{ .a = a, .d = d };
        var backboard = true;
        for (d.objects, 0..) |o, i| {
            if (o.type_key == 1) backboard = false;
            switch (o.type_key) {
                435 => try b.models.append(a, i),
                177, 488, 489, 490, 499, 500, 504, 514, 515, 516, 517, 519, 530, 531, 532, 534, 535, 536, 568, 591, 617, 629 => try b.converters.append(a, i),
                28, 138, 139, 174, 175, 972 => if (backboard) try b.interpolators.append(a, i),
                642 => if (i + 1 < d.objects.len and d.objects[i + 1].type_key == 106) {
                    try b.manifest.read(a, bytes(d.objects[i + 1], 212));
                },
                105, 141, 406, 649, 529, 1071, 970 => try b.assets.append(a, i),
                else => {},
            }
        }
        return b;
    }
    fn instance(b: *Builder, vm: u32, ord: u64) ?usize {
        var n: usize = 0;
        for (b.d.objects, 0..) |o, i| if (o.type_key == 437 and u(o, 566, none) == vm) {
            if (n == ord) return i;
            n += 1;
        };
        return null;
    }
    fn value(b: *Builder, ctx: Context, pid: usize) ?Obj {
        const ix = ctx.instance orelse return null;
        for (b.d.objects[ix + 1 ..]) |o| switch (o.type_key) {
            426, 428, 432, 433, 441, 442, 444, 449, 501, 565, 566, 586, 587, 599, 1035, 1044 => if (u(o, 554, none) == pid) return o,
            446, 447, 427 => continue,
            else => break,
        };
        return null;
    }
    fn context(b: *Builder, vm: u32, ord: u64, parent: ?usize, path: Str, local: ?usize, synthetic: bool) !?usize {
        if (vm >= b.models.items.len) return null;
        const index = b.contexts.items.len;
        const backing = local orelse b.instance(vm, ord);
        var copy: usize = if (parent) |p| b.contexts.items[p].copy else 0;
        if (synthetic) {
            copy = b.next_copy;
            b.next_copy += 1;
        }
        const ctx = Context{ .vm = vm, .instance = backing, .parent = parent, .path = path, .first = b.members.items.len, .copy = copy };
        try b.contexts.append(b.a, ctx);
        for (b.d.objects[b.models.items[vm] + 1 ..]) |o| {
            switch (o.type_key) {
                435, 437, 1 => break,
                430, 431, 434, 436, 439, 440, 443, 448, 502, 509, 511, 563, 564, 584, 585, 598, 1034, 1043 => {},
                else => continue,
            }
            const name = bytes(o, 557);
            const pid = b.members.items.len - ctx.first;
            const identity: ?SourceKey = if (ctx.instance) |instance_ix| .{ .copy = ctx.copy, .instance = instance_ix, .property = pid } else null;
            const existing = if (identity) |key| b.interned.get(key) else null;
            const source_index = existing orelse b.sources.items.len;
            const member = try b.members.addOne(b.a);
            member.* = .{ .name = name };
            const kind: live.Kind = switch (o.type_key) {
                434 => .list,
                564 => .index,
                584, 585, 1034, 1043 => .asset,
                598 => .artboard,
                431 => .number,
                448 => .boolean,
                440 => .color,
                443 => .string,
                502 => .trigger,
                439, 509, 511 => .index,
                else => continue,
            };
            const k: u16 = switch (kind) {
                .number => 575,
                .boolean => 593,
                .string => 561,
                .color => 555,
                .trigger => 687,
                .index => if (o.type_key == 564) 814 else 560,
                .list => 966,
                .asset => 824,
                .artboard => 846,
            };
            var initial = if (b.value(ctx, pid)) |obj| get(obj, k, kind) orelse continue else live.Value{ .kind = kind, .n = if (kind == .color) 0xff000000 else 0 };
            if (kind == .list) {
                initial.n = 0;
                if (ctx.instance) |ix| {
                    for (b.d.objects[ix + 1 ..], ix + 1..) |obj, j| {
                        if (obj.type_key == 437 or obj.type_key == 435 or obj.type_key == 1) break;
                        if (obj.type_key != 441 or u(obj, 554, none) != pid) continue;
                        try b.lists.put(b.a, source_index, j + 1);
                        for (b.d.objects[j + 1 ..]) |item| {
                            if (item.type_key != 427) break;
                            initial.n += 1;
                        }
                        break;
                    }
                }
            }
            if (kind == .asset or kind == .artboard) {
                const ref = b.value(ctx, pid);
                if (ref == null or prop(ref.?, k) == null) initial.n = std.math.maxInt(u32);
            }
            if (o.type_key == 564 and b.row_parent != null) initial.n = @floatFromInt(b.row_number);
            if (o.type_key == 439) try b.enums.put(b.a, source_index, u(o, 574, none));
            member.source = source_index;
            if (existing == null) {
                if (identity) |key| try b.interned.put(b.a, key, source_index);
                try b.sources.append(b.a, .{ .path = try join(b.a, path, name), .vm = vm, .property = @intCast(pid), .initial = initial });
            }
        }
        b.contexts.items[index].end = b.members.items.len;
        return index;
    }
    fn join(a: Alloc, p: Str, n: Str) !Str {
        return if (p.len == 0) n else try std.fmt.allocPrint(a, "{s}/{s}", .{ p, n });
    }
    fn descend(b: *Builder, c: usize, pid: usize) !?usize {
        const ctx = b.contexts.items[c];
        if (pid >= ctx.end - ctx.first) return null;
        const mid = ctx.first + pid;
        if (b.members.items[mid].child) |ch| return ch;
        const ref = b.value(ctx, pid);
        if (ref != null and ref.?.type_key != 444) return null;
        var i: usize = 0;
        for (b.d.objects[b.models.items[ctx.vm] + 1 ..]) |o| {
            switch (o.type_key) {
                435, 437, 1 => break,
                430, 431, 434, 436, 439, 440, 443, 448, 502, 509, 511, 563, 564, 584, 585, 598, 1034, 1043 => {},
                else => continue,
            }
            if (i == pid) {
                if (o.type_key != 436) return null;
                const vm = std.math.cast(u32, u(o, 565, none)) orelse return null;
                const child = try b.context(vm, if (ref) |r| u(r, 577, 0) else 0, c, try join(b.a, ctx.path, b.members.items[mid].name), null, false);
                b.members.items[mid].child = child;
                return child;
            }
            i += 1;
        }
        return null;
    }
    fn resolve(b: *Builder, base: usize, raw: Str, named: bool, mount: bool) !?usize {
        var path = Reader{ .data = raw };
        if (named) path.data = b.manifest.paths.get(path.next() orelse return null) orelse return null;
        var parent: ?usize = base;
        ancestors: while (parent) |start| {
            parent = b.contexts.items[start].parent;
            var r = path;
            if (!named and (r.next() orelse return null) != b.contexts.items[start].vm) continue;
            var c = start;
            while (r.data.len > 0) {
                const id = r.next() orelse return null;
                const ctx = b.contexts.items[c];
                const pid: usize = if (!named) id else blk: {
                    const name = b.manifest.names.get(id) orelse return null;
                    for (b.members.items[ctx.first..ctx.end], 0..) |m, i| if (std.mem.eql(u8, m.name, name)) break :blk i;
                    continue :ancestors;
                };
                if (pid >= ctx.end - ctx.first) continue :ancestors;
                if (!mount and r.data.len == 0) return b.members.items[ctx.first + pid].source;
                c = (try b.descend(c, pid)) orelse continue :ancestors;
            }
            if (mount) return c;
        }
        return null;
    }
    fn expression(b: *Builder, ctx: usize, ix: usize) !?[]const live.Token {
        var queue: std.ArrayList(live.Token) = .empty;
        var ops: std.ArrayList(live.Token) = .empty;
        const Prec = struct {
            fn of(code: u32) u8 {
                return switch (code) {
                    0, 1 => 2,
                    2, 3 => 3,
                    else => 0,
                };
            }
        };
        for (b.d.objects[ix + 1 ..], ix + 1..) |item, i| {
            if (item.type_key == 447) {
                // A binding immediately after a literal supplies its live value.
                if (i == ix + 1 or b.d.objects[i - 1].type_key != 543 or
                    u(item, 586, none) != 777 or u(item, 660, none) != none or
                    u(item, 587, 0) & ~@as(u64, 16) != 0) return null;
                const src = (try b.resolve(ctx, bytes(item, 588), u(item, 587, 0) & 16 != 0, false)) orelse return null;
                if (b.sources.items[src].initial.kind != .number) return null;
                queue.items[queue.items.len - 1].source = src;
                continue;
            }
            if (item.type_key < 538 or item.type_key > 545) break;
            if (i - ix > 64) return null;
            var t = live.Token{ .id = @intCast(item.type_key) };
            switch (t.id) {
                543, 545 => {
                    t.n = f(item, 777, 0);
                    if (!std.math.isFinite(t.n)) return null;
                    try queue.append(b.a, t);
                },
                541 => {
                    t.code = @truncate(u(item, 775, 0));
                    if (t.code > 4) return null;
                    while (ops.getLastOrNull()) |top| {
                        if (top.id != 541 or Prec.of(top.code) < Prec.of(t.code)) break;
                        try queue.append(b.a, ops.pop().?);
                    }
                    try ops.append(b.a, t);
                },
                542, 544 => {
                    t.code = @truncate(u(item, 776, 0));
                    if (i + 1 < b.d.objects.len and b.d.objects[i + 1].type_key == 540) t.argc = 0;
                    try ops.append(b.a, t);
                },
                538, 540 => {
                    while (ops.getLastOrNull()) |top| {
                        if (top.id != 541) break;
                        try queue.append(b.a, ops.pop().?);
                    }
                    if (ops.items.len == 0) return null;
                    if (t.id == 538) ops.items[ops.items.len - 1].argc += 1 else {
                        const open = ops.pop().?;
                        if (open.id == 542) try queue.append(b.a, open);
                    }
                },
                else => return null,
            }
        }
        while (ops.pop()) |t| {
            if (t.id != 541) return null;
            try queue.append(b.a, t);
        }
        if (queue.items.len == 0) return null;
        return queue.items;
    }
    // Module sources for require resolution: every module-flagged script
    // asset, under both its plain name and its folder-qualified path.
    fn moduleSources(b: *Builder) ![]compiler.ModuleSource {
        var out: std.ArrayList(compiler.ModuleSource) = .empty;
        for (b.d.objects, 0..) |o, i| {
            if (o.type_key != 529 or prop(o, 914) == null) continue;
            if (i + 1 >= b.d.objects.len or b.d.objects[i + 1].type_key != 106) continue;
            const payload = bytes(b.d.objects[i + 1], 212);
            const name = bytes(o, 203);
            try out.append(b.a, .{ .name = name, .bytes = payload });
            const folder = bytes(o, 926);
            if (folder.len != 0) {
                try out.append(b.a, .{ .name = try std.fmt.allocPrint(b.a, "{s}/{s}", .{ folder, name }), .bytes = payload });
            }
        }
        return out.items;
    }
    fn scriptConverter(b: *Builder, ix: usize) !?usize {
        const o = b.d.objects[ix];
        const id = u(o, 892, none);
        if (id >= b.assets.items.len) return null;
        const asset_ix = b.assets.items[@intCast(id)];
        const asset = b.d.objects[asset_ix];
        if (asset.type_key != 529 or asset_ix + 1 >= b.d.objects.len) return null;
        if (b.d.objects[asset_ix + 1].type_key != 106) return null;
        const payload = bytes(b.d.objects[asset_ix + 1], 212);
        if (payload.len == 0) return null;
        const modules = try b.moduleSources();
        var diagnostic: compiler.Diagnostic = .{};
        const zig = compiler.compileConverter(b.a, payload, b.scripts.items.len, modules, &diagnostic) catch return null;
        const ord = b.scripts.items.len;
        try b.scripts.append(b.a, .{ .object = ix, .asset = asset_ix, .zig = zig, .uses_data = diagnostic.uses_data, .kind = .converter });
        return ord;
    }
    fn scriptInterpolator(b: *Builder, ix: usize) !?usize {
        const o = b.d.objects[ix];
        const id = u(o, 1015, none);
        if (id >= b.assets.items.len) return null;
        const asset_ix = b.assets.items[@intCast(id)];
        const asset = b.d.objects[asset_ix];
        if (asset.type_key != 529 or asset_ix + 1 >= b.d.objects.len) return null;
        if (b.d.objects[asset_ix + 1].type_key != 106) return null;
        const payload = bytes(b.d.objects[asset_ix + 1], 212);
        if (payload.len == 0) return null;
        const modules = try b.moduleSources();
        var diagnostic: compiler.Diagnostic = .{};
        const zig = compiler.compileConverter(b.a, payload, b.scripts.items.len, modules, &diagnostic) catch return null;
        const ord = b.scripts.items.len;
        try b.scripts.append(b.a, .{ .object = ix, .asset = asset_ix, .zig = zig, .uses_data = diagnostic.uses_data, .kind = .interpolator });
        return ord;
    }
    // Serialized default value of a script input object.
    fn inputInitial(o: Obj) ?live.Value {
        return switch (o.type_key) {
            611 => live.Value.number(f(o, 243, 0)),
            626 => live.Value.color(if (prop(o, 836)) |v| switch (v) { .color => v.color, .uint => @intCast(v.uint), else => 0 } else 0),
            627 => live.Value.string(bytes(o, 561)),
            631 => live.Value.boolean(if (prop(o, 245)) |v| switch (v) { .boolean => v.boolean, .uint => v.uint != 0, else => false } else false),
            else => null,
        };
    }
    // Input binds sit in the stream directly after their input object,
    // inside the converter's object run — outside any artboard walk. They
    // are ordinary source-to-target edges whose target is the input's value
    // property, emitted ahead of every converter edge so advance ordering
    // feeds inputs before conversions read them.
    fn inputBinds(b: *Builder, ctx: usize, conv_ord: usize, ix: usize) anyerror!bool {
        const input_types = [_]u64{ 611, 621, 626, 627, 631 };
        var j = ix + 1;
        while (j < b.d.objects.len) : (j += 1) {
            const input = b.d.objects[j];
            if (!std.mem.containsAtLeastScalar(u64, &input_types, 1, input.type_key)) break;
            const name = bytes(input, 4);
            if (j + 1 < b.d.objects.len and b.d.objects[j + 1].type_key == 447) {
                const bo = b.d.objects[j + 1];
                j += 1;
                const flags: u8 = @truncate(u(bo, 587, 0));
                const key = std.math.cast(u16, u(bo, 586, none)) orelse return false;
                const initial = inputInitial(input) orelse return false;
                const source = (try b.resolve(ctx, bytes(bo, 588), flags & 16 != 0, false)) orelse return false;
                const first = b.ops.items.len;
                const before = b.animations;
                const cid = u(bo, 660, none);
                var budget: usize = 64;
                if (cid != none and !try b.flatten(ctx, cid, &budget)) {
                    b.ops.shrinkRetainingCapacity(first);
                    b.animations = before;
                    return false;
                }
                try b.edges.append(b.a, .{ .object = j - 1, .key = key, .scope = 0, .source = source, .flags = flags, .first = first, .count = b.ops.items.len - first, .initial = initial, .script_input = conv_ord });
                try b.script_inputs.append(b.a, .{ .converter = conv_ord, .edge = b.edges.items.len - 1, .object = j - 1, .name = name });
            }
        }
        return true;
    }
    fn flatten(b: *Builder, ctx: usize, id: u64, budget: *usize) !bool {
        if (id >= b.converters.items.len or budget.* == 0) return false;
        budget.* -= 1;
        const ix = b.converters.items[id];
        const o = b.d.objects[ix];
        var op = live.Op{ .id = @intCast(o.type_key) };
        switch (o.type_key) {
            499 => {
                for (b.d.objects[ix + 1 ..]) |item| {
                    if (item.type_key != 498) break;
                    if (!try b.flatten(ctx, u(item, 679, none), budget)) return false;
                }
                return true;
            },
            536 => {
                op.tokens = (try b.expression(ctx, ix)) orelse return false;
                op.flag = @truncate(u(o, 887, 0));
                op.anim = b.animations;
                b.animations += 1;
            },
            177 => {
                var args: std.ArrayList(live.Token) = .empty;
                var i = ix + 1;
                if (std.mem.eql(u8, bytes(o, 485), "{")) op.flag = 1 else if (bytes(o, 485).len != 0) return false;
                if (bytes(o, 486).len != 0) return false;
                while (i + 1 < b.d.objects.len) : (i += 2) {
                    const arg = b.d.objects[i];
                    if (arg.type_key != 157 and arg.type_key != 176) break;
                    const link = b.d.objects[i + 1];
                    if (link.type_key != 447 or u(link, 660, none) != none) return false;
                    const src = (try b.resolve(ctx, bytes(link, 588), u(link, 587, 0) & 16 != 0, false)) orelse return false;
                    try args.append(b.a, .{ .id = @intCast(arg.type_key), .name = bytes(arg, 481), .source = src });
                }
                if (args.items.len == 0) return false;
                op.tokens = args.items;
            },
            489 => op.args[0] = @floatFromInt(u(o, 669, 0)),
            490 => {
                op.flag = @truncate(u(o, 764, 0));
                op.args[0] = @floatFromInt(@min(25, u(o, 765, 0)));
            },
            500, 514, 515 => {
                op.flag = @truncate(u(o, 682, 0));
                op.args[0] = f(o, 681, 1);
            },
            519 => {
                op.flag = @truncate(u(o, 715, 0));
                if (u(o, 713, 1) == 0) op.flag |= 16;
                const iid = u(o, 714, none);
                if (iid != none) {
                    if (iid >= b.interpolators.items.len) return false;
                    const interp_ix = b.interpolators.items[@intCast(iid)];
                    if (b.d.objects[interp_ix].type_key != 972) return false;
                    const ord = (try b.scriptInterpolator(interp_ix)) orelse return false;
                    if (ord > 0xffffff) return false;
                    if (!try b.inputBinds(ctx, ord, interp_ix)) return false;
                    op.flag |= 128 | @as(u32, @intCast(ord)) << 8;
                }
                op.args = .{ f(o, 716, 1), f(o, 717, 1), f(o, 718, 1), f(o, 719, 1) };
            },
            534 => {
                op.flag = std.math.maxInt(u32);
                const iid = u(o, 758, none);
                if (iid != none) {
                    if (iid >= b.interpolators.items.len) return false;
                    const interp_ix = b.interpolators.items[@intCast(iid)];
                    const interp = &b.d.objects[interp_ix];
                    switch (interp.type_key) {
                        28 => {
                            const e = core.easeFromInterpolatorObj(interp).?;
                            for ([_]f32{ e.x1, e.y1, e.x2, e.y2 }) |v| if (!std.math.isFinite(v)) return false;
                            op.cubic = e;
                        },
                        972 => {
                            const ord = (try b.scriptInterpolator(interp_ix)) orelse return false;
                            if (!try b.inputBinds(ctx, ord, interp_ix)) return false;
                            op.flag = @intCast(ord);
                        },
                        else => return false,
                    }
                }
                op.args[0] = f(o, 756, 1);
                op.anim = b.animations;
                b.animations += 1;
            },
            530 => {
                op.args[0] = @floatFromInt(u(o, 743, 1));
                op.pattern = bytes(o, 744);
                op.flag = @truncate(u(o, 745, 0));
            },
            532 => op.flag = @truncate(u(o, 746, 1)),
            568 => {
                const model = u(o, 816, none);
                op.flag = if (model < b.models.items.len) @intCast(model) else std.math.maxInt(u32);
            },
            504, 531, 535, 591, 617 => {},
            629 => {
                const ord = (try b.scriptConverter(ix)) orelse return false;
                // Input edges first: their op chains complete inside their own
                // spans, then this op joins the outer chain last. Scripted
                // objects are cloned per use, so input edges clone with them.
                if (!try b.inputBinds(ctx, ord, ix)) return false;
                op.flag = @intCast(ord);
            },
            else => return false,
        }
        for (op.args) |x| if (!std.math.isFinite(x)) return false;
        try b.ops.append(b.a, op);
        return true;
    }
    fn bind(b: *Builder, ctx: usize, scope: usize, ix: usize, o: Obj) !bool {
        const flags: u8 = @truncate(u(o, 587, 0));
        const source = (try b.resolve(ctx, bytes(o, 588), flags & 16 != 0, false)) orelse return false;
        const key = std.math.cast(u16, u(o, 586, none)) orelse return false;
        const kind: live.Kind = switch (key) {
            37, 555, 638, 836 => .color,
            268, 246, 561, 635, 817, 1126, 482 => .string,
            800, 874, 932, 966 => .list,
            197, 272, 493, 846, 876 => .artboard,
            206, 279, 824 => .asset,
            823 => b.sources.items[source].initial.kind,
            296, 596, 1027, 1028, 158 => .index,
            196, 364, 606 => .boolean,
            20, 21, 90, 91, 114, 115, 285, 299, 483, 592, 692, 762, 763, 777, 781, 783, 784, 808, 809, 810, 811, 864, 865, 907, 908 => .number,
            245, 593, 634, 895 => .boolean,
            686, 687, 870 => .trigger,
            637, 872, 560 => .index,
            7, 8, 13...18, 47, 70, 140, 243, 274, 575, 636, 1047, 1048 => .number,
            else => return false,
        };
        const target = b.d.objects[ix];
        const action = switch (target.type_key) {
            471...475, 503, 567, 588, 590, 596, 597 => true,
            else => false,
        };
        const initial = get(target, key, kind) orelse return false;
        const first = b.ops.items.len;
        const before = b.animations;
        const edges_before = b.edges.items.len;
        const inputs_before = b.script_inputs.items.len;
        const id = u(o, 660, none);
        var budget: usize = 64;
        if (id != none and !try b.flatten(ctx, id, &budget)) {
            b.ops.shrinkRetainingCapacity(first);
            b.animations = before;
            b.edges.shrinkRetainingCapacity(edges_before);
            b.script_inputs.shrinkRetainingCapacity(inputs_before);
            return false;
        }
        const choices = if (key == 296) try b.options(ix, source) else &.{};
        try b.edges.append(b.a, .{ .parent_list = b.row_parent, .row = b.row_number, .options = choices, .object = ix, .action = action, .key = key, .scope = scope, .source = source, .flags = flags, .first = first, .count = b.ops.items.len - first, .initial = initial });
        return true;
    }
    fn options(b: *Builder, ix: usize, src: usize) ![]const u32 {
        var slots: std.ArrayList(u32) = .empty;
        var names: std.ArrayList(Str) = .empty;
        for (b.d.objects) |obj| {
            if (obj.parent_obj != ix or obj.slot < 0) continue;
            switch (obj.type_key) {
                42, 79...83, 85, 87...90, 154, 165, 520...522, 625, 653, 668 => continue,
                else => {},
            }
            try slots.append(b.a, @intCast(obj.slot));
            try names.append(b.a, bytes(obj, 4));
        }
        const id = b.enums.get(src) orelse return slots.items;
        var mapped: std.ArrayList(u32) = .empty;
        var n: usize = 0;
        for (b.d.objects, 0..) |obj, i| {
            if (obj.type_key != 438 and obj.type_key != 512) continue;
            defer n += 1;
            if (n != id) continue;
            for (b.d.objects[i + 1 ..]) |v| {
                if (v.type_key != 445) break;
                const slot = for (names.items, slots.items) |name, slot| {
                    if (std.mem.eql(u8, name, bytes(v, 578))) break slot;
                } else std.math.maxInt(u32);
                try mapped.append(b.a, slot);
            }
            break;
        }
        return mapped.items;
    }
    fn rowBoard(b: *Builder, ix: usize, vm: u32) ?usize {
        for (b.d.objects) |obj| {
            if (obj.type_key != 648 or obj.parent_obj != ix or u(obj, 935, none) != vm) continue;
            const ord = u(obj, 934, none);
            if (ord < b.d.artboards.len) return b.d.artboards[ord];
        }
        for (b.d.artboards) |ab| if (u(b.d.objects[ab], 583, none) == vm) return ab;
        return null;
    }
    fn rows(b: *Builder, ctx: usize, ei: usize, trail: []const usize) anyerror!void {
        const e = b.edges.items[ei];
        const src = b.sources.items[e.source];
        const start = b.lists.get(e.source);
        var vm: u32 = 0;
        var length = src.initial.n;
        if (start == null) {
            if (e.count != 1 or b.ops.items[e.first].id != 568 or src.initial.kind != .number) return;
            vm = b.ops.items[e.first].flag;
            length = @max(0, @floor(length));
        }
        const count: usize = @intFromFloat(@min(length, 512));
        defer {
            b.row_parent = e.parent_list;
            b.row_number = e.row;
        }
        for (0..count) |index| {
            if (b.next_scope >= 4096 or b.sources.items.len > 16384) break;
            var ord: u64 = 0;
            if (start) |at| {
                const item = b.d.objects[at + index];
                vm = std.math.cast(u32, u(item, 549, none)) orelse continue;
                ord = u(item, 550, 0);
            }
            const ab = b.rowBoard(e.object, vm) orelse continue;
            b.row_parent = ei;
            b.row_number = index;
            const path = try std.fmt.allocPrint(b.a, "{s}[{d}]", .{ src.path, index });
            const child = (try b.context(vm, ord, ctx, path, null, start == null)) orelse continue;
            b.next_scope += 1;
            try b.walk(ab, child, b.d.objects.len + b.next_scope, trail);
        }
    }
    fn walk(b: *Builder, ab: usize, ctx: usize, scope: usize, stack: []const usize) !void {
        if (stack.len >= 32 or std.mem.indexOfScalar(usize, stack, ab) != null) return;
        const trail = try b.a.alloc(usize, stack.len + 1);
        @memcpy(trail[0..stack.len], stack);
        trail[stack.len] = ab;
        var target = ab;
        for (b.d.objects[ab + 1 ..], ab + 1..) |o, i| {
            if (o.type_key == 1) break;
            if (o.type_key == 447) {
                if (!try b.bind(ctx, scope, target, o)) {
                    b.skipped += 1;
                } else if (b.d.objects[target].type_key == 559 and u(o, 586, none) == 800) {
                    try b.rows(ctx, b.edges.items.len - 1, trail);
                }
                continue;
            }
            if (o.type_key == 446) continue;
            target = i;
            if (o.type_key == 92 or o.type_key == 451 or o.type_key == 452) {
                const ord = u(o, 197, none);
                if (ord >= b.d.artboards.len) continue;
                // A stateful mount can own its own 437 object, even when
                // the model is also present in the enclosing data context.
                if (prop(o, 1014)) |state| if (state == .boolean and state.boolean) {
                    const local = for (b.d.objects[i + 1 ..], i + 1..) |member, j| {
                        if (member.type_key == 1) break null;
                        if (member.type_key == 437 and member.parent_obj == i) break j;
                    } else null;
                    if (local) |instance_ix| {
                        const model = std.math.cast(u32, u(b.d.objects[instance_ix], 566, none)) orelse continue;
                        const prefix = try std.fmt.allocPrint(b.a, "{s}@{d}", .{ b.contexts.items[ctx].path, i });
                        const scoped = (try b.context(model, 0, ctx, prefix, instance_ix, false)) orelse continue;
                        try b.walk(b.d.artboards[ord], scoped, i, trail);
                        continue;
                    }
                };
                const path = bytes(o, 582);
                const child = if (path.len == 0) ctx else (try b.resolve(ctx, path, false, true)) orelse continue;
                try b.walk(b.d.artboards[ord], child, i, trail);
            }
        }
    }
    pub fn compile(b: *Builder, ab: usize, ord: u64) !live.Plan {
        const vm = std.math.cast(u32, u(b.d.objects[ab], 583, none)) orelse return .{};
        return b.compileRelative(ab, vm, ord);
    }
    pub fn compileRelative(b: *Builder, ab: usize, vm: u32, ord: u64) !live.Plan {
        const ctx = (try b.context(vm, ord, null, "", null, false)) orelse return .{};
        try b.walk(ab, ctx, 0, &.{});
        return .{ .sources = b.sources.items, .edges = b.edges.items, .ops = b.ops.items, .animations = b.animations };
    }
};

fn literal(w: anytype, v: live.Value) !void {
    if (v.kind == .string) try w.print("__live.Value.string(\"{f}\").?", .{std.zig.fmtString(v.text())}) else try w.print(".{{.kind=.{s},.n={d}}}", .{ @tagName(v.kind), v.n });
}
pub fn emit(w: anytype, p: live.Plan) !void {
    try w.writeAll("const __live=@import(\"rive/binding.zig\");\nconst __plan=__live.Plan{.sources=&.{\n");
    for (p.sources) |s| {
        try w.print(".{{.path=\"{f}\",.vm={d},.property={d},.slot={?d},.initial=", .{ std.zig.fmtString(s.path), s.vm, s.property, s.slot });
        try literal(w, s.initial);
        try w.writeAll("},\n");
    }
    try w.writeAll("},.edges=&.{\n");
    for (p.edges) |e| {
        try w.print(".{{.object={d},.key={d},.scope={d},.action={},.source={d},.flags={d},.first={d},.count={d},.initial=", .{ e.object, e.key, e.scope, e.action, e.source, e.flags, e.first, e.count });
        try literal(w, e.initial);
        if (e.parent_list) |parent| try w.print(",.parent_list={d},.row={d}", .{ parent, e.row });
        if (e.script_input) |ord| try w.print(",.script_input={d}", .{ord});
        if (e.options.len != 0) {
            try w.writeAll(",.options=&.{");
            for (e.options) |slot| try w.print("{d},", .{slot});
            try w.writeAll("}");
        }
        try w.writeAll("},\n");
    }
    try w.writeAll("},.ops=&.{\n");
    for (p.ops) |o| {
        try w.print(".{{.id={d},.flag={d},.anim={d},.args=.{{", .{ o.id, o.flag, o.anim });
        for (o.args) |x| try w.print("{d},", .{x});
        try w.writeAll("},");
        if (o.cubic) |e| try w.print(".cubic=.{{.itype=28,.x1={d},.y1={d},.x2={d},.y2={d}}},", .{ e.x1, e.y1, e.x2, e.y2 });
        if (o.pattern.len != 0) try w.print(".pattern=\"{f}\",", .{std.zig.fmtString(o.pattern)});
        try w.writeAll(".tokens=&.{");
        for (o.tokens) |t| try w.print(".{{.id={d},.code={d},.n={d},.argc={d},.source={?d},.name=\"{f}\"}},", .{ t.id, t.code, t.n, t.argc, t.source, std.zig.fmtString(t.name) });
        try w.writeAll("}},\n");
    }
    try w.print("}},.animations={d}}};\n", .{p.animations});
}

fn testObject(type_key: u64, props: []const core.Prop) core.RivObj {
    return .{ .type_key = type_key, .type_name = null, .parent = -1, .parent_obj = -1, .style_obj = -1, .slot = -1, .props = @constCast(props) };
}
fn testProp(key: u16, value: core.PropValue) core.Prop {
    return .{ .key = key, .name = "", .field = 0, .value = value };
}

test "file-backed list rows intern shared instances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const main_path = [_]u8{ 0, 0 };
    const item_path = [_]u8{ 1, 0 };
    const root_vm_name = [_]core.Prop{testProp(557, .{ .bytes = "MainVM" })};
    const buttons_name = [_]core.Prop{testProp(557, .{ .bytes = "Buttons" })};
    const row_vm_name = [_]core.Prop{testProp(557, .{ .bytes = "ItemVM" })};
    const label_name = [_]core.Prop{testProp(557, .{ .bytes = "Label" })};
    const root_instance = [_]core.Prop{testProp(566, .{ .uint = 0 })};
    const list_value = [_]core.Prop{testProp(554, .{ .uint = 0 })};
    const item_one = [_]core.Prop{ testProp(549, .{ .uint = 1 }), testProp(550, .{ .uint = 2 }) };
    const item_two = [_]core.Prop{ testProp(549, .{ .uint = 1 }), testProp(550, .{ .uint = 1 }) };
    const item_three_a = [_]core.Prop{ testProp(549, .{ .uint = 1 }), testProp(550, .{ .uint = 0 }) };
    const item_three_b = [_]core.Prop{ testProp(549, .{ .uint = 1 }), testProp(550, .{ .uint = 0 }) };
    const row_instance = [_]core.Prop{testProp(566, .{ .uint = 1 })};
    const label_three = [_]core.Prop{ testProp(554, .{ .uint = 0 }), testProp(561, .{ .bytes = "THREE" }) };
    const label_two = [_]core.Prop{ testProp(554, .{ .uint = 0 }), testProp(561, .{ .bytes = "TWO" }) };
    const label_one = [_]core.Prop{ testProp(554, .{ .uint = 0 }), testProp(561, .{ .bytes = "ONE" }) };
    const main_board_vm = [_]core.Prop{testProp(583, .{ .uint = 0 })};
    const row_board_vm = [_]core.Prop{testProp(583, .{ .uint = 1 })};
    const no_props = [_]core.Prop{};
    const main_bind = [_]core.Prop{ testProp(586, .{ .uint = 800 }), testProp(588, .{ .bytes = main_path[0..] }) };
    const text_target = [_]core.Prop{testProp(268, .{ .bytes = "text" })};
    const text_bind = [_]core.Prop{ testProp(586, .{ .uint = 268 }), testProp(588, .{ .bytes = item_path[0..] }) };
    var objects = [_]core.RivObj{
        testObject(435, &root_vm_name),
        testObject(434, &buttons_name),
        testObject(435, &row_vm_name),
        testObject(443, &label_name),
        testObject(437, &root_instance),
        testObject(441, &list_value),
        testObject(427, &item_one),
        testObject(427, &item_two),
        testObject(427, &item_three_a),
        testObject(427, &item_three_b),
        testObject(437, &row_instance),
        testObject(433, &label_three),
        testObject(437, &row_instance),
        testObject(433, &label_two),
        testObject(437, &row_instance),
        testObject(433, &label_one),
        testObject(1, &main_board_vm),
        testObject(559, &no_props),
        testObject(447, &main_bind),
        testObject(1, &row_board_vm),
        testObject(107, &text_target),
        testObject(447, &text_bind),
    };
    var artboards = [_]usize{ 16, 19 };
    const decoded = core.Decoded{ .objects = objects[0..], .artboards = artboards[0..] };
    var builder = try Builder.init(a, &decoded);
    const plan = try builder.compile(16, 0);
    try std.testing.expectEqual(4, plan.sources.len);
    try std.testing.expectEqual(5, plan.edges.len);
    try std.testing.expect(plan.edges[3].source == plan.edges[4].source);
    try std.testing.expect(plan.edges[2].source != plan.edges[3].source);
    try std.testing.expectEqualStrings("THREE", plan.sources[plan.edges[3].source].initial.text());
}

test "number-to-list rows remain independent cells" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const main_path = [_]u8{ 0, 0 };
    const item_path = [_]u8{ 1, 0 };
    const root_vm_name = [_]core.Prop{testProp(557, .{ .bytes = "MainVM" })};
    const num_name = [_]core.Prop{testProp(557, .{ .bytes = "num" })};
    const row_vm_name = [_]core.Prop{testProp(557, .{ .bytes = "RowVM" })};
    const index_name = [_]core.Prop{testProp(557, .{ .bytes = "List Index" })};
    const row_label_name = [_]core.Prop{testProp(557, .{ .bytes = "Label" })};
    const converter_props = [_]core.Prop{testProp(816, .{ .uint = 1 })};
    const root_instance = [_]core.Prop{testProp(566, .{ .uint = 0 })};
    const row_instance = [_]core.Prop{testProp(566, .{ .uint = 1 })};
    const number_value = [_]core.Prop{ testProp(554, .{ .uint = 0 }), testProp(575, .{ .dbl = 2 }) };
    const row_label_value = [_]core.Prop{ testProp(554, .{ .uint = 1 }), testProp(561, .{ .bytes = "ROW" }) };
    const main_board_vm = [_]core.Prop{testProp(583, .{ .uint = 0 })};
    const row_board_vm = [_]core.Prop{testProp(583, .{ .uint = 1 })};
    const no_props = [_]core.Prop{};
    const main_bind = [_]core.Prop{ testProp(586, .{ .uint = 800 }), testProp(588, .{ .bytes = main_path[0..] }), testProp(660, .{ .uint = 0 }) };
    const text_target = [_]core.Prop{testProp(268, .{ .bytes = "text" })};
    const text_bind = [_]core.Prop{ testProp(586, .{ .uint = 268 }), testProp(588, .{ .bytes = item_path[0..] }) };
    var objects = [_]core.RivObj{
        testObject(435, &root_vm_name),
        testObject(431, &num_name),
        testObject(435, &row_vm_name),
        testObject(564, &index_name),
        testObject(443, &row_label_name),
        testObject(568, &converter_props),
        testObject(437, &root_instance),
        testObject(442, &number_value),
        testObject(437, &row_instance),
        testObject(433, &row_label_value),
        testObject(1, &main_board_vm),
        testObject(559, &no_props),
        testObject(447, &main_bind),
        testObject(1, &row_board_vm),
        testObject(107, &text_target),
        testObject(447, &text_bind),
    };
    var artboards = [_]usize{ 10, 13 };
    const decoded = core.Decoded{ .objects = objects[0..], .artboards = artboards[0..] };
    var builder = try Builder.init(a, &decoded);
    const plan = try builder.compile(10, 0);
    try std.testing.expectEqual(5, plan.sources.len);
    try std.testing.expectEqual(3, plan.edges.len);
    try std.testing.expect(plan.edges[1].source != plan.edges[2].source);
    try std.testing.expectEqual(0, plan.sources[plan.edges[1].source].initial.n);
    try std.testing.expectEqual(1, plan.sources[plan.edges[2].source].initial.n);
    try std.testing.expect(plan.sources[2].initial.text().len != 0);
    try std.testing.expectEqualStrings("ROW", plan.sources[2].initial.text());
    try std.testing.expectEqualStrings("ROW", plan.sources[4].initial.text());
}

test "scoreboard and dashboard cubic converters ease at a quarter duration" {
    for ([_][]const u8{ "superbowl", "data_viz_demo" }, [_]f32{ 0.25, 0.8 }, [_]usize{ 4, 6 }) |name, duration, expected| {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const path = try std.fmt.allocPrint(a, "rive-cpp/tests/unit_tests/assets/{s}.riv", .{name});
        const data = std.fs.cwd().readFileAlloc(a, path, 16 << 20) catch |err| switch (err) {
            error.FileNotFound => return error.SkipZigTest,
            else => return err,
        };
        const d = core.decode(a, data).?;
        var b = try Builder.init(a, &d);
        const p = try b.compile(d.artboards[0], 0);
        var count: usize = 0;
        for (p.ops) |op| {
            if (op.id != 534 or op.cubic == null) continue;
            count += 1;
            try std.testing.expectEqual(duration, op.args[0]);
            var isolated = op;
            isolated.anim = 0;
            var store = live.Storage(1, 1, 1){};
            const g = store.open(.{
                .sources = &.{.{ .path = "x", .initial = .{} }},
                .edges = &.{.{ .source = 0, .object = 1, .key = 13, .count = 1 }},
                .ops = &.{isolated},
                .animations = 1,
            });
            g.advance(0.01);
            g.advance(0.01);
            try std.testing.expect(g.set("x", live.Value.number(1)));
            g.advance(0);
            g.advance(duration / 4);
            try std.testing.expectApproxEqAbs(@as(f64, 0.129162), g.targets[0].value.n, 0.00001);
            g.advance(duration * 0.75);
            try std.testing.expectApproxEqAbs(@as(f64, 1), g.targets[0].value.n, 0.00001);
        }
        try std.testing.expectEqual(expected, count);
    }
}

test "Spotify seconds groups pad both live formula results" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = std.fs.cwd().readFileAlloc(a, "rive-cpp/tests/unit_tests/assets/spotify_kids_demo.riv", 16 << 20) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    const d = core.decode(a, data).?;
    var b = try Builder.init(a, &d);
    const p = try b.compile(d.artboards[1], 0);
    var clock = live.Clock{};
    const g = live.Graph{
        .plan = p,
        .sources = try a.alloc(live.Cell, p.sources.len),
        .targets = try a.alloc(live.Target, p.edges.len),
        .motions = try a.alloc(live.Motion, p.animations),
        .clock = &clock,
    };
    g.reset();
    g.advance(0);
    const current = g.edge(0, 1589, 268).?;
    const left = g.edge(0, 1599, 268).?;
    // Set the clock after initial reverse bindings have run.
    try std.testing.expect(g.set("Current Time Seconds", live.Value.number(7)));
    g.advance(0);
    try std.testing.expectEqualStrings("07", g.targets[current].value.text());
    try std.testing.expectEqualStrings("19", g.targets[left].value.text());
    try std.testing.expect(g.set("Current Time Seconds", live.Value.number(21)));
    g.advance(0);
    try std.testing.expectEqualStrings("21", g.targets[current].value.text());
    try std.testing.expectEqualStrings("05", g.targets[left].value.text());
}
