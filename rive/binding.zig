// The compiler owns the immutable plan. Mutable values, pending writes and
// interpolation histories are ordinary scene fields, never shared pointers.
const std = @import("std");
pub const Kind = enum { number, boolean, color, trigger, string, index };
pub const Value = struct {
    kind: Kind = .number,
    n: f64 = 0,
    buf: [80]u8 = undefined,
    len: u8 = 0,
    pub fn number(n: f64) Value {
        return .{ .n = @as(f32, @floatCast(n)) };
    }
    pub fn boolean(b: bool) Value {
        return .{ .kind = .boolean, .n = if (b) 1 else 0 };
    }
    pub fn color(c: u32) Value {
        return .{ .kind = .color, .n = @floatFromInt(c) };
    }
    pub fn string(s: []const u8) ?Value {
        var v = Value{ .kind = .string };
        if (s.len > v.buf.len) return null;
        @memcpy(v.buf[0..s.len], s);
        v.len = @intCast(s.len);
        return v;
    }
    pub fn text(v: *const Value) []const u8 {
        return v.buf[0..v.len];
    }
    fn eql(x: *const Value, y: *const Value) bool {
        return x.kind == y.kind and x.n == y.n and std.mem.eql(u8, x.text(), y.text());
    }
    fn trim(self: *Value) void {
        if (std.mem.indexOfScalar(u8, self.text(), '.') == null) return;
        while (self.len > 0 and self.buf[self.len - 1] == '0') self.len -= 1;
        if (self.len > 0 and self.buf[self.len - 1] == '.') self.len -= 1;
    }
};
pub const Source = struct { path: []const u8, vm: u32 = 0, property: u32 = 0, initial: Value, slot: ?usize = null };
pub const Edge = struct {
    source: usize,
    object: usize,
    key: u16,
    scope: usize = 0,
    flags: u8 = 0,
    action: bool = false,
    first: usize = 0,
    count: usize = 0,
    initial: Value = .{},
    pub fn forward(e: Edge) bool {
        return e.flags & 1 == 0 or e.flags & 2 != 0;
    }
    pub fn reverse(e: Edge) bool {
        return e.flags & 3 != 0;
    }
};
pub const Op = struct { id: u16, flag: u32 = 0, args: [4]f32 = @splat(0), anim: usize = 0 };
pub const Plan = struct { sources: []const Source = &.{}, edges: []const Edge = &.{}, ops: []const Op = &.{}, animations: usize = 0 };
const Segment = struct {
    from: f64 = 0,
    to: f64 = 0,
    color: bool = false,
    t: f32 = 0,
    fn sample(self: Segment, duration: f32) f64 {
        const f = if (duration <= 0) @as(f32, 1) else @min(1, self.t / duration);
        if (self.color) {
            const a: u32 = @intFromFloat(self.from);
            const b: u32 = @intFromFloat(self.to);
            var packedColor: u32 = 0;
            for ([_]u5{ 0, 8, 16, 24 }) |shift| {
                const low: f32 = @floatFromInt((a >> shift) & 255);
                const high: f32 = @floatFromInt((b >> shift) & 255);
                packedColor |= @as(u32, @intFromFloat(@round(low * (1 - f) + high * f))) << shift;
            }
            return @floatFromInt(packedColor);
        }
        const a: f32 = @floatCast(self.from);
        const b: f32 = @floatCast(self.to);
        return b * f + a * (1 - f);
    }
};
pub const Motion = struct {
    a: Segment = .{},
    b: Segment = .{},
    smooth: bool = false,
    current: f64 = 0,
    seeded: bool = false,
    fn currentSegment(m: *Motion) *Segment {
        return if (m.smooth) &m.b else &m.a;
    }
    // Rive advances the old segment before observing this frame's input.
    // On a retarget the new segment's origin follows the old trajectory.
    fn update(m: *Motion, input: f64, dt: f32, duration: f32, first: bool, color: bool) f64 {
        if (!m.seeded or first or duration <= 0) {
            m.* = .{ .seeded = true, .current = input, .a = .{ .from = input, .to = input, .color = color } };
            return input;
        }
        var seg = m.currentSegment();
        if (dt > 0 and m.current != seg.to) {
            if (m.smooth) {
                m.b.from = m.a.sample(duration);
                if (m.a.t >= duration) {
                    m.a = m.b;
                    m.smooth = false;
                    seg = &m.a;
                } else m.a.t += dt;
            }
            seg.t += dt;
            m.current = seg.sample(duration);
        }
        if (input != seg.to) {
            if (seg.t != 0 and m.current != seg.to) {
                if (m.smooth) m.a = m.b;
                m.smooth = true;
            } else m.smooth = false;
            m.currentSegment().* = .{ .from = m.current, .to = input, .color = color };
        }
        return m.current;
    }
};
fn decimal(n: f32, places: u32, flags: u32) ?Value {
    var v = Value{ .kind = .string };
    const precision = if (flags & 1 != 0) places else 6;
    if (precision > 24 or !std.math.isFinite(n)) return null;
    // snprintf uses the same fixed-precision and ties-to-even rules as Rive.
    const C = struct {
        extern "c" fn snprintf([*]u8, usize, [*:0]const u8, ...) c_int;
    };
    const len = C.snprintf(&v.buf, v.buf.len, "%.*f", @as(c_int, @intCast(precision)), @as(f64, n));
    if (len < 0 or len >= v.buf.len) return null;
    v.len = @intCast(len);
    if (flags & 2 != 0) v.trim();
    if (flags & 4 != 0) {
        var pos = std.mem.indexOfScalar(u8, v.text(), '.') orelse v.len;
        const start: usize = if (v.buf[0] == '-') 1 else 0;
        while (pos > start + 3) {
            pos -= 3;
            if (v.len == v.buf.len) return null;
            std.mem.copyBackwards(u8, v.buf[pos + 1 .. v.len + 1], v.buf[pos..v.len]);
            v.buf[pos] = ',';
            v.len += 1;
        }
    }
    return v;
}
fn arithmetic(x: f32, y: f32, op: u32, rev: bool) ?f32 {
    return switch (op) {
        0 => if (rev) x - y else x + y,
        1 => if (rev) x + y else x - y,
        2 => if (rev) x / y else x * y,
        3 => if (rev) x * y else x / y,
        4 => if (rev) x else if (y == 0) null else @mod(x, y),
        5 => if (rev) x * x else @sqrt(x),
        6 => std.math.pow(f32, x, if (rev) 1 / y else y),
        7 => if (rev) @log(x) else @exp(x),
        8 => if (rev) @exp(x) else @log(x),
        9 => if (rev) std.math.acos(x) else @cos(x),
        10 => if (rev) std.math.asin(x) else @sin(x),
        11 => if (rev) std.math.atan(x) else @tan(x),
        12 => if (rev) @cos(x) else std.math.acos(x),
        13 => if (rev) @sin(x) else std.math.asin(x),
        14 => if (rev) @tan(x) else std.math.atan(x),
        16 => if (rev) x else @round(x),
        17 => if (rev) x else @floor(x),
        18 => if (rev) x else @ceil(x),
        else => null,
    };
}
fn convert(op: Op, input: Value, reverse: bool, motions: []Motion, dt: f32, first: bool) ?Value {
    const x: f32 = @floatCast(input.n);
    const y = op.args[0];
    switch (op.id) {
        489 => {
            const mul = std.math.pow(f32, 10, y);
            return Value.number(@round(x * mul) / mul);
        },
        490 => {
            if (input.kind == .string) return input;
            if (input.kind == .boolean) return Value.string(if (x == 0) "0" else "1");
            if (input.kind == .trigger) return decimal(x, 0, 1);
            if (input.kind != .number) return null;
            return decimal(x, @intFromFloat(y), op.flag);
        },
        531 => {
            if (input.kind != .string) return null;
            var v = input;
            v.trim();
            return v;
        },
        535 => return Value.boolean(input.kind == .boolean and x == 0),
        504 => return .{ .kind = .trigger, .n = if (input.kind == .trigger or input.kind == .index) input.n + 1 else 0 },
        617 => return Value.number(if (input.kind == .string) std.fmt.parseFloat(f32, input.text()) catch 0 else x),
        500, 514, 515 => return Value.number(arithmetic(x, y, op.flag, reverse) orelse return null),
        519 => {
            const a = op.args;
            const i: usize = if (reverse) 2 else 0;
            const j = 2 - i;
            if (a[j] == a[j + 1]) return Value.number(a[j]);
            const span = a[i + 1] - a[i];
            if (span == 0) return null;
            var z = x;
            if (op.flag & 1 != 0) z = @max(z, a[i]);
            if (op.flag & 2 != 0) z = @min(z, a[i + 1]);
            if (op.flag & 4 != 0) z = @abs(@mod(z, span) + a[i]);
            var f = (z - a[i]) / span;
            if (op.flag & 8 != 0) f = 1 - f;
            if (op.flag & 16 != 0) f = if (f <= 0) 0 else 1;
            return Value.number(f * a[j + 1] + (1 - f) * a[j]);
        },
        534 => {
            if (input.kind != .number and input.kind != .color) return null;
            return .{ .kind = input.kind, .n = motions[op.anim].update(input.n, dt, y, first, input.kind == .color) };
        },
        else => return null,
    }
}
pub const Cell = struct { value: Value, version: u64 = 0, sent: u64 = 0, incoming: ?f64 = null };
pub const Target = struct { value: Value, seen: u64 = 0, dirty: bool = false, done: bool = false };
pub const Clock = struct { active: bool = false, frames: u8 = 0, writes: usize = 0 };
pub fn Storage(comptime ns: usize, comptime ne: usize, comptime na: usize) type {
    return struct {
        sources: [ns]Cell = undefined,
        targets: [ne]Target = undefined,
        motions: [na]Motion = undefined,
        clock: Clock = .{},
        pub fn open(self: *@This(), plan: Plan) Graph {
            const g = Graph{ .plan = plan, .sources = &self.sources, .targets = &self.targets, .motions = &self.motions, .clock = &self.clock };
            if (!self.clock.active) g.reset();
            return g;
        }
    };
}
pub const Graph = struct {
    plan: Plan,
    sources: []Cell,
    targets: []Target,
    motions: []Motion,
    clock: *Clock,
    pub fn reset(g: Graph) void {
        g.clock.* = .{ .active = true };
        @memset(g.motions, .{});
        for (g.plan.sources, g.sources) |s, *c| c.* = .{ .value = s.initial };
        for (g.plan.edges, g.targets) |e, *t| t.* = .{ .value = e.initial, .dirty = e.reverse() and !e.action and e.initial.kind != .trigger };
    }
    pub fn find(g: Graph, path: []const u8) ?usize {
        for (g.plan.sources, 0..) |s, i| if (std.mem.eql(u8, s.path, path)) return i;
        return null;
    }
    pub fn edge(g: Graph, scope: usize, object: usize, key: u16) ?usize {
        for (g.plan.edges, 0..) |e, i| if (e.scope == scope and e.object == object and e.key == key) return i;
        return null;
    }
    fn write(g: Graph, i: usize, v: Value) bool {
        const s = &g.sources[i];
        if (v.kind != s.value.kind or !std.math.isFinite(v.n)) return false;
        if (!s.value.eql(&v)) {
            s.value = v;
            s.version +%= 1;
            g.clock.writes += 1;
        }
        return true;
    }
    pub fn set(g: Graph, path: []const u8, v: Value) bool {
        return g.write(g.find(path) orelse return false, v);
    }
    pub fn fire(g: Graph, path: []const u8) bool {
        const i = g.find(path) orelse return false;
        return g.write(i, .{ .kind = .trigger, .n = g.sources[i].value.n + 1 });
    }
    pub fn edit(g: Graph, i: usize, v: Value) bool {
        if (i >= g.targets.len or !g.plan.edges[i].reverse()) return false;
        const t = &g.targets[i];
        if (v.kind != t.value.kind or !std.math.isFinite(v.n)) return false;
        if (!t.value.eql(&v)) {
            t.value = v;
            t.dirty = true;
        }
        return true;
    }
    fn chain(g: Graph, e: Edge, value: Value, back: bool, dt: f32) ?Value {
        const rev = back != (e.flags & 1 != 0);
        var v = value;
        for (0..e.count) |k| {
            const op = g.plan.ops[e.first + if (rev) e.count - 1 - k else k];
            v = convert(op, v, rev, g.motions, dt, g.clock.frames < 2) orelse return null;
            if (!std.math.isFinite(v.n)) return null;
        }
        return v;
    }
    fn push(g: Graph, e: Edge, t: *Target) void {
        const v = if (e.initial.kind == .trigger) blk: {
            break :blk Value{ .kind = .trigger, .n = g.sources[e.source].value.n + 1 };
        } else g.chain(e, t.value, true, 0) orelse return;
        if (g.write(e.source, v)) t.seen = g.sources[e.source].version;
    }
    // A ListenerViewModelChange owns separate to-target and to-source
    // binds on a bindable property. Only an invocation requests a write.
    pub fn invoke(g: Graph, scope: usize, object: usize) bool {
        var dest: ?usize = null;
        var value: ?Value = null;
        for (g.plan.edges, 0..) |e, i| {
            if (e.scope != scope or e.object != object or !e.action) continue;
            if (e.reverse()) dest = i;
            if (e.forward()) value = g.chain(e, g.sources[e.source].value, false, 0);
        }
        const i = dest orelse return false;
        const e = g.plan.edges[i];
        const t = &g.targets[i];
        if (value) |v| t.value = v;
        g.push(e, t);
        return true;
    }
    pub fn advance(g: Graph, dt: f32) void {
        if (dt > 0) g.clock.frames = @min(2, g.clock.frames + 1);
        for (g.sources, 0..) |*s, i| {
            if (s.incoming) |n| {
                _ = g.write(i, .{ .kind = s.value.kind, .n = n });
                s.incoming = null;
            }
        }
        // Capture dirty work before applying either direction. A target written
        // by a forward pass is never marked as an independent edit.
        for (g.plan.edges, g.targets) |e, *t| {
            if (t.done and e.flags & 4 != 0) continue;
            const changed = !t.done or t.seen != g.sources[e.source].version;
            if (t.dirty and !(e.forward() and changed and e.flags & 8 != 0)) g.push(e, t);
        }
        for (g.plan.edges, g.targets) |e, *t| {
            if (t.done and e.flags & 4 != 0) continue;
            const s = &g.sources[e.source];
            var animated = false;
            for (g.plan.ops[e.first..][0..e.count]) |op| if (op.id == 534) {
                animated = true;
            };
            if (e.forward() and (!t.done or t.seen != s.version or animated)) {
                if (e.initial.kind == .trigger) {
                    if (t.done and t.seen != s.version) t.value.n += 1;
                } else if (g.chain(e, s.value, false, dt)) |v| {
                    if (v.kind == e.initial.kind) t.value = v;
                }
                t.seen = s.version;
            }
            t.dirty = false;
            t.done = true;
        }
    }
    // Initial values on an attached relative to-source binding are writes
    // to the host. No foreign object indices survive an artboard swap.
    pub fn attach(g: Graph, incoming: Plan) usize {
        var count: usize = 0;
        for (incoming.edges) |e| {
            if (!e.reverse() or e.flags & 16 == 0 or e.count != 0) continue;
            const id = g.find(incoming.sources[e.source].path) orelse continue;
            if (e.initial.kind != g.sources[id].value.kind or e.initial.kind == .string or e.initial.kind == .trigger) continue;
            g.sources[id].incoming = e.initial.n;
            count += 1;
        }
        return count;
    }
    pub fn scheduled(g: Graph, assignment: []const u8) bool {
        const sep = std.mem.lastIndexOfScalar(u8, assignment, ':') orelse return g.fire(assignment);
        const path = assignment[0..sep];
        const raw = assignment[sep + 1 ..];
        const i = g.find(path) orelse return false;
        const v: Value = switch (g.sources[i].value.kind) {
            .boolean => if (std.mem.eql(u8, raw, "true")) Value.boolean(true) else if (std.mem.eql(u8, raw, "false")) Value.boolean(false) else return false,
            .number => Value.number(std.fmt.parseFloat(f64, raw) catch return false),
            .color => Value.color(std.fmt.parseInt(u32, raw, 0) catch return false),
            .string => Value.string(raw) orelse return false,
            .index => .{ .kind = .index, .n = @floatFromInt(std.fmt.parseInt(u32, raw, 10) catch return false) },
            .trigger => return false,
        };
        return g.write(i, v);
    }
    pub fn sync(g: Graph, vm: []f64, pending: []u8) void {
        for (g.plan.sources, g.sources) |desc, *s| {
            const slot = desc.slot orelse continue;
            if (s.value.kind == .trigger) {
                if (s.version != s.sent) pending[slot] = 1;
            } else vm[slot] = s.value.n;
            s.sent = s.version;
        }
    }
    pub fn collect(g: Graph, vm: []const f64) void {
        for (g.plan.sources, 0..) |desc, i| {
            const slot = desc.slot orelse continue;
            if (desc.initial.kind == .trigger) continue;
            var v = g.sources[i].value;
            v.n = vm[slot];
            _ = g.write(i, v);
        }
    }
};

// Outlines stay in the compiled scene. Only the selected glyphs and
// accumulated advances change when a converter produces a new number.
pub const digits = "0123456789-.,+";
pub const Glyph = struct {
    verbs: []const u8 = &.{},
    coords: []const f32 = &.{},
    steps: [digits.len + 1]f32 = @splat(0),
};
pub const Face = struct { glyphs: [digits.len]Glyph, height: f32 };
pub const Run = struct {
    face: *const Face,
    bytes: []const u8,
    x: f64,
    pub fn glyph(run: Run, i: usize) ?*const Glyph {
        return &run.face.glyphs[std.mem.indexOfScalar(u8, digits, run.bytes[i]) orelse return null];
    }
    pub fn step(run: Run, g: *const Glyph, i: usize) f32 {
        const next = if (i + 1 == run.bytes.len) digits.len else std.mem.indexOfScalar(u8, digits, run.bytes[i + 1]) orelse digits.len;
        return g.steps[next];
    }
    pub fn width(run: Run) f32 {
        var total: f32 = 0;
        for (run.bytes, 0..) |_, i| if (run.glyph(i)) |gl| {
            total += run.step(gl, i);
        };
        return total;
    }
};

test "fixed precision, trim, thousands separators and nearest-even ties" {
    const flags = [_]u32{ 0, 1, 3, 7 };
    const expected = [_][4][]const u8{
        .{ "-1234.500000", "-1234", "-1234.5", "-1,234.5" },
        .{ "2.500000", "2", "2.5", "2.5" },
        .{ "1.125000", "1", "1.12", "1.12" },
    };
    for ([_]f32{ -1234.5, 2.5, 1.125 }, expected) |x, row| {
        for (flags, row) |flag, want| {
            const actual = decimal(x, if (flag == 1) 0 else 2, flag).?;
            try std.testing.expectEqualStrings(want, actual.text());
        }
    }
    try std.testing.expect(decimal(1, 25, 1) == null);
    try std.testing.expect(Value.string("x" ** 81) == null);
}

test "reverse chains run backwards, dirty priority, once and no echo" {
    var st = Storage(1, 3, 0){};
    const g = st.open(.{
        .sources = &.{.{ .path = "parent/x", .initial = Value.number(3) }},
        .edges = &.{
            .{ .object = 2, .key = 13, .source = 0, .scope = 8, .flags = 10, .count = 2 },
            .{ .object = 2, .key = 13, .source = 0, .scope = 9 },
            .{ .object = 3, .key = 13, .source = 0, .flags = 4 },
        },
        .ops = &.{ .{ .id = 500, .args = .{ 2, 0, 0, 0 } }, .{ .id = 500, .flag = 2, .args = .{ 3, 0, 0, 0 } } },
    });
    const i = g.edge(8, 2, 13).?;
    g.advance(0);
    try std.testing.expectEqual(15, g.targets[i].value.n);
    try std.testing.expect(g.edit(i, Value.number(27)));
    g.advance(0);
    try std.testing.expectEqual(7, g.sources[0].value.n);
    try std.testing.expectEqual(7, g.targets[g.edge(9, 2, 13).?].value.n);
    try std.testing.expect(g.edit(i, Value.number(30)));
    try std.testing.expect(g.scheduled("parent/x:9"));
    g.advance(0);
    try std.testing.expectEqual(33, g.targets[i].value.n);
    try std.testing.expectEqual(3, g.targets[2].value.n);
    for (0..8) |_| g.advance(0.1);
    try std.testing.expectEqual(2, g.clock.writes);
    try std.testing.expect(!g.set("parent/x", Value.boolean(true)));
    try std.testing.expect(!g.scheduled("parent/x:nan"));
    try std.testing.expect(!g.fire("absent"));
    try std.testing.expect(!g.edit(1, Value.number(2)));
}

test "trigger observation, first-frame reverse, coalescing and no feedback" {
    var st = Storage(1, 1, 0){};
    const g = st.open(.{
        .sources = &.{.{ .path = "fire", .initial = .{ .kind = .trigger, .n = 12 }, .slot = 0 }},
        .edges = &.{.{ .object = 7, .key = 870, .source = 0, .initial = .{ .kind = .trigger }, .flags = 2 }},
    });
    g.advance(0);
    try std.testing.expectEqual(0, g.targets[0].value.n);
    g.reset();
    try std.testing.expect(g.edit(0, .{ .kind = .trigger, .n = 1 }));
    g.advance(0);
    try std.testing.expectEqual(13, g.sources[0].value.n);
    try std.testing.expect(g.fire("fire") and g.fire("fire"));
    g.advance(0.016);
    try std.testing.expectEqual(2, g.targets[0].value.n);
    var pending = [_]u8{0};
    var vm = [_]f64{0};
    g.sync(&vm, &pending);
    try std.testing.expectEqual(1, pending[0]);
    pending[0] = 0;
    g.advance(0.016);
    g.sync(&vm, &pending);
    try std.testing.expectEqual(0, pending[0]);
    try std.testing.expectEqual(15, g.sources[0].value.n);
    for (0..2) |i| {
        const n: f64 = @floatFromInt(i);
        try std.testing.expectEqual(n + 1, convert(.{ .id = 504 }, .{ .kind = .trigger, .n = n }, false, &.{}, 0, true).?.n);
        try std.testing.expectEqual(1 - n, convert(.{ .id = 535 }, Value.boolean(i != 0), true, &.{}, 0, true).?.n);
    }
}
