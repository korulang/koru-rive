//! Build-only Luau v6/v7 frontend. Only generated Zig crosses into the scene.
const std = @import("std");
const Builtin = @import("vector_script.zig").Builtin;
const Alloc = std.mem.Allocator;
const Str = []const u8;
const Err = error{ Invalid, Unsupported, Limit, OutOfMemory, MutableGlobal, UnknownGlobal, UnknownBuiltin, MissingDraw, UnsupportedIteration };
const Table = struct { fields: std.StringArrayHashMapUnmanaged(Value) = .empty };
const Value = union(enum) {
    nil,
    boolean: bool,
    number: f64,
    string: Str,
    builtin: Str,
    vector: [2]f64,
    table: *Table,
    function: usize,
    captured_slot: usize,
    module: usize,
    fn str(v: Value) Err!Str {
        return if (v == .string) v.string else error.Invalid;
    }
    fn n(v: Value) Err!f64 {
        return if (v == .number and std.math.isFinite(v.number)) v.number else error.Invalid;
    }
};
fn eq(x: Str, y: Str) bool {
    return std.mem.eql(u8, x, y);
}
fn num(n: f64) Value {
    return .{ .number = n };
}
fn at(values: []const Value, i: usize) Err!Value {
    if (i >= values.len) return error.Invalid;
    return values[i];
}
const Op = enum(u8) {
    NOP = 0,
    LOADNIL = 2,
    LOADB = 3,
    LOADN = 4,
    LOADK = 5,
    MOVE = 6,
    GETGLOBAL = 7,
    SETGLOBAL = 8,
    GETUPVAL = 9,
    GETIMPORT = 12,
    GETTABLE = 13,
    SETTABLE = 14,
    GETTABLEKS = 15,
    SETTABLEKS = 16,
    GETTABLEN = 17,
    SETTABLEN = 18,
    NEWCLOSURE = 19,
    NAMECALL = 20,
    CALL = 21,
    RETURN = 22,
    JUMP = 23,
    JUMPBACK = 24,
    JUMPIF = 25,
    JUMPIFNOT = 26,
    JUMPIFEQ = 27,
    JUMPIFLE = 28,
    JUMPIFLT = 29,
    JUMPIFNOTEQ = 30,
    JUMPIFNOTLE = 31,
    JUMPIFNOTLT = 32,
    ADD = 33,
    SUB = 34,
    MUL = 35,
    DIV = 36,
    MOD = 37,
    POW = 38,
    ADDK = 39,
    SUBK = 40,
    MULK = 41,
    DIVK = 42,
    MODK = 43,
    MINUS = 51,
    LENGTH = 52,
    DIVRK = 72,
    JUMPXEQKNIL = 77,
    POWK = 44,
    CONCAT = 49,
    NEWTABLE = 53,
    DUPTABLE = 54,
    SETLIST = 55,
    FORNPREP = 56,
    FORNLOOP = 57,
    FORGLOOP = 58,
    FORGPREP_INEXT = 59,
    FASTCALL3 = 60,
    DUPCLOSURE = 64,
    PREPVARARGS = 65,
    FASTCALL = 68,
    CAPTURE = 70,
    SUBRK = 71,
    FASTCALL1 = 73,
    FASTCALL2 = 74,
    FASTCALL2K = 75,
    JUMPXEQKN = 79,
    JUMPXEQKS = 80,
    _,
};

const Proto = struct { slots: usize, code: []const u8, constants: []Value, captures: []Value, children: []const usize = &.{}, bound: bool = false };
const Reader = struct {
    bytes: Str,
    fn take(r: *Reader, len: usize) Err!Str {
        if (len > r.bytes.len) return error.Invalid;
        defer r.bytes = r.bytes[len..];
        return r.bytes[0..len];
    }
    fn byte(r: *Reader) Err!u8 {
        return (try r.take(1))[0];
    }
    fn int(r: *Reader, comptime T: type) Err!T {
        return std.mem.readInt(T, (try r.take(@sizeOf(T)))[0..@sizeOf(T)], .little);
    }
    fn count(r: *Reader) Err!usize {
        var value: usize = 0;
        for (0..4) |i| {
            const b = try r.byte();
            value |= @as(usize, b & 127) << @intCast(i * 7);
            if (b < 128) return value;
        }
        return error.Limit;
    }
    // Line deltas are stored per instruction word, including AUX words.
    // Debug locals refer to the string pool and occupy no runtime storage.
    fn debugInfo(r: *Reader, words: usize, slots: usize, captures: usize, strings: usize) Err!void {
        _ = try r.count(); // line defined
        if (try r.count() > strings) return error.Invalid;
        if (try r.byte() != 0) {
            const gap = try r.byte();
            if (words == 0 or gap >= 32) return error.Invalid;
            const intervals = ((words - 1) >> @intCast(gap)) + 1;
            _ = try r.take(words);
            _ = try r.take(4 * intervals);
        }
        if (try r.byte() != 0) {
            for (0..try r.count()) |_| {
                if (try r.count() > strings) return error.Invalid;
                const start = try r.count();
                const end = try r.count();
                if (start > end or end > words or try r.byte() >= slots) return error.Invalid;
            }
            if (try r.count() != captures) return error.Invalid;
            for (0..captures) |_| if (try r.count() > strings) return error.Invalid;
        }
    }
    fn proto(r: *Reader, a: Alloc, strings: []const Str) Err!Proto {
        const header = try r.take(5);
        _ = try r.take(try r.count());
        const code = try r.take(4 * try r.count());
        const nk = try r.count();
        if (nk > r.bytes.len) return error.Invalid;
        const k = try a.alloc(Value, nk);
        for (k, 0..) |*v, i| {
            const prev = k[0..i];
            v.* = switch (try r.byte()) {
                0 => .nil,
                1 => .{ .boolean = try r.byte() != 0 },
                2 => num(@bitCast(try r.int(u64))),
                3 => blk: {
                    const index = try r.count();
                    if (index == 0 or index > strings.len) return error.Invalid;
                    break :blk .{ .string = strings[index - 1] };
                },
                4 => blk: {
                    const id = try r.int(u32);
                    const len = id >> 30;
                    if (len == 0) return error.Invalid;
                    var parts: [3]Str = undefined;
                    for (parts[0..len], 0..) |*part, j| {
                        const index = (id >> @intCast(20 - j * 10)) & 1023;
                        part.* = try (try at(prev, index)).str();
                        if (part.len == 0 or std.mem.indexOfScalar(u8, part.*, '.') != null) return error.Unsupported;
                    }
                    break :blk .{ .builtin = try std.mem.join(a, ".", parts[0..len]) };
                },
                5, 8 => |tag| blk: {
                    const t = try a.create(Table);
                    t.* = .{};
                    for (0..try r.count()) |_| {
                        const key = try (try at(prev, try r.count())).str();
                        const j = if (tag == 8) try r.int(i32) else -1;
                        if (j >= 0) try t.fields.put(a, key, try at(prev, @intCast(j)));
                    }
                    break :blk .{ .table = t };
                },
                6 => .{ .function = try r.count() },
                7 => blk: {
                    const x: f32 = @bitCast(try r.int(u32));
                    const y: f32 = @bitCast(try r.int(u32));
                    _ = try r.take(8);
                    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return error.Invalid;
                    break :blk .{ .vector = .{ x, y } };
                },
                else => return error.Unsupported,
            };
        }
        const child_count = try r.count();
        if (child_count > r.bytes.len) return error.Invalid;
        const children = try a.alloc(usize, child_count);
        for (children) |*child| child.* = try r.count();
        try r.debugInfo(code.len / 4, header[0], header[2], strings.len);
        return .{ .slots = header[0], .children = children, .code = code, .constants = k, .captures = try a.alloc(Value, header[2]) };
    }
};

const Instruction = struct {
    op: Op,
    a: usize,
    b: usize,
    c: usize,
    d: usize,
    signed: i16,
    aux: usize,
    pc: usize,
    next: usize,
    target: usize,
    fn read(code: Str, pc: usize) Err!Instruction {
        var r = Reader{ .bytes = code[pc * 4 ..] };
        const op: Op = @enumFromInt(try r.byte());
        const a = try r.byte();
        const b = try r.byte();
        const c = try r.byte();
        const d = b + @as(u16, c) * 256;
        const signed: i16 = @bitCast(d);
        const aux = switch (op) {
            .GETGLOBAL, .SETGLOBAL, .GETIMPORT, .GETTABLEKS, .SETTABLEKS, .NAMECALL, .JUMPIFEQ, .JUMPIFLE, .JUMPIFLT, .JUMPIFNOTEQ, .JUMPIFNOTLE, .JUMPIFNOTLT, .NEWTABLE, .SETLIST, .FORGLOOP, .FASTCALL3, .FASTCALL2, .FASTCALL2K, .JUMPXEQKNIL, .JUMPXEQKN, .JUMPXEQKS => try r.int(u32),
            else => 0,
        };
        return .{ .op = op, .a = a, .b = b, .c = c, .d = d, .signed = signed, .aux = aux, .pc = pc, .next = (code.len - r.bytes.len) / 4, .target = if (op == .LOADB) pc + 1 + c else pc + 1 +% @as(usize, @bitCast(@as(isize, signed))) };
    }
    fn branch(i: Instruction) bool {
        return switch (i.op) {
            .JUMP, .JUMPIF, .JUMPIFNOT, .JUMPIFEQ, .JUMPIFLE, .JUMPIFLT, .JUMPIFNOTEQ, .JUMPIFNOTLE, .JUMPIFNOTLT, .JUMPXEQKNIL, .JUMPXEQKN, .JUMPXEQKS => true,
            .LOADB => i.c != 0,
            else => false,
        };
    }
};

// Forward edges become breaks to lexical labels. A label belongs to the
// innermost loop containing its destination, so exits can cross nested loops.
const Block = struct {
    start: bool = false,
    loop_end: ?usize = null,
    label: ?usize = null,
};
fn blocks(alloc: Alloc, code: Str) Err![]Block {
    const map = try alloc.alloc(Block, code.len / 4);
    @memset(map, .{});
    var pc: usize = 0;
    while (pc < map.len) {
        const i = try Instruction.read(code, pc);
        map[pc].start = true;
        if (i.branch()) {
            if (i.target < i.next or i.target >= map.len) return error.Invalid;
            map[i.target].label = 0;
        }
        if (i.op == .JUMPBACK or i.op == .FORNLOOP or i.op == .FORGLOOP) {
            if (i.target == 0 or i.target >= pc or !map[i.target].start) return error.Invalid;
            if (i.op != .JUMPBACK) {
                const prep = try Instruction.read(code, i.target - 1);
                if (prep.a != i.a or (if (i.op == .FORNLOOP) prep.op != .FORNPREP or prep.target != i.next else prep.op != .FORGPREP_INEXT or prep.target != pc or i.aux != 0x80000002)) return error.UnsupportedIteration;
            }
            map[i.target].loop_end = pc;
        }
        pc = i.next;
    }
    for (map, 0..) |block, j| {
        if (block.label != null and !block.start) return error.Invalid;
        if (block.loop_end) |end| {
            for (map[j + 1 .. end + 1]) |*inner| {
                if (inner.loop_end != null and inner.loop_end.? >= end) return error.Unsupported;
                if (inner.label != null) inner.label = j;
            }
        }
    }
    return map;
}

const Binding = union(enum) { data, builtin: Str, constructor: Str, function: usize, constant_string: Str, module: usize };
const ModuleInfo = struct {
    fields: std.StringHashMapUnmanaged(Value) = .empty,
};
pub const ModuleSource = struct { name: Str, bytes: Str };

const Emitter = struct {
    uses_data: bool = false,
    alloc: Alloc,
    out: std.ArrayList(u8) = .empty,
    functions: std.ArrayList(Proto),
    entry: usize,
    factory: ?usize = null,
    // Only single-assignment module functions have a static identity.
    // The entry runs through the emitter first, before any callback body.
    globals: std.StringHashMapUnmanaged(usize) = .empty,
    callbacks: std.StringHashMapUnmanaged(usize) = .empty,
    capture_count: usize = 0,
    diagnostic: ?*Diagnostic = null,
    // Compile-time module resolution. Module entry protos are interpreted
    // statically and never emitted; their closures join the function list.
    module_sources: std.StringHashMapUnmanaged(Str) = .empty,
    modules: std.ArrayList(ModuleInfo) = .empty,
    module_names: std.StringHashMapUnmanaged(usize) = .empty,
    module_entries: std.AutoHashMapUnmanaged(usize, void) = .empty,
    emitted: std.ArrayList(bool) = .empty,

    fn resolveModule(e: *Emitter, name: Str) Err!usize {
        if (e.module_names.get(name)) |idx| return idx;
        const bytes = e.module_sources.get(name) orelse return error.Unsupported;
        // Parse the module blob and merge its protos after the current list.
        var r = Reader{ .bytes = bytes };
        if (try r.byte() != 0) return error.Unsupported;
        const version = try r.byte();
        if ((version != 6 and version != 7) or try r.byte() != 3) return error.Unsupported;
        const ns = try r.count();
        if (ns > r.bytes.len) return error.Invalid;
        const strings = try e.alloc.alloc(Str, ns);
        for (strings) |*s| s.* = try r.take(try r.count());
        if (try r.byte() != 0) return error.Unsupported;
        const nf = try r.count();
        if (nf > 1024) return error.Limit;
        const offset = e.functions.items.len;
        const base = try e.functions.addManyAsSlice(e.alloc, nf);
        for (base) |*p| p.* = try r.proto(e.alloc, strings);
        try e.emitted.appendNTimes(e.alloc, false, nf);
        const entry = try r.count();
        if (entry >= nf) return error.Invalid;
        // Remap blob-local proto references into the merged list.
        for (base) |*p| {
            for (p.constants) |*v| {
                if (v.* == .function) {
                    if (v.function >= nf) return error.Invalid;
                    v.function += offset;
                }
            }
            if (p.children.len != 0) {
                const remapped = try e.alloc.alloc(usize, p.children.len);
                for (remapped, p.children) |*out, child| {
                    if (child >= nf) return error.Invalid;
                    out.* = child + offset;
                }
                p.children = remapped;
            }
        }
        const index = e.modules.items.len;
        try e.modules.append(e.alloc, .{});
        try e.module_names.put(e.alloc, name, index);
        try e.module_entries.put(e.alloc, entry + offset, {});
        e.modules.items[index] = try e.interpretModule(entry + offset);
        return index;
    }

    // Compile-time interpretation of the module factory idiom: require,
    // table creation and closure binding only. Anything else is rejected so
    // a module with runtime behavior can never be silently miscompiled.
    fn interpretModule(e: *Emitter, entry: usize) Err!ModuleInfo {
        const Reg = union(enum) { unknown, string: Str, require, module: usize, function: usize, table: usize };
        var regs: [256]Reg = @splat(.unknown);
        var tables: std.ArrayList(std.StringHashMapUnmanaged(Value)) = .empty;
        const p = e.functions.items[entry];
        const k = p.constants;
        var info = ModuleInfo{};
        var pc: usize = 0;
        const words = p.code.len / 4;
        while (pc < words) {
            const i = try Instruction.read(p.code, pc);
            pc = i.next;
            switch (i.op) {
                .NOP, .PREPVARARGS => {},
                .LOADNIL, .LOADN, .LOADB => regs[i.a] = .unknown,
                .MOVE => regs[i.a] = regs[i.b],
                .LOADK => {
                    const v = try at(k, i.d);
                    regs[i.a] = if (v == .string) .{ .string = v.string } else .unknown;
                },
                .GETIMPORT => {
                    const imp = try at(k, i.d);
                    if (imp != .builtin) return error.Unsupported;
                    regs[i.a] = if (eq(imp.builtin, "require")) .require else .unknown;
                },
                .CALL => {
                    if (regs[i.a] != .require or i.b != 2 or i.c != 2) return error.Unsupported;
                    if (regs[i.a + 1] != .string) return error.Unsupported;
                    regs[i.a] = .{ .module = try e.resolveModule(regs[i.a + 1].string) };
                },
                .NEWTABLE, .DUPTABLE => {
                    const id = tables.items.len;
                    try tables.append(e.alloc, .empty);
                    regs[i.a] = .{ .table = id };
                },
                .DUPCLOSURE, .NEWCLOSURE => {
                    const child_id = if (i.op == .NEWCLOSURE) blk: {
                        if (i.d >= p.children.len) return error.Invalid;
                        break :blk p.children[i.d];
                    } else blk: {
                        const f = try at(k, i.d);
                        if (f != .function) return error.Unsupported;
                        break :blk f.function;
                    };
                    if (child_id >= e.functions.items.len) return error.Invalid;
                    const child = &e.functions.items[child_id];
                    if (child.bound) return error.Unsupported;
                    child.bound = true;
                    for (child.captures) |*cap| {
                        if (pc >= words) return error.Invalid;
                        const capture = try Instruction.read(p.code, pc);
                        if (capture.op != .CAPTURE) return error.Unsupported;
                        pc = capture.next;
                        switch (regs[capture.b]) {
                            .module => |mid| cap.* = .{ .module = mid },
                            .function => |fid| cap.* = .{ .function = fid },
                            else => return error.Unsupported,
                        }
                    }
                    regs[i.a] = .{ .function = child_id };
                },
                .GETUPVAL => {
                    if (!p.bound) return error.Invalid;
                    switch (try at(p.captures, i.b)) {
                        .module => |mid| regs[i.a] = .{ .module = mid },
                        .function => |fid| regs[i.a] = .{ .function = fid },
                        else => return error.Unsupported,
                    }
                },
                .GETTABLEKS => {
                    const key = try (try at(k, i.aux)).str();
                    switch (regs[i.b]) {
                        .module => |mid| {
                            const fv = e.modules.items[mid].fields.get(key) orelse return error.Unsupported;
                            regs[i.a] = switch (fv) {
                                .function => |fid| .{ .function = fid },
                                else => return error.Unsupported,
                            };
                        },
                        .table => |tid| {
                            const fv = tables.items[tid].get(key) orelse {
                                regs[i.a] = .unknown;
                                continue;
                            };
                            regs[i.a] = switch (fv) {
                                .function => |fid| .{ .function = fid },
                                .module => |mid| .{ .module = mid },
                                else => .unknown,
                            };
                        },
                        else => return error.Unsupported,
                    }
                },
                .SETTABLEKS => {
                    if (regs[i.b] != .table) return error.Unsupported;
                    const key = try (try at(k, i.aux)).str();
                    const value: Value = switch (regs[i.a]) {
                        .function => |fid| .{ .function = fid },
                        .module => |mid| .{ .module = mid },
                        else => return error.Unsupported,
                    };
                    try tables.items[regs[i.b].table].put(e.alloc, key, value);
                },
                .RETURN => {
                    if (i.b == 1) return info;
                    if (regs[i.a] != .table) return error.Unsupported;
                    var it = tables.items[regs[i.a].table].iterator();
                    while (it.next()) |kv| try info.fields.put(e.alloc, kv.key_ptr.*, kv.value_ptr.*);
                    return info;
                },
                else => return error.Unsupported,
            }
        }
        return error.Unsupported;
    }

    fn calleeStatic(e: *Emitter, fid: usize) bool {
        if (fid >= e.functions.items.len) return false;
        for (e.functions.items[fid].captures) |cap| {
            if (cap == .captured_slot) return false;
        }
        return true;
    }

    fn emit(e: *Emitter, comptime fmt: Str, args: anytype) Err!void {
        try e.out.print(e.alloc, fmt, args);
    }
    fn literal(e: *Emitter, v: Value) Err!void {
        switch (v) {
            .nil => try e.emit(".nil", .{}),
            .boolean => |b| try e.emit(".{{.boolean={}}}", .{b}),
            .number => try e.emit("N({d})", .{try v.n()}),
            .vector => |p| try e.emit(".{{.vector=.{{{d},{d}}}}}", .{ p[0], p[1] }),
            .string => |s| try e.emit(".{{.string=\"{f}\"}}", .{std.zig.fmtString(s)}),
            else => return error.Unsupported,
        }
    }
    fn labels(e: *Emitter, map: []Block, start: usize) Err!void {
        var end = map[start].loop_end orelse map.len - 1;
        while (end > start) : (end -= 1) if (map[end].label == start) try e.emit("L{d}: {{\n", .{end});
    }
    fn function(e: *Emitter, id: usize) Err!void {
        const p = e.functions.items[id];
        const map = try blocks(e.alloc, p.code);
        if (map.len == 0 or p.slots == 0) return error.Invalid;
        const k = p.constants;
        var names: [256]Binding = @splat(.data);
        var top: ?usize = null;
        var state_slot: ?usize = null;
        // Only the straight-line factory epilogue may bind callbacks.
        var last_join: usize = 0;
        for (map, 0..) |block, j| {
            if (block.label != null) last_join = j;
            if (block.loop_end) |end| last_join = @max(last_join, end);
        }
        try e.emit("fn f{d}(s:*S,args:[]const V) E!V {{\nvar v:[{d}]V=@splat(.nil);\n@memcpy(v[0..@min(args.len,v.len)],args[0..@min(args.len,v.len)]);\n", .{ id, p.slots });
        try e.emit("_ = &s;\n", .{});
        try e.labels(map, 0);
        var pc: usize = 0;
        while (pc < map.len) {
            const i = try Instruction.read(p.code, pc);
            errdefer |err| {
                if (err == error.Unsupported) {
                    if (e.diagnostic) |diag| diag.instruction(id, i);
                }
            }
            const a = i.a;
            const b = i.b;
            const c = i.c;
            const d = i.d;
            const aux = i.aux;
            if (map[pc].label != null) {
                try e.emit("}}\n", .{});
                names = @splat(.data);
                top = null;
            }
            if (map[pc].loop_end) |end| {
                if ((try Instruction.read(p.code, end)).op == .JUMPBACK) try e.emit("while(true){{\n", .{});
                try e.emit("try s.iteration();\n", .{});
                try e.labels(map, pc);
            }
            pc = i.next;
            if (id == e.entry and (i.branch() or map[i.pc].loop_end != null)) return error.Unsupported;
            // Factories can interleave callbacks and ordinary initializers.
            // Only use temporary registers above the returned state table.
            if (state_slot) |state| switch (i.op) {
                .RETURN => {},
                .SETTABLEKS => if (b != state or a <= state or e.callbacks.contains(try (try at(k, aux)).str())) return error.Unsupported,
                .GETUPVAL, .GETGLOBAL, .GETIMPORT, .LOADNIL, .LOADB, .LOADN, .LOADK, .NEWTABLE, .DUPTABLE => {
                    if (a <= state or i.branch()) return error.Unsupported;
                },
                .CALL => if (a <= state or names[a] != .builtin or b == 0 or c != 2) return error.Unsupported,
                else => return error.Unsupported,
            };
            const old = names[a];
            switch (i.op) {
                .LOADNIL, .LOADB, .LOADN, .LOADK, .GETTABLE, .GETTABLEN, .GETTABLEKS, .NEWTABLE, .DUPTABLE, .MINUS, .LENGTH, .ADD, .SUB, .MUL, .DIV, .MOD, .POW, .ADDK, .SUBK, .MULK, .DIVK, .POWK, .MODK, .SUBRK, .DIVRK, .CALL => names[a] = .data,
                else => {},
            }
            switch (i.op) {
                .NOP, .PREPVARARGS, .FASTCALL, .FASTCALL1, .FASTCALL2, .FASTCALL2K, .FASTCALL3 => {},
                .LOADNIL => try e.emit("v[{d}]=.nil;\n", .{a}),
                .LOADB => try e.emit("v[{d}]=.{{.boolean={}}};\n", .{ a, b != 0 }),
                .LOADN => try e.emit("v[{d}]=N({d});\n", .{ a, i.signed }),
                .LOADK => {
                    const constant = try at(k, d);
                    if (constant == .string) names[a] = .{ .constant_string = constant.string };
                    try e.emit("v[{d}]=", .{a});
                    try e.literal(constant);
                    try e.emit(";\n", .{});
                },
                .MOVE => {
                    names[a] = names[b];
                    // Constant strings annotate the compile-time binding but
                    // still carry a runtime value; only purely static bindings
                    // (functions, modules, builtins) leave no register trace.
                    if (names[a] == .data or names[a] == .constant_string) try e.emit("v[{d}]=v[{d}];\n", .{ a, b });
                },
                .DUPCLOSURE, .NEWCLOSURE => {
                    // NEWCLOSURE indexes the parent's child list, not its constant pool.
                    // Capture slots are refreshed on each invocation. A single slot per
                    // capture suffices for straight-line creation and direct calls to
                    // lower-numbered functions (no recursion or overlapping lifetimes).
                    const child_id = if (i.op == .NEWCLOSURE) blk: {
                        if (d >= p.children.len) return error.Invalid;
                        for (map[0 .. i.pc + 1]) |block| if (block.loop_end != null and block.loop_end.? >= i.pc) return error.Unsupported;
                        break :blk p.children[d];
                    } else blk: {
                        const f = try at(k, d);
                        if (f != .function) return error.Unsupported;
                        break :blk f.function;
                    };
                    if (a >= p.slots or child_id >= id) return error.Invalid;
                    const child = &e.functions.items[child_id];
                    if (i.op == .DUPCLOSURE and id != e.entry and child.captures.len != 0) return error.Unsupported;
                    if (child.bound) return error.Unsupported;
                    child.bound = true;
                    for (child.captures) |*cap| {
                        const capture = try Instruction.read(p.code, pc);
                        if (capture.op != .CAPTURE or capture.a != 0 or capture.b == a) return error.Unsupported;
                        if (capture.b >= p.slots or map[pc].label != null) return error.Invalid;
                        pc = capture.next;
                        switch (names[capture.b]) {
                            .function => |fid| cap.* = .{ .function = fid },
                            .module => |mid| cap.* = .{ .module = mid },
                            .data, .constant_string => {
                                cap.* = .{ .captured_slot = e.capture_count };
                                try e.emit("s.captures[{d}]=v[{d}];\n", .{ e.capture_count, capture.b });
                                e.capture_count += 1;
                            },
                            else => return error.Unsupported,
                        }
                    }
                    names[a] = .{ .function = child_id };
                },
                .SETGLOBAL => {
                    if (a >= p.slots) return error.Invalid;
                    if (id != e.entry or old != .function) return error.MutableGlobal;
                    const key = try (try at(k, aux)).str();
                    const binding = try e.globals.getOrPut(e.alloc, key);
                    if (binding.found_existing) return error.MutableGlobal;
                    binding.value_ptr.* = old.function;
                },
                .GETGLOBAL => {
                    const key = try (try at(k, aux)).str();
                    if (a >= p.slots) return error.Invalid;
                    names[a] = .{ .function = e.globals.get(key) orelse return error.UnknownGlobal };
                },
                .GETUPVAL => {
                    if (!p.bound) return error.Invalid;
                    switch (try at(p.captures, b)) {
                        .function => |fid| names[a] = .{ .function = fid },
                        .module => |mid| names[a] = .{ .module = mid },
                        .captured_slot => |slot| {
                            names[a] = .data;
                            try e.emit("v[{d}]=s.captures[{d}];\n", .{ a, slot });
                        },
                        else => return error.Unsupported,
                    }
                },
                .GETIMPORT => {
                    const imp = try at(k, d);
                    if (imp != .builtin) return error.Invalid;
                    const root = std.mem.sliceTo(imp.builtin, '.');
                    if (e.globals.get(root)) |fid| {
                        if (root.len != imp.builtin.len) return error.Unsupported;
                        names[a] = .{ .function = fid };
                    } else if (eq(root, "Data")) {
                        e.uses_data = true;
                        names[a] = .data;
                        if (eq(imp.builtin, root)) {
                            try e.emit("v[{d}]=.{{.data=s.models}};\n", .{a});
                        } else if (std.mem.indexOfScalar(u8, imp.builtin[5..], '.')) |dot| {
                            if (dot == 0 or !eq(imp.builtin[5 + dot ..], ".new")) return error.Unsupported;
                            names[a] = .{ .constructor = imp.builtin[5 .. 5 + dot] };
                        } else try e.emit("v[{d}]=try (V{{.data=s.models}}).field(\"{f}\");\n", .{ a, std.zig.fmtString(imp.builtin[5..]) });
                    } else if (eq(imp.builtin, "math.pi")) {
                        names[a] = .data;
                        try e.emit("v[{d}]=N(std.math.pi);\n", .{a});
                    } else names[a] = .{ .builtin = imp.builtin };
                },
                .NAMECALL => {
                    if (a >= 255) return error.Invalid;
                    names[a] = .{ .builtin = try (try at(k, aux)).str() };
                    names[a + 1] = .data;
                    try e.emit("v[{d}]=v[{d}];\n", .{ a + 1, b });
                },
                .CALL => {
                    const end = if (b == 0) top orelse return error.Unsupported else a + b;
                    if (end <= a or end > p.slots) return error.Invalid;
                    if (old == .builtin and eq(old.builtin, "require")) {
                        // Module resolution is fully static: the call leaves no
                        // runtime trace and the register binds a module table.
                        if (b != 2 or c != 2 or names[a + 1] != .constant_string) return error.Unsupported;
                        names[a] = .{ .module = try e.resolveModule(names[a + 1].constant_string) };
                        continue;
                    }
                    if (old == .builtin and eq(old.builtin, "ipairs") and c == 4 and b == 2) {
                        try e.emit("v[{d}]=N(0);\n", .{a + 2});
                        continue;
                    }
                    if (old == .builtin and eq(old.builtin, "pcall")) {
                        // Only a statically bound, zero-argument closure returning one value.
                        // Never mask a compiler limitation or resource exhaustion.
                        if (b != 2 or c != 3 or names[a + 1] != .function or names[a + 1].function >= id) return error.Unsupported;
                        try e.emit("if(f{d}(s,&.{{}})) |result| {{v[{d}]=.{{.boolean=true}};v[{d}]=result;}} else |err| {{if(err!=error.Invalid)return err;v[{d}]=.{{.boolean=false}};v[{d}]=.{{.string=@errorName(err)}};}}\n", .{ names[a + 1].function, a, a + 1, a, a + 1 });
                        names[a + 1] = .data;
                        top = null;
                        continue;
                    }
                    const pair = c == 3 and b == 3 and old == .builtin and eq(old.builtin, "positionAndTangent");
                    if (c > 2 and !pair and (c != 5 or old != .function)) return error.Unsupported;
                    if (c == 1) try e.emit("_ = ", .{}) else try e.emit("v[{d}]=", .{a});
                    switch (old) {
                        .constructor => |name| {
                            if (b != 1 or c != 2) return error.Unsupported;
                            try e.emit("try s.construct(\"{f}\");\n", .{std.zig.fmtString(name)});
                        },
                        .builtin => |name| {
                            const op = std.meta.stringToEnum(Builtin, name) orelse {
                                if (e.diagnostic) |diag| diag.set(name);
                                return error.UnknownBuiltin;
                            };
                            if (e.diagnostic) |diag| switch (op) {
                                .draw => diag.calls_draw = true,
                                .drawPath => diag.draws_paths = true,
                                .gpuCanvas, .shader, .@"GPUBuffer.new", .@"GPUPipeline.new", .@"GPUSampler.new", .@"GPUBindGroup.new", .beginRenderPass => diag.uses_gpu = true,
                                else => {},
                            };
                            try e.emit("try s.native(.@\"{s}\",v[{d}..{d}]);\n", .{ @tagName(op), a + 1, end });
                        },
                        .function => |fid| {
                            // Upward calls are safe when the callee captures only
                            // compile-time bindings; runtime capture slots would be
                            // clobbered by overlapping lifetimes.
                            if (fid >= id and !e.calleeStatic(fid)) return error.Unsupported;
                            try e.emit("try f{d}(s,v[{d}..{d}]);\n", .{ fid, a + 1, end });
                        },
                        .data, .constant_string, .module => return error.Unsupported,
                    }
                    if (pair) {
                        names[a + 1] = .data;
                        try e.emit("v[{d}]=s.results[0];\n", .{a + 1});
                    }
                    if (c == 5) try e.emit("@memcpy(v[{d}..][0..3],&s.results);\n", .{a + 1});
                    top = if (c == 0) a + 1 else null;
                },
                .RETURN => {
                    if (id == e.factory and (state_slot == null or state_slot.? != a or pc != map.len or b != 2)) return error.Unsupported;
                    if (id == e.entry) {
                        if (old != .function or b != 2 or e.factory != null or pc != map.len) return error.Unsupported;
                        e.factory = old.function;
                        try e.emit("return .nil;\n", .{});
                    } else {
                        if (b == 5) try e.emit("@memcpy(&s.results,v[{d}..][0..3]);\n", .{a + 1});
                        // RETURN with B=0 forwards the preceding open call's results.
                        if (b == 0 and top != a + 1) return error.Unsupported;
                        switch (b) {
                            1 => try e.emit("return .nil;\n", .{}),
                            0, 2, 5 => try e.emit("return v[{d}];\n", .{a}),
                            else => return error.Unsupported,
                        }
                    }
                },
                .GETTABLE => try e.emit("v[{d}]=try v[{d}].get(try v[{d}].uint());\n", .{ a, b, c }),
                .GETTABLEN => try e.emit("v[{d}]=try v[{d}].get({d});\n", .{ a, b, c + 1 }),
                .SETTABLE => try e.emit("try s.put(v[{d}],try v[{d}].uint(),v[{d}]);\n", .{ b, c, a }),
                .SETTABLEN => try e.emit("try s.put(v[{d}],{d},v[{d}]);\n", .{ b, c + 1, a }),
                .GETTABLEKS => {
                    const key = try (try at(k, aux)).str();
                    if (names[b] == .module) {
                        const fv = e.modules.items[names[b].module].fields.get(key) orelse return error.Unsupported;
                        if (fv != .function) return error.Unsupported;
                        names[a] = .{ .function = fv.function };
                    } else try e.emit("v[{d}]=try v[{d}].field(\"{f}\");\n", .{ a, b, std.zig.fmtString(key) });
                },
                .SETTABLEKS => {
                    const key = try (try at(k, aux)).str();
                    if (old == .function) {
                        if (id != e.factory or e.callbacks.contains(key) or i.pc < last_join) return error.Unsupported;
                        if (state_slot != null and state_slot.? != b) return error.Unsupported;
                        state_slot = b;
                        try e.callbacks.put(e.alloc, key, old.function);
                    } else try e.emit("try s.set(v[{d}],\"{f}\",v[{d}]);\n", .{ b, std.zig.fmtString(key), a });
                },
                .NEWTABLE, .DUPTABLE => {
                    try e.emit("v[{d}]=try s.newTable();\n", .{a});
                    if (i.op == .DUPTABLE) {
                        const template = try at(k, d);
                        if (template != .table) return error.Invalid;
                        var it = template.table.fields.iterator();
                        while (it.next()) |entry| {
                            try e.emit("try s.set(v[{d}],\"{f}\",", .{ a, std.zig.fmtString(entry.key_ptr.*) });
                            try e.literal(entry.value_ptr.*);
                            try e.emit(");\n", .{});
                        }
                    }
                },
                .SETLIST => {
                    const end = if (c == 0) top orelse return error.Unsupported else b + c - 1;
                    if (end < b or end > p.slots) return error.Invalid;
                    for (b..end, aux..) |j, index| try e.emit("try s.put(v[{d}],{d},v[{d}]);\n", .{ a, index, j });
                },
                .LENGTH => try e.emit("v[{d}]=try v[{d}].length();\n", .{ a, b }),
                .CONCAT => {
                    if (c < b) return error.Invalid;
                    try e.emit("v[{d}]=try s.concat(v[{d}..{d}]);\n", .{ a, b, c + 1 });
                },
                .MOD => try e.emit("v[{d}]=try v[{d}].modulo(v[{d}]);\n", .{ a, b, c }),
                .MUL => try e.emit("v[{d}]=try v[{d}].multiply(v[{d}]);\n", .{ a, b, c }),
                .MINUS => try e.emit("v[{d}]=N(-(try v[{d}].n()));\n", .{ a, b }),
                .ADD => try e.emit("v[{d}]=try v[{d}].add(v[{d}]);\n", .{ a, b, c }),
                .SUB, .DIV, .POW, .ADDK, .SUBK, .MULK, .DIVK, .POWK, .MODK, .SUBRK, .DIVRK => {
                    const op: Str = switch (i.op) {
                        .ADDK => " + ",
                        .SUB, .SUBK, .SUBRK => " - ",
                        .MULK => " * ",
                        .DIV, .DIVK, .DIVRK => " / ",
                        else => ", ",
                    };
                    const prefix: Str = switch (i.op) {
                        .POW, .POWK => "std.math.pow(f64,",
                        .MODK => "@mod(",
                        else => "(",
                    };
                    try e.emit("v[{d}]=N({s}", .{ a, prefix });
                    if (i.op == .SUBRK or i.op == .DIVRK) try e.emit("@as(f64,{d})", .{try (try at(k, b)).n()}) else try e.emit("(try v[{d}].n())", .{b});
                    try e.emit("{s}", .{op});
                    if (@intFromEnum(i.op) >= @intFromEnum(Op.ADDK) and @intFromEnum(i.op) <= @intFromEnum(Op.POWK)) {
                        const n = try (try at(k, c)).n();
                        if (i.op == .MODK and n <= 0) return error.Invalid;
                        try e.emit("{d}", .{n});
                    } else try e.emit("(try v[{d}].n())", .{c});
                    try e.emit("));\n", .{});
                },
                .FORNPREP => {
                    if (pc >= map.len or map[pc].loop_end == null) return error.Invalid;
                    try e.emit("while(if(try v[{d}].n()>0) try v[{d}].n()<=try v[{d}].n() else try v[{d}].n()>=try v[{d}].n()){{\n", .{ a + 1, a + 2, a, a + 2, a });
                },
                .FORNLOOP => try e.emit("v[{d}]=N(try v[{d}].n()+try v[{d}].n());\n}}\n", .{ a + 2, a + 2, a + 1 }),
                .FORGPREP_INEXT => {
                    if (pc >= map.len or map[pc].loop_end == null) return error.Invalid;
                    try e.emit("while(true){{\nv[{d}]=N(try v[{d}].n()+1);\nv[{d}]=v[{d}];\nv[{d}]=try v[{d}].get(try v[{d}].uint());\nif(v[{d}]==.nil) break;\n", .{ a + 2, a + 2, a + 3, a + 2, a + 4, a + 1, a + 2, a + 4 });
                },
                .FORGLOOP, .JUMPBACK => try e.emit("}}\n", .{}),
                .JUMP => {},
                .JUMPIF, .JUMPIFNOT => try e.emit("if(v[{d}].truth()=={}) ", .{ a, i.op == .JUMPIF }),
                .JUMPIFEQ, .JUMPIFLE, .JUMPIFLT, .JUMPIFNOTEQ, .JUMPIFNOTLE, .JUMPIFNOTLT => {
                    const cmp: Str = switch (i.op) {
                        .JUMPIFEQ => "==",
                        .JUMPIFLE => "<=",
                        .JUMPIFLT => "<",
                        .JUMPIFNOTEQ => "!=",
                        .JUMPIFNOTLE => ">",
                        else => ">=",
                    };
                    try e.emit("if((try v[{d}].n()) {s} (try v[{d}].n())) ", .{ a, cmp, aux });
                },
                .JUMPXEQKNIL, .JUMPXEQKN, .JUMPXEQKS => {
                    try e.emit("if((", .{});
                    switch (i.op) {
                        .JUMPXEQKNIL => try e.emit("v[{d}]==.nil", .{a}),
                        .JUMPXEQKN => try e.emit("v[{d}]==.number and v[{d}].number=={d}", .{ a, a, try (try at(k, aux & 0xffffff)).n() }),
                        else => try e.emit("v[{d}]==.string and std.mem.eql(u8,v[{d}].string,\"{f}\")", .{ a, a, std.zig.fmtString(try (try at(k, aux & 0xffffff)).str()) }),
                    }
                    try e.emit(")=={}) ", .{aux >> 31 == 0});
                },
                else => return error.Unsupported,
            }
            if (i.branch()) try e.emit("break :L{d};\n", .{i.target});
        }
        try e.emit("}}\n", .{});
    }
    fn callback(e: *Emitter, comptime key: Str, missing: Err) Err!usize {
        return e.callbacks.get(key) orelse return missing;
    }
};

pub fn compile(allocator: Alloc, bytes: Str, slot: usize, is_gpu: bool) Err!Str {
    return compileWithDiagnostic(allocator, bytes, slot, is_gpu, null);
}

// The diagnostic survives the compiler arena. It never enters generated code.
pub const Diagnostic = struct {
    uses_data: bool = false,
    has_draw: bool = false,
    uses_gpu: bool = false,
    calls_draw: bool = false,
    draws_paths: bool = false,
    buffer: [256]u8 = undefined,
    len: usize = 0,
    fn set(d: *Diagnostic, name: Str) void {
        if (name.len > d.buffer.len or !std.unicode.utf8ValidateSlice(name)) return;
        @memcpy(d.buffer[0..name.len], name);
        d.len = name.len;
    }
    fn instruction(d: *Diagnostic, id: usize, i: Instruction) void {
        if (d.len != 0) return;
        var buf: [8]u8 = undefined;
        const name: Str = std.enums.tagName(Op, i.op) orelse
            (std.fmt.bufPrint(&buf, "OP_{d}", .{@intFromEnum(i.op)}) catch unreachable);
        d.len = (std.fmt.bufPrint(&d.buffer, "{s} f{d} pc{d}", .{ name, id, i.pc }) catch unreachable).len;
    }
    pub fn symbol(d: *const Diagnostic) Str {
        return d.buffer[0..d.len];
    }
};

pub fn compileWithDiagnostic(allocator: Alloc, bytes: Str, slot: usize, is_gpu: bool, diagnostic: ?*Diagnostic) Err!Str {
    return compileModule(allocator, bytes, slot, is_gpu, false, diagnostic);
}

pub fn compilePathEffect(allocator: Alloc, bytes: Str, slot: usize, diagnostic: *Diagnostic) Err!Str {
    return compileModule(allocator, bytes, slot, false, true, diagnostic);
}

fn compileModule(allocator: Alloc, bytes: Str, slot: usize, is_gpu: bool, path_effect: bool, diagnostic: ?*Diagnostic) Err!Str {
    return compileModuleImpl(allocator, bytes, slot, is_gpu, path_effect, false, &.{}, diagnostic);
}

pub fn compileConverter(allocator: Alloc, bytes: Str, slot: usize, modules: []const ModuleSource, diagnostic: ?*Diagnostic) Err!Str {
    return compileModuleImpl(allocator, bytes, slot, false, false, true, modules, diagnostic);
}

fn compileModuleImpl(allocator: Alloc, bytes: Str, slot: usize, is_gpu: bool, path_effect: bool, converter: bool, module_sources: []const ModuleSource, diagnostic: ?*Diagnostic) Err!Str {
    if (diagnostic) |diag| diag.* = .{};
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = Reader{ .bytes = bytes };
    if (try r.byte() != 0) return error.Unsupported;
    const version = try r.byte();
    if ((version != 6 and version != 7) or try r.byte() != 3) return error.Unsupported;
    const ns = try r.count();
    if (ns > r.bytes.len) return error.Invalid;
    const strings = try a.alloc(Str, ns);
    for (strings) |*s| s.* = try r.take(try r.count());
    if (try r.byte() != 0) return error.Unsupported;
    const nf = try r.count();
    if (nf > 1024) return error.Limit;
    const funcs = try a.alloc(Proto, nf);
    for (funcs) |*p| p.* = try r.proto(a, strings);
    const entry = try r.count();
    if (entry >= nf) return error.Invalid;
    var functions = std.ArrayList(Proto).empty;
    try functions.appendSlice(a, funcs);
    var e = Emitter{ .alloc = a, .functions = functions, .entry = entry, .diagnostic = diagnostic };
    try e.emitted.appendNTimes(a, false, nf);
    for (module_sources) |ms| try e.module_sources.put(a, ms.name, ms.bytes);
    try e.emit("const __Script{d}=struct {{\nconst V=__vector.Value; const S=__vector.Instance; const E=__vector.Err; const N=__vector.num;\n", .{slot});
    try e.function(entry);
    e.emitted.items[entry] = true;
    const factory = e.factory orelse return error.Unsupported;
    // Luau serializes children before parents. Bind each closure before
    // compiling any GETUPVAL in its body. Module resolution can grow the
    // list during emission, so iterate until every proto is covered.
    while (true) {
        var pending = false;
        var j = e.functions.items.len;
        while (j > 0) {
            j -= 1;
            if (e.emitted.items[j] or e.module_entries.contains(j)) continue;
            e.emitted.items[j] = true;
            try e.function(j);
            pending = true;
        }
        if (!pending) break;
    }
    if (converter) {
        if (diagnostic) |diag| diag.uses_data = e.uses_data;
        try e.emit("fn create(comptime inputs:[]const __vector.Input) E!*S {{\nconst s=try S.create(&.{{}},{d});errdefer s.destroy();\n", .{e.capture_count});
        if (e.uses_data) try e.emit("s.models=&__script_models_{d};\n", .{slot});
        try e.emit("_ = try f{d}(s,&.{{}});s.state=try f{d}(s,&.{{}});\ninline for(inputs)|input|try s.bind(input);\n", .{ entry, factory });
        if (e.callbacks.get("init")) |f| try e.emit("if(!(try f{d}(s,&.{{s.state,.nil}})).truth())return error.Invalid;\n", .{f});
        try e.emit("return s;\n}}\n", .{});
        // The bridge adapts live binding values to scripted data values. A
        // script type error inside the conversion empties the result, exactly
        // like the protected Lua call in the reference runtime; compiler and
        // resource failures stay loud.
        for ([_][]const u8{ "convert", "reverseConvert" }) |method| {
            const f = e.callbacks.get(method) orelse continue;
            const live_name = if (method.len == 7) "convertLive" else "reverseLive";
            try e.emit("fn {s}(s:*S, x:__live.Value) E!?__live.Value {{\n", .{live_name});
            try e.emit("const input = switch (x.kind) {{\n.number => try s.dataValue(.number, x.n, \"\"),\n.string => try s.dataValue(.string, 0, x.text()),\n.boolean => try s.dataValue(.boolean, x.n, \"\"),\n.color => try s.dataValue(.color, x.n, \"\"),\nelse => return null,\n}};\n", .{});
            try e.emit("s.begin();\nconst result = f{d}(s,&.{{s.state,input}}) catch |err| switch (err) {{\nerror.Invalid => return null,\nelse => return err,\n}};\n", .{f});
            try e.emit("if (result != .data_value) return null;\nconst dv = result.data_value;\nreturn switch (dv.kind) {{\n.number => __live.Value.number(dv.n),\n.string => __live.Value.string(dv.s) orelse return null,\n.boolean => __live.Value.boolean(dv.n != 0),\n.color => __live.Value.color(@intFromFloat(dv.n)),\n}};\n}}\n", .{});
        }
        if (e.callbacks.get("transform")) |f| {
            try e.emit("fn transformLive(s:*S,x:f64) E!f64 {{\ns.begin();\nconst result=f{d}(s,&.{{s.state,N(x)}}) catch |err| switch (err) {{\nerror.Invalid => return x,\nelse => return err,\n}};\nreturn switch (result) {{\n.number => result.number,\n.string => std.fmt.parseFloat(f64,result.string) catch 0,\nelse => 0,\n}};\n}}\n", .{f});
        }
        try e.emit("}};\n", .{});
        return allocator.dupe(u8, e.out.items);
    }
    try e.emit("fn create(size:__vector.Point,comptime inputs:[]const __vector.Input,shaders:[]const __vector.gpu.Shader) E!*S {{\nconst s=try S.create(shaders,{d});errdefer s.destroy();\n", .{e.capture_count});
    if (diagnostic) |diag| {
        diag.uses_data = e.uses_data;
        diag.has_draw = e.callbacks.contains("draw");
    }
    if (e.uses_data) try e.emit("s.models=&__script_models_{d};\n", .{slot});
    try e.emit("_ = try f{d}(s,&.{{}});s.state=try f{d}(s,&.{{}});\ninline for(inputs)|input|try s.bind(input);\n", .{ entry, factory });
    if (e.callbacks.get("init")) |f| try e.emit("if(!(try f{d}(s,&.{{s.state,{s}}})).truth())return error.Invalid;\n", .{ f, if (is_gpu or path_effect) ".context" else ".nil" });
    if (!is_gpu and e.callbacks.contains("resize")) {
        try e.emit("_ = try f{d}(s,&.{{s.state,.{{.vector=size}}}});\n", .{e.callbacks.get("resize").?});
    } else try e.emit("_ = size;\n", .{});
    try e.emit("return s;\n}}\n", .{});
    if (e.callbacks.get("advance")) |f| {
        try e.emit("fn advance(s:*S,dt:f64) E!void {{ if(!s.active or (dt==0 and s.shaders.len==0))return; s.begin();s.active=(try f{d}(s,&.{{s.state,N(dt)}})).truth(); if(s.active)s.paint_dirty=true; }}\n", .{f});
    }
    // Path updates belong to each paint provider, not the scene update loop.
    if (path_effect) {
        const f = try e.callback("update", error.Unsupported);
        try e.emit("fn applyPath(s:*S, provider:usize, source:[]const __vector.Command, node:__vector.PaintNode) E![]const __vector.Command {{ return s.applyPath(provider,source,node,f{d}); }}\n}};\n", .{f});
        return allocator.dupe(u8, e.out.items);
    }
    if (e.callbacks.get("update")) |f| {
        try e.emit("fn update(s:*S) E!void {{ if(!s.dirty)return; s.dirty=false; s.begin();_ = try f{d}(s,&.{{s.state}}); s.active=true; }}\n", .{f});
    }
    if (e.callbacks.get("pointerDown")) |f| try e.emit("fn pointerDown(s:*S,pos:__vector.Point) E!void {{s.active=true; s.begin();_ = try f{d}(s,&.{{s.state,.{{.event=pos}}}});}}\n", .{f});
    if (!is_gpu and !e.callbacks.contains("draw") and !e.callbacks.contains("measure") and (e.callbacks.contains("advance") or e.callbacks.contains("update"))) {
        try e.emit("}};\n", .{});
        return allocator.dupe(u8, e.out.items);
    }
    try e.emit("fn record(s:*S) E!?__vector.gpu.Draw {{ s.canvas=.{{.width=s.canvas.width,.height=s.canvas.height}}; try draw(s); return s.finishGpu(); }}\n", .{});
    try e.emit("fn draw(s:*S) E!void {{s.drawing=true;defer s.drawing=false;s.begin();_ = try f{d}(s,&.{{s.state,.renderer}});}}\n}};\n", .{try e.callback("draw", error.MissingDraw)});
    return allocator.dupe(u8, e.out.items);
}

test "reject malformed modules at build time" {
    try std.testing.expectError(error.Invalid, compile(std.testing.allocator, &.{ 0, 6, 3, 1, 4, 'x' }, 0, false));
    try std.testing.expectError(error.Invalid, compile(std.testing.allocator, &.{ 0, 7, 3, 1, 4, 'x' }, 0, false));
    try std.testing.expectError(error.Unsupported, compile(std.testing.allocator, &.{ 0, 8, 3 }, 0, false));
    try std.testing.expectError(error.Invalid, Instruction.read(&.{ 15, 0, 0, 0 }, 0));
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.Invalid, blocks(arena.allocator(), &.{ 24, 0, 255, 255 }));
    try std.testing.expectError(error.Invalid, blocks(arena.allocator(), &.{ 23, 0, 1, 0, 15, 0, 0, 0, 0, 0, 0, 0 }));
}

test "emit native branches and arithmetic and reject dynamic calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var functions = [_]Proto{.{
        .slots = 2,
        .code = &.{
            25, 0, 1, 0, // if the argument is truthy, skip the default
            4,  0, 7, 0,
            4,  1, 1, 0,
            33, 0, 0, 1,
            37, 0, 0, 1,
            22, 0, 2, 0,
        },
        .constants = &.{},
        .captures = &.{},
    }};
    var list_1 = std.ArrayList(Proto).empty;
    try list_1.appendSlice(arena.allocator(), &functions);
    var e = Emitter{ .alloc = arena.allocator(), .functions = list_1, .entry = 1 };
    try e.function(0);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "break :L2") != null);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "try v[0].add(v[1])") != null);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "try v[0].modulo(v[1])") != null);
    var diag = Diagnostic{};
    e.diagnostic = &diag;
    e.functions.items[0].code = &.{ 21, 0, 1, 2, 22, 0, 2, 0 };
    try std.testing.expectError(error.Unsupported, e.function(0));
    try std.testing.expectEqualStrings("CALL f0 pc0", diag.symbol());
    diag = .{};
    e.functions.items[0].code = &.{ 255, 0, 0, 0 };
    try std.testing.expectError(error.Unsupported, e.function(0));
    try std.testing.expectEqualStrings("OP_255 f0 pc0", diag.symbol());
    diag = .{};
    var k = [_]Value{.{ .builtin = "unknown.api" }};
    e.functions.items[0].constants = &k;
    e.functions.items[0].code = &.{ 12, 0, 0, 0, 0, 0, 0, 0, 21, 0, 1, 2, 22, 0, 2, 0 };
    try std.testing.expectError(error.UnknownBuiltin, e.function(0));
    try std.testing.expectEqualStrings("unknown.api", diag.symbol());
    k[0] = .{ .builtin = "Path.new" };
    try e.function(0);
    try std.testing.expect(!diag.uses_gpu and !diag.draws_paths);
    k[0] = .{ .builtin = "draw" };
    try e.function(0);
    try std.testing.expect(diag.calls_draw and !diag.draws_paths and !diag.uses_gpu);
    diag = .{};
    k[0] = .{ .builtin = "drawPath" };
    try e.function(0);
    try std.testing.expect(diag.draws_paths and !diag.uses_gpu);
    k[0] = .{ .builtin = "gpuCanvas" };
    try e.function(0);
    try std.testing.expect(diag.uses_gpu);
}

test "single-assignment globals become direct calls and factory callbacks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var constants = [_]Value{ .{ .function = 0 }, .{ .string = "updateUniforms" }, .{ .function = 1 }, .{ .string = "update" }, .{ .function = 2 } };
    const empty = Proto{ .slots = 2, .code = &.{ 22, 0, 1, 0 }, .constants = &constants, .captures = &.{} };
    var f = [_]Proto{ empty, empty, empty, empty };
    f[1].code = &.{
        7,  1, 0, 112, 1,  0, 0, 0, // helper, with a nonzero predicted slot
        21, 1, 1, 1,   22, 0, 1, 0,
    };
    f[2].code = &.{
        53, 0, 0, 0,   0, 0, 0, 0,
        7,  1, 0, 198, 3, 0, 0, 0,
        16, 1, 0, 198, 3, 0, 0, 0,
        22, 0, 2, 0,
    };
    f[3].code = &.{
        64, 0, 0, 0, 8,  0, 0, 112, 1, 0, 0, 0,
        64, 0, 2, 0, 8,  0, 0, 198, 3, 0, 0, 0,
        64, 0, 4, 0, 22, 0, 2, 0,
    };
    var list_3 = std.ArrayList(Proto).empty;
    try list_3.appendSlice(arena.allocator(), &f);
    var e = Emitter{ .alloc = arena.allocator(), .functions = list_3, .entry = 3 };
    try e.function(3);
    try e.function(1);
    try e.function(2);
    try std.testing.expectEqual(@as(usize, 1), e.callbacks.get("update").?);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "try f0(s,v[2..2])") != null);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "update") == null);
    e.functions.items[3].code = &.{ 7, 0, 0, 0, 1, 0, 0, 0, 8, 0, 0, 0, 1, 0, 0, 0 };
    try std.testing.expectError(error.MutableGlobal, e.function(3));
    e.functions.items[1].code = e.functions.items[3].code;
    try std.testing.expectError(error.MutableGlobal, e.function(1));
    e.functions.items[1].code = &.{ 7, 0, 0, 0, 1, 0, 0, 0 };
    constants[1] = .{ .string = "unbound" };
    try std.testing.expectError(error.UnknownGlobal, e.function(1));
    e.functions.items[1].code = &.{ 7, 0, 0, 0 };
    try std.testing.expectError(error.Invalid, e.function(1));
}

test "three-component import resolves Data constructors only and validates all indices" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const bytes = [_]u8{
        1,   0,  0,   0, 0, 0, 3,
        12,  0,  3,   0, 2, 4, 0,
        192, 21, 0,   1, 2, 4, 3,
        1,   3,  2,   3, 3, 4, 2,
        4,   0,  192, 0, 0, 0, 0,
        0,
    };
    var reader = Reader{ .bytes = &bytes };
    var functions = [_]Proto{try reader.proto(arena.allocator(), &.{ "Data", "ProbeChipVM", "new" })};
    var diag = Diagnostic{};
    var list_1 = std.ArrayList(Proto).empty;
    try list_1.appendSlice(arena.allocator(), &functions);
    var e = Emitter{ .alloc = arena.allocator(), .functions = list_1, .entry = 1, .diagnostic = &diag };
    try e.function(0);
    try std.testing.expect(e.uses_data);
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "try s.construct(\"ProbeChipVM\")") != null);
    reader = .{ .bytes = &bytes };
    e.functions.items[0] = try reader.proto(arena.allocator(), &.{ "Other", "ProbeChipVM", "new" });
    try std.testing.expectError(error.UnknownBuiltin, e.function(0));
    try std.testing.expectEqualStrings("Other.ProbeChipVM.new", diag.symbol());
    var bad = bytes;
    bad[27] = 3; // final index points outside the preceding constant pool
    reader.bytes = &bad;
    try std.testing.expectError(error.Invalid, reader.proto(arena.allocator(), &.{ "Data", "ProbeChipVM", "new" }));
}

test "line intervals and debug locals consume exact bounds, with or without the other section" {
    const header = [_]u8{ 1, 1 };
    const lines = [_]u8{ 1, 1, 0, 1, 0, 2, 0, 0, 0, 3, 0, 0, 0 };
    const locals = [_]u8{ 1, 1, 1, 0, 3, 0, 1, 2 };
    const both = header ++ lines ++ locals;
    for ([_]Str{ &both, &(header ++ lines ++ [_]u8{0}), &(header ++ [_]u8{0} ++ locals) }) |data| {
        var reader = Reader{ .bytes = data };
        try reader.debugInfo(3, 1, 1, 2);
        try std.testing.expectEqual(@as(usize, 0), reader.bytes.len);
        for (0..data.len) |end| {
            reader.bytes = data[0..end];
            try std.testing.expectError(error.Invalid, reader.debugInfo(3, 1, 1, 2));
        }
    }
    var reader = Reader{ .bytes = &both };
    try std.testing.expectError(error.Invalid, reader.debugInfo(3, 1, 0, 2));
    reader.bytes = &.{ 0, 0, 1, 255 };
    try std.testing.expectError(error.Invalid, reader.debugInfo(3, 1, 0, 2));
}

test "NEWCLOSURE resolves local child indices and captures values for a direct call" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var captures: [1]Value = undefined;
    var constants = [_]Value{.{ .builtin = "math.abs" }};
    const empty = Proto{ .slots = 2, .code = &.{}, .constants = &.{}, .captures = &.{} };
    var f = [_]Proto{ empty, empty, empty };
    f[1].captures = &captures;
    f[1].constants = &constants;
    f[1].code = &.{
        12, 0, 0, 0, 0, 0, 0, 0, // math.abs
        9, 1, 0, 0, // captured argument
        21, 0, 2, 0, // open call
        22, 0, 0, 0, // forward the result
    };
    f[2].children = &.{1};
    f[2].code = &.{
        19, 1, 0, 0, // child index 0 refers to prototype 1
        70, 0, 0, 0, // capture this invocation's first argument
        21, 1, 1, 2,
        22, 1, 2, 0,
    };
    var list_3 = std.ArrayList(Proto).empty;
    try list_3.appendSlice(arena.allocator(), &f);
    var e = Emitter{ .alloc = arena.allocator(), .functions = list_3, .entry = 3 };
    try e.function(2);
    try e.function(1);
    for ([_]Str{ "s.captures[0]=v[0];", "try f1(s,v[2..2]);", "v[1]=s.captures[0];", "return v[0];" }) |snippet|
        try std.testing.expect(std.mem.indexOf(u8, e.out.items, snippet) != null);

    e.functions.items[2].children = &.{};
    try std.testing.expectError(error.Invalid, e.function(2));
    e.functions.items[2].children = &.{1};
    e.functions.items[1].bound = false;
    e.functions.items[2].code = &.{ 19, 1, 0, 0, 70, 1, 0, 0 }; // by-reference capture
    try std.testing.expectError(error.Unsupported, e.function(2));
    e.functions.items[1].code = &.{ 22, 0, 0, 0 }; // no open call
    try std.testing.expectError(error.Unsupported, e.function(1));
}

test "factory initializes late fields after callbacks without replacing the callback or state" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var k = [_]Value{ .{ .string = "draw" }, .{ .builtin = "late" }, .{ .string = "lis" } };
    var code = [_]u8{
        53, 0, 0, 0, 0, 0, 0, 0, // new state
        7,  1, 0, 0, 0, 0, 0, 0,
        16, 1, 0, 0, 0, 0, 0, 0, // state.draw = draw
        12, 1, 1, 0, 0, 0, 0, 0,
        21, 1, 1, 2, // late()
        16, 1, 0, 0, 2, 0, 0, 0, // state.lis = late()
        22, 0, 2, 0,
    };
    var f = [_]Proto{.{ .slots = 2, .code = &code, .constants = &k, .captures = &.{} }};
    var list_f = std.ArrayList(Proto).empty;
    try list_f.appendSlice(arena.allocator(), &f);
    var e = Emitter{ .alloc = arena.allocator(), .functions = list_f, .entry = 1, .factory = 0 };
    try e.globals.put(e.alloc, "draw", 0);
    try e.function(0);
    try std.testing.expect(e.callbacks.contains("draw"));
    try std.testing.expect(std.mem.indexOf(u8, e.out.items, "try s.set(v[0],\"lis\",v[1])") != null);
    e.callbacks.clearRetainingCapacity();
    code[40] = 0;
    try std.testing.expectError(error.Unsupported, e.function(0));
    e.callbacks.clearRetainingCapacity();
    code[40] = 2;
    code[25] = 0;
    try std.testing.expectError(error.Unsupported, e.function(0));
}
