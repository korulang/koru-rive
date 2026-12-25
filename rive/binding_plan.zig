// Resolve paths once while the decoder and its arena are alive.
const std = @import("std");
const core = @import("rive_core.zig");
const live = @import("binding.zig");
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
const Context = struct { vm: u32, instance: ?usize, parent: ?usize, path: Str, first: usize, end: usize = 0 };
const Member = struct { name: Str, child: ?usize = null, source: ?usize = null };
pub const Builder = struct {
    a: Alloc,
    d: *const core.Decoded,
    manifest: Manifest = .{},
    models: std.ArrayList(usize) = .empty,
    converters: std.ArrayList(usize) = .empty,
    contexts: std.ArrayList(Context) = .empty,
    members: std.ArrayList(Member) = .empty,
    sources: std.ArrayList(live.Source) = .empty,
    edges: std.ArrayList(live.Edge) = .empty,
    ops: std.ArrayList(live.Op) = .empty,
    animations: usize = 0,
    skipped: usize = 0,
    pub fn init(a: Alloc, d: *const core.Decoded) !Builder {
        var b = Builder{ .a = a, .d = d };
        for (d.objects, 0..) |o, i| switch (o.type_key) {
            435 => try b.models.append(a, i),
            177, 488, 489, 490, 499, 500, 504, 514, 515, 516, 517, 519, 530, 531, 532, 534, 535, 536, 568, 591, 617, 629 => try b.converters.append(a, i),
            642 => if (i + 1 < d.objects.len and d.objects[i + 1].type_key == 106) {
                try b.manifest.read(a, bytes(d.objects[i + 1], 212));
            },
            else => {},
        };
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
            426, 428, 432, 433, 441, 442, 444, 449, 501, 565, 566, 586, 587, 599 => if (u(o, 554, none) == pid) return o,
            446, 447, 427 => continue,
            else => break,
        };
        return null;
    }
    fn context(b: *Builder, vm: u32, ord: u64, parent: ?usize, path: Str) !?usize {
        if (vm >= b.models.items.len) return null;
        const index = b.contexts.items.len;
        const ctx = Context{ .vm = vm, .instance = b.instance(vm, ord), .parent = parent, .path = path, .first = b.members.items.len };
        try b.contexts.append(b.a, ctx);
        for (b.d.objects[b.models.items[vm] + 1 ..]) |o| {
            switch (o.type_key) {
                435, 437, 1 => break,
                430, 431, 434, 436, 439, 440, 443, 448, 502, 509, 511, 563, 564, 584, 585, 598, 1034, 1043 => {},
                else => continue,
            }
            const name = bytes(o, 557);
            const pid = b.members.items.len - ctx.first;
            const member = try b.members.addOne(b.a);
            member.* = .{ .name = name };
            const kind: live.Kind = switch (o.type_key) {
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
                .index => 560,
            };
            const initial = if (b.value(ctx, pid)) |obj| get(obj, k, kind) orelse continue else live.Value{ .kind = kind, .n = if (kind == .color) 0xff000000 else 0 };
            member.source = b.sources.items.len;
            try b.sources.append(b.a, .{ .path = try join(b.a, path, name), .vm = vm, .property = @intCast(pid), .initial = initial });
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
                const child = try b.context(vm, if (ref) |r| u(r, 577, 0) else 0, c, try join(b.a, ctx.path, b.members.items[mid].name));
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
    fn flatten(b: *Builder, id: u64, budget: *usize) !bool {
        if (id >= b.converters.items.len or budget.* == 0) return false;
        budget.* -= 1;
        const ix = b.converters.items[id];
        const o = b.d.objects[ix];
        var op = live.Op{ .id = @intCast(o.type_key) };
        switch (o.type_key) {
            499 => {
                for (b.d.objects[ix + 1 ..]) |item| {
                    if (item.type_key != 498) break;
                    if (!try b.flatten(u(item, 679, none), budget)) return false;
                }
                return true;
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
                if (u(o, 714, none) != none) return false;
                op.flag = @truncate(u(o, 715, 0));
                if (u(o, 713, 1) == 0) op.flag |= 16;
                op.args = .{ f(o, 716, 1), f(o, 717, 1), f(o, 718, 1), f(o, 719, 1) };
            },
            534 => {
                if (u(o, 758, none) != none) return false;
                op.args[0] = f(o, 756, 1);
                op.anim = b.animations;
                b.animations += 1;
            },
            504, 531, 535, 617 => {},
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
            268, 246, 561, 635 => .string,
            245, 593, 634, 895 => .boolean,
            686, 687, 870 => .trigger,
            637, 872, 560 => .index,
            7, 8, 13...18, 47, 70, 140, 243, 274, 575, 636, 1047, 1048 => .number,
            else => return false,
        };
        const target = b.d.objects[ix];
        const action = switch (target.type_key) {
            471...475, 503, 567 => true,
            else => false,
        };
        const initial = get(target, key, kind) orelse return false;
        const first = b.ops.items.len;
        const before = b.animations;
        const id = u(o, 660, none);
        var budget: usize = 64;
        if (id != none and !try b.flatten(id, &budget)) {
            b.ops.shrinkRetainingCapacity(first);
            b.animations = before;
            return false;
        }
        try b.edges.append(b.a, .{ .object = ix, .action = action, .key = key, .scope = scope, .source = source, .flags = flags, .first = first, .count = b.ops.items.len - first, .initial = initial });
        return true;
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
                if (!try b.bind(ctx, scope, target, o)) b.skipped += 1;
                continue;
            }
            if (o.type_key == 446) continue;
            target = i;
            if (o.type_key == 92 or o.type_key == 451 or o.type_key == 452) {
                const ord = u(o, 197, none);
                if (ord >= b.d.artboards.len) continue;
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
        const ctx = (try b.context(vm, ord, null, "")) orelse return .{};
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
        try w.writeAll("},\n");
    }
    try w.writeAll("},.ops=&.{\n");
    for (p.ops) |o| {
        try w.print(".{{.id={d},.flag={d},.anim={d},.args=.{{", .{ o.id, o.flag, o.anim });
        for (o.args) |x| try w.print("{d},", .{x});
        try w.writeAll("}},\n");
    }
    try w.print("}},.animations={d}}};\n", .{p.animations});
}
