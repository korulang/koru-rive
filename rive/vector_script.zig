//! Native scene storage and statically selected drawing operations.
const std = @import("std");
pub const gpu = @import("script_gpu.zig");
const Buffer = struct { data: []u8, usage: enum { uniform, vertex }, written: usize = 0 };
const Canvas = struct {
    width: u32 = 0,
    height: u32 = 0,
    clear: [4]f64 = @splat(0),
    phase: enum { idle, pass, drawn, finished, saved, transformed, image, done } = .idle,
    pipeline: ?*gpu.Pipeline = null,
    textured: bool = false,
    uniform: ?*Buffer = null,
    vertex: ?*Buffer = null,
    draw: ?gpu.Draw = null,
};
const Alloc = std.mem.Allocator;
pub const Err = error{ Invalid, Unsupported, Limit, OutOfMemory };
const Str = []const u8;
pub const Point = [2]f64;
const Transform = [6]f64;
const identity: Transform = .{ 1, 0, 0, 1, 0, 0 };
const Gradient = struct {
    start: Point = .{ 0, 0 },
    end: Point = .{ 0, 0 },
    radial: bool = false,
    stops: []const f64 = &.{},
};
pub const Command = union(enum) { move: Point, line: Point, cubic: [3]Point, close };

pub const PaintNode = struct {
    x: f64 = 0,
    y: f64 = 0,
    paint: Stroke = .{},
};

// The script owns its mutable Path. Each use of the effect owns a different
// input and a snapshot that remains valid after the next provider calls reset.
const EffectPath = struct {
    source: std.ArrayList(Command) = .empty,
    output: std.ArrayList(Command) = .empty,
    node: PaintNode = .{},
    valid: bool = false,
};

// The path and shape share a world transform. Keep the inverse and
// multiplication separate: an ULP in the local scale can select a different
// tangent when a script samples a contour exactly at a polygon vertex.
pub fn composePolygonSource(commands: []Command, translation: Point, seconds: f32, keys: anytype) void {
    var scale: f32 = @floatCast(keys[0].value);
    for (keys[1..], 0..) |next, i| {
        const start: f32 = @floatCast(keys[i].frame / 30);
        const end: f32 = @floatCast(next.frame / 30);
        if (seconds <= start) break;
        const value: f32 = @floatCast(next.value);
        if (seconds < end) {
            scale += (value - scale) * ((seconds - start) / (end - start));
            break;
        }
        scale = value;
    }

    const determinant = scale * scale;
    // invertOrIdentity leaves a singular matrix's path in world space.
    const reciprocal = if (determinant == 0) 0 else 1 / determinant;
    const inverse = if (determinant == 0) 1 else scale * reciprocal;
    const linear = inverse * scale;
    var offset: [2]f32 = undefined;
    for (translation, 0..) |value, axis| {
        const t: f32 = @floatCast(value);
        offset[axis] = inverse * t + (-scale * t) * reciprocal;
    }
    for (commands) |*cmd| switch (cmd.*) {
        .move, .line => |*pt| composePoint(pt, linear, offset),
        .cubic => |*points| for (points) |*pt| composePoint(pt, linear, offset),
        .close => {},
    };
}

fn composePoint(p: *Point, linear: f32, offset: [2]f32) void {
    for (p, 0..) |*v, axis| v.* = linear * @as(f32, @floatCast(v.*)) + offset[axis];
}

pub fn reverseContour(commands: []Command) void {
    if (commands.len < 2 or commands[0] != .move) return;
    const end = commands.len - @as(usize, @intFromBool(commands[commands.len - 1] == .close));
    var prev = commands[0].move;
    for (commands[1..end]) |*cmd| switch (cmd.*) {
        .line => |*pt| std.mem.swap(Point, &prev, pt),
        .cubic => |*c| {
            std.mem.swap(Point, &c[0], &c[1]);
            std.mem.swap(Point, &prev, &c[2]);
        },
        else => unreachable,
    };
    commands[0].move = prev;
    std.mem.reverse(Command, commands[1..end]);
}

fn mapPoint(m: Transform, p: Point) Point {
    return .{ m[0] * p[0] + m[2] * p[1] + m[4], m[1] * p[0] + m[3] * p[1] + m[5] };
}

// A Lua contour owns a snapshot, and shares a forward iterator with its
// siblings. Keep parameter intervals so sampling evaluates the actual curve.
const Vec = @Vector(2, f32);
fn vec(p: Point) Vec {
    return .{ @floatCast(p[0]), @floatCast(p[1]) };
}
fn scaleVec(v: Vec, s: f32) Vec {
    return v * @as(Vec, @splat(s));
}
fn magnitude(v: Vec) f32 {
    return @sqrt(@reduce(.Add, v * v));
}
fn normalized(v: Vec) Vec {
    const len = magnitude(v);
    return if (len > 0) v / @as(Vec, @splat(len)) else @splat(0);
}
fn vectorValue(v: Vec) Value {
    return .{ .vector = .{ v[0], v[1] } };
}

const Curve = struct {
    p: Vec,
    end: Vec,
    controls: ?[2]Vec,
    fn count(self: Curve) usize {
        const c = self.controls orelse return 1;
        // Wang's cubic estimate, default contour tolerance 0.5.
        const u = self.p - scaleVec(c[0], 2) + c[1];
        const v = c[0] - scaleVec(c[1], 2) + self.end;
        const n = @sqrt(@sqrt(2.25 * @max(@reduce(.Add, u * u), @reduce(.Add, v * v))));
        return @intFromFloat(@min(100, @ceil(n)));
    }
    fn eval(self: Curve, t: f32) struct { pos: Vec, tan: Vec } {
        const q = self.controls orelse return .{ .pos = self.p + scaleVec(self.end - self.p, t), .tan = normalized(self.end - self.p) };
        if (t == 0) return .{ .pos = self.p, .tan = (if (@reduce(.Or, self.p != q[0])) q[0] else if (@reduce(.Or, self.p != q[1])) q[1] else self.end) - self.p };
        if (t == 1) return .{ .pos = self.end, .tan = self.end - (if (@reduce(.Or, self.end != q[1])) q[1] else if (@reduce(.Or, self.end != q[0])) q[0] else self.p) };
        const a = self.end + scaleVec(q[0] - q[1], 3) - self.p;
        const b = scaleVec(q[1] - scaleVec(q[0], 2) + self.p, 3);
        const c = scaleVec(q[0] - self.p, 3);
        return .{ .pos = scaleVec(scaleVec(scaleVec(a, t) + b, t) + c, t) + self.p, .tan = normalized(scaleVec(scaleVec(a, 3 * t) + scaleVec(b, 2), t) + c) };
    }
};
const Measure = struct {
    const Segment = struct { curve: Curve, command: usize, distance: f32, t0: f32, t1: f32 };
    const Range = struct { start: usize, end: usize, closed: bool };
    segments: std.ArrayList(Segment) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    cursor: usize = 0,
    retained: bool = false,
    fn next(self: *Measure) Value {
        if (self.cursor == self.ranges.items.len) return .nil;
        defer self.cursor += 1;
        return .{ .contour = .{ .owner = self, .range = self.ranges.items[self.cursor] } };
    }
    // Whole-path queries never consume the shared contours() iterator.
    fn length(self: *const Measure) f32 {
        var total: f32 = 0;
        for (self.ranges.items) |range| total += self.segments.items[range.end - 1].distance;
        return total;
    }
    fn sample(self: *Measure, distance: f64) [2]Value {
        var remaining: f32 = @floatCast(distance);
        for (self.ranges.items, 0..) |range, i| {
            const contour = Contour{ .owner = self, .range = range };
            // At an exact boundary Rive returns the preceding endpoint.
            if (remaining <= contour.length() or i + 1 == self.ranges.items.len) return contour.sample(remaining);
            remaining -= contour.length();
        }
        return @splat(vectorValue(@splat(0)));
    }
    fn build(self: *Measure, a: Alloc, commands: []const Command) Err!void {
        self.cursor = 0;
        self.segments.clearRetainingCapacity();
        self.ranges.clearRetainingCapacity();
        var first: Vec = @splat(0);
        var prev = first;
        var start: usize = 0;
        var distance: f32 = 0;
        var closed = false;
        for (commands, 0..) |cmd, index| {
            if (cmd == .move) {
                if (distance > 0) try self.ranges.append(a, .{ .start = start, .end = self.segments.items.len, .closed = closed });
                start = self.segments.items.len;
                distance = 0;
                closed = false;
                first = vec(cmd.move);
                prev = first;
                continue;
            }
            const end = switch (cmd) {
                .move => unreachable,
                .line => |pt| vec(pt),
                .cubic => |c| vec(c[2]),
                .close => first,
            };
            if (cmd == .close) closed = true;
            const curve = Curve{ .p = prev, .end = end, .controls = if (cmd == .cubic) .{ vec(cmd.cubic[0]), vec(cmd.cubic[1]) } else null };
            const n = curve.count();
            var t: f32 = 0;
            for (0..n) |j| {
                const next_t = if (j + 1 == n) 1 else t + 1 / @as(f32, @floatFromInt(n));
                const p = curve.eval(next_t).pos;
                const d = distance + magnitude(p - prev);
                if (!std.math.isFinite(d)) return error.Invalid;
                if (d > distance) try self.segments.append(a, .{ .curve = curve, .command = index, .distance = d, .t0 = t, .t1 = next_t });
                distance = d;
                t = next_t;
                prev = p;
            }
            prev = end;
        }
        if (distance > 0) try self.ranges.append(a, .{ .start = start, .end = self.segments.items.len, .closed = closed });
    }
};
const Contour = struct {
    owner: *Measure,
    range: Measure.Range,
    fn length(self: Contour) f32 {
        return self.owner.segments.items[self.range.end - 1].distance;
    }
    const Location = struct { index: usize, t: f32 };
    fn locate(self: Contour, d: f64) Location {
        const segs = self.owner.segments.items[self.range.start..self.range.end];
        const distance: f32 = @floatCast(std.math.clamp(d, 0, self.length()));
        var lo: usize = 0;
        var hi = segs.len - 1;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (segs[mid].distance < distance) lo = mid + 1 else hi = mid;
        }
        const seg = segs[lo];
        const prev = if (lo == 0) 0 else segs[lo - 1].distance;
        const ratio = (distance - prev) / (seg.distance - prev);
        return .{ .index = self.range.start + lo, .t = seg.t0 + (seg.t1 - seg.t0) * ratio };
    }
    fn sample(self: Contour, d: f64) [2]Value {
        const loc = self.locate(d);
        const result = self.owner.segments.items[loc.index].curve.eval(loc.t);
        return .{ vectorValue(result.pos), vectorValue(result.tan) };
    }
    fn extract(self: Contour, a: Alloc, from: f64, to: f64, dest: *Path, move: bool) Err!void {
        const start: f32 = @floatCast(@max(0, from));
        const end: f32 = @floatCast(@min(self.length(), to));
        if (start >= end) return;
        const segs = self.owner.segments.items;
        var first = self.locate(start);
        const last = self.locate(end);
        // Match ContourMeasure::getSegment at nearly coincident endcaps.
        if (1 - first.t < 1.0 / 4096.0 and first.index < last.index) {
            first.index += 1;
            first.t = 0;
        }
        if (move) try dest.append(a, .{ .move = vectorValue(segs[first.index].curve.eval(first.t).pos).vector });
        // Measurement chords locate the cut points. Emit each original curve
        // just once, preserving its controls even across several chords.
        var i = first.index;
        while (i <= last.index) {
            const curve = segs[i].curve;
            const t0 = if (i == first.index) first.t else 0;
            const command = segs[i].command;
            while (i <= last.index and segs[i].command == command) i += 1;
            const t1 = if (i > last.index) last.t else 1;
            if (curve.controls) |q| {
                // The two inner controls of a restricted cubic are the
                // de Casteljau points at (t0,t0,t1) and (t0,t1,t1).
                const u = mix(mix(curve.p, q[0], t0), mix(q[0], q[1], t0), t1);
                const v = mix(mix(q[0], q[1], t0), mix(q[1], curve.end, t0), t1);
                try dest.append(a, .{ .cubic = .{ vectorValue(mix(u, v, t0)).vector, vectorValue(mix(u, v, t1)).vector, vectorValue(curve.eval(t1).pos).vector } });
            } else try dest.append(a, .{ .line = vectorValue(curve.eval(t1).pos).vector });
        }
    }
    fn mix(a: Vec, b: Vec, t: f32) Vec {
        if (t == 1) return b;
        return a + scaleVec(b - a, t);
    }
};

const Path = struct {
    retained: bool = false,
    commands: std.ArrayList(Command) = .empty,
    last_move: Point = .{ 0, 0 },
    current: ?Point = null,

    fn control(p: Point, q: Point) Point {
        return .{ (p[0] + 2 * q[0]) / 3, (p[1] + 2 * q[1]) / 3 };
    }

    fn append(p: *Path, a: Alloc, cmd: Command) Err!void {
        switch (cmd) {
            .move => |point| {
                p.last_move = point;
                p.current = point;
            },
            .close => {
                if (p.current == null) return;
                p.current = null;
            },
            .line, .cubic => {
                // RawPath resumes at the previous contour origin after close.
                if (p.current == null) try p.append(a, .{ .move = p.last_move });
                p.current = if (cmd == .line) cmd.line else cmd.cubic[2];
            },
        }
        try p.commands.append(a, cmd);
    }
};
const Cap = enum { butt, round, square };
const Join = enum { miter, round, bevel };
pub const Stroke = struct {
    commands: []const Command = &.{},
    transform: Transform = identity,
    stroke: bool = false,
    color: u32 = 0xff000000,
    thickness: f64 = 1,
    feather: f64 = 0,
    cap: Cap = .butt,
    join: Join = .miter,
    gradient: *const Gradient = &.{},

    fn property(p: *Stroke, key: Str, v: Value) Err!void {
        if (eq(key, "style")) {
            const style = try v.str();
            p.stroke = if (eq(style, "stroke")) true else if (eq(style, "fill")) false else return error.Unsupported;
        } else if (eq(key, "color")) {
            p.color = try v.uint();
        } else if (eq(key, "thickness")) {
            p.thickness = try v.n();
        } else if (eq(key, "feather")) {
            p.feather = try v.n();
        } else if (eq(key, "cap")) {
            p.cap = std.meta.stringToEnum(Cap, try v.str()) orelse return error.Unsupported;
        } else if (eq(key, "join")) {
            p.join = std.meta.stringToEnum(Join, try v.str()) orelse return error.Unsupported;
        } else if (eq(key, "gradient")) {
            p.gradient = if (v == .gradient) v.gradient else if (v == .nil) &.{} else return error.Invalid;
        } else return error.Unsupported;
    }

    fn fromTable(v: Value) Err!Stroke {
        var paint = Stroke{};
        var it = (try v.tab()).fields.iterator();
        while (it.next()) |entry| try paint.property(entry.key_ptr.*, entry.value_ptr.*);
        return paint;
    }
};
pub const Input = struct { name: Str, boolean: ?bool = null, value: f64 = 0, text: ?Str = null, artboard: ?Point = null, board: ?*const BackgroundBoard = null };

// Immutable templates for local artboards with a single solid background.
// A script may instantiate one in draw() every frame without retaining memory.
pub const BackgroundBoard = struct {
    id: usize,
    name: Str,
    size: Point,
    color: u32,

    pub fn channel(self: *const BackgroundBoard, comptime shift: u5) f64 {
        return @as(f64, @floatFromInt((self.color >> shift) & 255)) / 255;
    }
};

pub const Placement = struct { transform: Transform, ticks: f64, board: ?*const BackgroundBoard = null };

const Source = struct {
    entered: bool = false,
    board: ?*const BackgroundBoard = null,
    size: Point = .{ 0, 0 },
    frame_origin: bool = false,
    ticks: f64 = 0,
    phase: enum { idle, frame, saved, drawn, restored, ready } = .idle,
};

// The compiler checks each imported symbol. No name or callable value
// is passed at runtime, including on unoptimized builds.
pub const Builtin = enum {
    type,
    tostring,
    @"string.format",
    getString,
    @"Color.blue",
    @"Color.green",
    @"Color.red",
    @"Color.rgb",
    @"Color.rgba",
    @"GPUBindGroup.new",
    @"GPUBuffer.new",
    @"GPUPipeline.new",
    @"Gradient.linear",
    @"Gradient.radial",
    @"Mat2D.identity",
    @"Mat2D.withRotation",
    @"math.pow",
    add,
    @"Mat2D.withTranslation",
    close,
    lineTo,
    quadTo,
    ImageSampler,
    @"Mat2D.withScale",
    @"Paint.with",
    @"Path.new",
    measure,
    warp,
    @"Vector.xy",
    beginRenderPass,
    @"buffer.create",
    @"buffer.writef32",
    cubicTo,
    draw,
    drawImage,
    drawPath,
    finish,
    getBindGroupLayout,
    gpuCanvas,
    instance,
    advance,
    canvas,
    beginFrame,
    endFrame,
    view,
    late,
    @"GPUSampler.new",
    @"math.abs",
    @"math.clamp",
    @"math.cos",
    contours,
    positionAndTangent,
    extract,
    @"math.ceil",
    @"math.floor",
    @"math.max",
    @"math.min",
    @"math.sin",
    @"math.sqrt",
    moveTo,
    print,
    reset,
    resize,
    restore,
    save,
    setBindGroup,
    setPipeline,
    setVertexBuffer,
    shader,
    @"table.insert",
    transform,
    write,
    @"DataValue.number",
    @"DataValue.string",
    @"DataValue.boolean",
    @"DataValue.color",
    isNumber,
    isString,
    isBoolean,
    isColor,
    @"string.len",
    @"string.sub",
    @"string.byte",
    @"string.lower",
    @"string.upper",
    tonumber,
    @"Color.alpha",
};
fn eq(x: Str, y: Str) bool {
    return std.mem.eql(u8, x, y);
}
pub fn num(n: f64) Value {
    return .{ .number = n };
}
fn at(values: []const Value, i: usize) Err!Value {
    if (i >= values.len) return error.Invalid;
    return values[i];
}
const Table = struct {
    temporary: bool = false,
    fields: std.StringHashMapUnmanaged(Value) = .empty,
    array: std.ArrayList(Value) = .empty,

    fn put(t: *Table, a: Alloc, i: usize, v: Value) Err!void {
        if (i == 0 or i > 65536) return error.Limit;
        if (i > t.array.items.len) try t.array.appendNTimes(a, .nil, i - t.array.items.len);
        t.array.items[i - 1] = v;
    }
};
pub const Model = struct {
    name: Str,
    strings: []const Str,
    supported: bool = true,
};

pub const DataKind = enum { number, string, boolean, color };
// Scripted converter values are typed wrappers. Strings reference instance
// heap memory; numeric, boolean and color payloads share one slot.
pub const DataValue = struct {
    kind: DataKind,
    n: f64 = 0,
    s: Str = "",
    pub fn colorBits(dv: *const DataValue) u32 {
        return @intFromFloat(dv.n);
    }
};

// Luau number formatting is %.14g through libc, matching lua_number2str.
pub fn formatNumber(a: Alloc, x: f64) Err!Str {
    if (!std.math.isFinite(x)) return error.Invalid;
    const C = struct {
        extern "c" fn snprintf([*]u8, usize, [*:0]const u8, ...) c_int;
    };
    var buf: [64]u8 = undefined;
    const len = C.snprintf(&buf, buf.len, "%.14g", x);
    if (len < 0 or len >= buf.len) return error.Invalid;
    return try a.dupe(u8, buf[0..@intCast(len)]);
}

pub const Value = union(enum) {
    data: []const Model,
    schema: *const Model,
    constructor: *const Model,
    model: *Table,
    string_property: *Str,
    nil,
    boolean: bool,
    number: f64,
    string: Str,

    vector: Point,
    table: *Table,

    path: *Path,
    contour: Contour,
    measure: *Measure,
    path_data: *const std.ArrayList(Command),
    command: Command,
    node: *PaintNode,
    paint: *Stroke,
    matrix: Transform,
    translation: Point,
    scale: Point,
    gradient: *const Gradient,
    renderer,
    context,
    image,
    sampler,
    pass,
    layout,
    event: Point,
    shader: *const gpu.Shader,
    bytes: []u8,
    buffer: *Buffer,
    canvas: *Canvas,
    pipeline: *gpu.Pipeline,
    group: struct { buffer: *Buffer, textured: bool },
    board: *const BackgroundBoard,
    static_child: *const BackgroundBoard,
    artboard: Point,
    child: *Source,
    source_canvas,
    source_image,
    source_renderer,
    view,
    gpu_sampler,
    data_value: *DataValue,

    fn affine(v: Value) Err!Transform {
        return switch (v) {
            .matrix => v.matrix,
            .translation => |t| .{ 1, 0, 0, 1, t[0], t[1] },
            .scale => |t| .{ t[0], 0, 0, t[1], 0, 0 },
            else => error.Invalid,
        };
    }

    pub fn add(lhs: Value, rhs: Value) Err!Value {
        if (lhs == .vector and rhs == .vector) return vectorValue(vec(lhs.vector) + vec(rhs.vector));
        return num(try lhs.n() + try rhs.n());
    }
    pub fn modulo(lhs: Value, rhs: Value) Err!Value {
        const x = try lhs.n();
        const y = try rhs.n();
        if (y == 0) return error.Invalid;
        // Luau uses floor division, so the remainder has the divisor's sign.
        return num(if (y > 0) @mod(x, y) else -@mod(-x, -y));
    }
    pub fn multiply(lhs: Value, rhs: Value) Err!Value {
        if (lhs == .vector and rhs == .number) return vectorValue(scaleVec(vec(lhs.vector), @floatCast(try rhs.n())));
        if (lhs == .number) return num(try lhs.n() * try rhs.n());
        const m = try lhs.affine();
        if (rhs == .vector) return .{ .vector = mapPoint(m, rhs.vector) };
        const b = try rhs.affine();
        const t = mapPoint(m, .{ b[4], b[5] });
        return .{ .matrix = .{
            m[0] * b[0] + m[2] * b[1], m[1] * b[0] + m[3] * b[1],
            m[0] * b[2] + m[2] * b[3], m[1] * b[2] + m[3] * b[3],
            t[0],                      t[1],
        } };
    }

    pub fn n(v: Value) Err!f64 {
        if (v != .number or !std.math.isFinite(v.number)) return error.Invalid;
        return v.number;
    }
    pub fn uint(v: Value) Err!u32 {
        const x = try v.n();
        if (x < 0 or x > 4294967295) return error.Invalid;
        return @intFromFloat(x);
    }
    fn str(v: Value) Err!Str {
        if (v != .string) return error.Invalid;
        return v.string;
    }
    fn pt(v: Value) Err!Point {
        if (v != .vector or !std.math.isFinite(v.vector[0]) or !std.math.isFinite(v.vector[1])) return error.Invalid;
        return v.vector;
    }
    fn tab(v: Value) Err!*Table {
        if (v != .table) return error.Invalid;
        return v.table;
    }
    pub fn length(v: Value) Err!Value {
        if (v == .string) return num(@floatFromInt(v.string.len));
        if (v == .path_data) return num(@floatFromInt(v.path_data.items.len));
        if (v == .command) return num(switch (v.command) {
            .move, .line => 1,
            .cubic => 3,
            .close => 0,
        });
        const items = (try v.tab()).array.items;
        var len = items.len;
        while (len > 0 and items[len - 1] == .nil) len -= 1;
        return num(@floatFromInt(len));
    }
    pub fn truth(v: Value) bool {
        return v != .nil and (v != .boolean or v.boolean);
    }
    fn typeName(v: Value) Str {
        return switch (v) {
            .data, .schema, .table => "table",
            .constructor => "function",
            .nil => "nil",
            .string => "string",
            .boolean => "boolean",
            .number => "number",
            .vector => "vector",
            .bytes => "buffer",
            else => "userdata",
        };
    }
    fn sample(v: Value, distance: f64) Err![2]Value {
        return switch (v) {
            .measure => |m| m.sample(distance),
            .contour => |c| c.sample(distance),
            else => error.Invalid,
        };
    }
    pub fn field(v: Value, comptime key: Str) Err!Value {
        if (v == .measure) {
            if (eq(key, "length")) return num(v.measure.length());
            const ranges = v.measure.ranges.items;
            if (eq(key, "isClosed")) return .{ .boolean = ranges.len == 1 and ranges[0].closed };
            return error.Unsupported;
        }
        if (v == .contour) {
            if (eq(key, "length")) return num(v.contour.length());
            if (eq(key, "isClosed")) return .{ .boolean = v.contour.range.closed };
            if (eq(key, "next")) return v.contour.owner.next();
            return error.Unsupported;
        }
        if (v == .node) {
            if (eq(key, "paint")) return .{ .paint = &v.node.paint };
            if (eq(key, "x")) return num(v.node.x);
            if (eq(key, "y")) return num(v.node.y);
            return error.Unsupported;
        }
        if (v == .command and eq(key, "type")) return .{ .string = switch (v.command) {
            .move => "moveTo",
            .line => "lineTo",
            .cubic => "cubicTo",
            .close => "close",
        } };
        if (v == .data_value) {
            const dv = v.data_value;
            if (eq(key, "value")) return switch (dv.kind) {
                .number => num(dv.n),
                .string => .{ .string = dv.s },
                .boolean => .{ .boolean = dv.n != 0 },
                .color => num(dv.n),
            };
            if (dv.kind == .color) {
                const c = dv.colorBits();
                if (eq(key, "red")) return num(@floatFromInt((c >> 16) & 255));
                if (eq(key, "green")) return num(@floatFromInt((c >> 8) & 255));
                if (eq(key, "blue")) return num(@floatFromInt(c & 255));
                if (eq(key, "alpha")) return num(@floatFromInt((c >> 24) & 255));
            }
            return error.Unsupported;
        }
        if (v == .data) {
            for (v.data) |*desc| if (eq(desc.name, key)) return .{ .schema = desc };
            return .nil;
        }
        if (v == .schema) return if (eq(key, "new")) .{ .constructor = v.schema } else .nil;
        if (v == .string_property and eq(key, "value")) return .{ .string = v.string_property.* };
        if (v == .paint) {
            const paint = v.paint;
            if (eq(key, "style")) return .{ .string = if (paint.stroke) "stroke" else "fill" };
            if (eq(key, "color")) return num(@floatFromInt(paint.color));
            if (eq(key, "feather")) return num(paint.feather);
            if (eq(key, "thickness")) return num(paint.thickness);
            if (eq(key, "cap")) return .{ .string = @tagName(paint.cap) };
            if (eq(key, "join")) return .{ .string = @tagName(paint.join) };
            if (eq(key, "gradient")) return if (paint.gradient.stops.len == 0) .nil else .{ .gradient = paint.gradient };
            return error.Unsupported;
        }
        if (v == .event and eq(key, "position")) return .{ .vector = v.event };
        if (v == .board or v == .static_child) {
            const size = if (v == .board) v.board.size else v.static_child.size;
            if (eq(key, "width")) return num(size[0]);
            if (eq(key, "height")) return num(size[1]);
        }
        if (v == .child) {
            if (eq(key, "width")) return num(v.child.size[0]);
            if (eq(key, "height")) return num(v.child.size[1]);
        }
        if (v == .source_canvas and eq(key, "image")) return .source_image;
        if (v == .canvas) {
            if (eq(key, "width")) return num(@floatFromInt(v.canvas.width));
            if (eq(key, "height")) return num(@floatFromInt(v.canvas.height));
            if (eq(key, "image")) return .image;
            if (eq(key, "format")) return .{ .string = "rgba8unorm" };
            return error.Unsupported;
        }
        if (v == .vector) {
            if (eq(key, "x")) return num(v.vector[0]);
            if (eq(key, "y")) return num(v.vector[1]);
            return error.Unsupported;
        }
        return (try v.tab()).fields.get(key) orelse .nil;
    }
    pub fn get(v: Value, i: usize) Err!Value {
        if (v == .path_data) {
            const commands = v.path_data.items;
            return if (i > 0 and i <= commands.len) .{ .command = commands[i - 1] } else .nil;
        }
        if (v == .command) return switch (v.command) {
            .move, .line => |point| if (i == 1) .{ .vector = point } else .nil,
            .cubic => |c| if (i > 0 and i <= 3) .{ .vector = c[i - 1] } else .nil,
            .close => .nil,
        };
        const xs = (try v.tab()).array.items;
        return if (i > 0 and i <= xs.len) xs[i - 1] else .nil;
    }
};
pub const Instance = struct {
    shaders: []const gpu.Shader = &.{},
    canvas: Canvas = .{},
    source: Source = .{},
    pending: ?gpu.Draw = null,
    saved_clock: f64 = 0,
    scratch: ?std.heap.FixedBufferAllocator = null,
    in_frame: bool = false,

    results: [3]Value = @splat(.nil),
    memory: []u8,
    heap: std.heap.FixedBufferAllocator,

    state: Value = .nil,
    models: []const Model = &.{},
    dirty: bool = true,
    paint_dirty: bool = true,
    drawing: bool = false,
    active: bool = true,
    // Compare against the last authored value, independent of script writes.
    inputs: std.StringHashMapUnmanaged(f64) = .empty,
    remaining_iterations: usize = 2_000_000,
    placements: std.ArrayList(Placement) = .empty,
    strokes: std.ArrayList(Stroke) = .empty,
    commands: std.ArrayList(Command) = .empty,
    transform: Transform = identity,
    saves: std.ArrayList(Transform) = .empty,
    captures: []Value = &.{},
    measures: std.ArrayList(*Measure) = .empty,
    next_measure: usize = 0,
    update_paths: std.ArrayList(*Path) = .empty,
    next_path: ?usize = null,
    effects: std.AutoHashMapUnmanaged(usize, *EffectPath) = .empty,

    pub fn applyPath(self: *Instance, provider: usize, source: []const Command, node: PaintNode, comptime update: anytype) Err![]const Command {
        const a = self.heap.allocator();
        if (self.dirty or self.paint_dirty) {
            var it = self.effects.valueIterator();
            while (it.next()) |entry| entry.*.valid = false;
            self.dirty = false;
            self.paint_dirty = false;
        }
        const path = self.effects.get(provider) orelse blk: {
            const path = try a.create(EffectPath);
            path.* = .{};
            try self.effects.put(a, provider, path);
            break :blk path;
        };
        if (path.valid and std.meta.eql(path.node, node) and source.len == path.source.items.len) {
            for (source, path.source.items) |new, old| {
                if (!std.meta.eql(new, old)) break;
            } else return path.output.items;
        }
        path.valid = false;
        path.node = node;
        path.source.clearRetainingCapacity();
        try path.source.appendSlice(a, source);
        self.begin();
        // Reuse update-local paths only after the preceding provider's
        // commands have been snapshotted. Init paths live outside this pool.
        self.next_path = 0;
        defer self.next_path = null;
        const result = try update(self, &.{ self.state, .{ .path_data = &path.source }, .{ .node = &path.node } });
        path.output.clearRetainingCapacity();
        switch (result) {
            .path => |p| try path.output.appendSlice(a, p.commands.items),
            .path_data => |p| try path.output.appendSlice(a, p.items),
            else => return error.Invalid,
        }
        path.valid = true;
        return path.output.items;
    }

    // Per-call descriptor tables and upload buffers have a separate arena.
    // Persistent table backing storage always stays on the instance heap.
    fn tempAllocator(self: *Instance) Alloc {
        return if (self.in_frame) self.scratch.?.allocator() else self.heap.allocator();
    }
    fn writeAllocator(self: *Instance, t: *Table, value: Value) Err!Alloc {
        // A script can retain a newly created path in its own state.
        if (value == .contour) value.contour.owner.retained = true;
        if (value == .measure) value.measure.retained = true;
        if (value == .path) value.path.retained = true;
        if (t.temporary) return self.tempAllocator();
        if (self.in_frame) switch (value) {
            .table => |child| if (child.temporary) return error.Unsupported,
            .bytes => |data| if (self.scratch.?.ownsSlice(data)) return error.Unsupported,
            else => {},
        };
        return self.heap.allocator();
    }

    pub fn create(shaders: []const gpu.Shader, comptime captures: usize) Err!*Instance {
        const alloc = std.heap.page_allocator;
        const self = try alloc.create(Instance);
        errdefer alloc.destroy(self);
        const memory = try alloc.alloc(u8, 4 * 1024 * 1024);
        errdefer alloc.free(memory);
        self.* = .{ .shaders = shaders, .captures = undefined, .memory = memory, .heap = std.heap.FixedBufferAllocator.init(memory) };
        if (shaders.len != 0) {
            const boundary = memory.len - 512 * 1024;
            self.heap = std.heap.FixedBufferAllocator.init(memory[0..boundary]);
            self.scratch = std.heap.FixedBufferAllocator.init(memory[boundary..]);
        }

        self.captures = try self.heap.allocator().alloc(Value, captures);
        @memset(self.captures, .nil);
        return self;
    }
    pub fn destroy(self: *Instance) void {
        std.heap.page_allocator.free(self.memory);
        std.heap.page_allocator.destroy(self);
    }

    pub fn bind(self: *Instance, comptime input: Input) Err!void {
        if (input.boolean) |b| return self.set(self.state, input.name, .{ .boolean = b });
        if (input.board) |board| return self.set(self.state, input.name, .{ .board = board });
        if (input.artboard) |size| return self.set(self.state, input.name, .{ .artboard = size });
        if (input.text) |text| return self.set(self.state, input.name, .{ .string = try self.heap.allocator().dupe(u8, text) });
        try self.inputs.put(self.heap.allocator(), input.name, input.value);
        try self.set(self.state, input.name, num(input.value));
    }
    pub fn booleanChanged(self: *Instance, comptime key: Str, value: bool) Err!void {
        const previous = try self.state.field(key);
        if (previous != .boolean) return error.Invalid;
        if (previous.boolean == value) return;
        try self.set(self.state, key, .{ .boolean = value });
        self.paint_dirty = true;
        self.dirty = true;
    }

    pub fn selectBoard(self: *Instance, comptime key: Str, boards: []const BackgroundBoard, name: Str) Err!void {
        for (boards) |*board| {
            if (!eq(name, board.name)) continue;
            const old = try self.state.field(key);
            if (old == .board and old.board == board) return;
            try self.set(self.state, key, .{ .board = board });
            self.paint_dirty = true;
            self.dirty = true;
            self.active = true;
            return;
        }
        return error.Unsupported;
    }

    pub fn inputChanged(self: *Instance, comptime key: Str, value: f64) Err!void {
        const previous = self.inputs.getPtr(key) orelse return error.Invalid;
        if (previous.* == value) return;
        try self.set(self.state, key, num(value));
        previous.* = value;
        self.paint_dirty = true;
        self.dirty = true;
        self.active = true;
    }
    // Runtime input write used by binding glue: the key is comptime in
    // generated shims, the value arbitrary. Unlike inputChanged this does
    // not require a numeric input registered at create time — converter
    // inputs of every kind land here.
    pub fn setInputValue(self: *Instance, comptime key: Str, value: Value) Err!void {
        try self.set(self.state, key, value);
    }
    // Luau concatenation coerces numbers with the tostring format and
    // rejects every other non-string operand.
    pub fn concat(self: *Instance, parts: []const Value) Err!Value {
        const a = self.heap.allocator();
        var out = std.ArrayList(u8).empty;
        for (parts) |part| {
            switch (part) {
                .string => |s| try out.appendSlice(a, s),
                .number => |x| try out.appendSlice(a, try formatNumber(a, x)),
                else => return error.Invalid,
            }
        }
        return .{ .string = out.items };
    }
    pub fn dataValue(self: *Instance, kind: DataKind, n: f64, s: Str) Err!Value {
        const dv = try self.heap.allocator().create(DataValue);
        dv.* = .{ .kind = kind, .n = n, .s = s };
        return .{ .data_value = dv };
    }
    pub fn begin(self: *Instance) void {
        if (self.scratch) |*scratch| {
            scratch.reset();
            self.in_frame = true;
        }
        self.next_measure = 0;
        self.remaining_iterations = 2_000_000;
    }
    pub fn iteration(self: *Instance) Err!void {
        if (self.remaining_iterations == 0) return error.Limit;
        self.remaining_iterations -= 1;
    }
    pub fn newTable(self: *Instance) Err!Value {
        const t = try self.tempAllocator().create(Table);
        t.* = .{ .temporary = self.in_frame };
        return .{ .table = t };
    }
    pub fn put(self: *Instance, v: Value, i: usize, val: Value) Err!void {
        const t = try v.tab();
        try t.put(try self.writeAllocator(t, val), i, val);
    }
    pub fn set(self: *Instance, v: Value, comptime key: Str, val: Value) Err!void {
        if (v == .data_value) {
            const dv = v.data_value;
            if (eq(key, "value")) {
                switch (dv.kind) {
                    .number => dv.n = try val.n(),
                    .string => dv.s = try val.str(),
                    .boolean => dv.n = if (val.truth()) 1 else 0,
                    .color => dv.n = @floatFromInt(try val.uint()),
                }
                return;
            }
            if (dv.kind == .color) {
                const shifts = .{ .{ "red", 16 }, .{ "green", 8 }, .{ "blue", 0 }, .{ "alpha", 24 } };
                inline for (shifts) |pair| {
                    if (eq(key, pair[0])) {
                        const channel: u32 = (try val.uint()) & 255;
                        const shift: u5 = pair[1];
                        const mask: u32 = ~(@as(u32, 255) << shift);
                        dv.n = @floatFromInt((dv.colorBits() & mask) | (channel << shift));
                        return;
                    }
                }
            }
            return error.Unsupported;
        }
        if (v == .string_property and eq(key, "value")) {
            v.string_property.* = try val.str();
            return;
        }
        if (v == .paint) return v.paint.property(key, val);
        if (v == .child and eq(key, "frameOrigin") and val == .boolean) {
            v.child.frame_origin = val.boolean;
            return;
        }
        const t = try v.tab();
        try t.fields.put(try self.writeAllocator(t, val), key, val);
    }
    pub fn finishGpu(self: *Instance) Err!?gpu.Draw {
        if (self.canvas.phase == .idle) return null;
        if (self.canvas.phase != .done) return error.Invalid;
        const packet = self.canvas.draw orelse return error.Invalid;
        try packet.validate();
        return packet;
    }

    pub fn beginPaths(self: *Instance) void {
        self.commands.clearRetainingCapacity();
        self.strokes.clearRetainingCapacity();
        self.placements.clearRetainingCapacity();
        self.saves.clearRetainingCapacity();
        self.transform = identity;
    }

    pub fn finishPaths(self: *Instance) []const Stroke {
        // Rebase snapshots after the last possible buffer growth.
        var offset: usize = 0;
        for (self.strokes.items) |*s| {
            s.commands = self.commands.items[offset..][0..s.commands.len];
            offset += s.commands.len;
        }
        return self.strokes.items;
    }
    pub fn construct(self: *Instance, comptime key: Str) Err!Value {
        const schema = try (Value{ .data = self.models }).field(key);
        if (schema != .schema) return error.Invalid;
        if (!schema.schema.supported) return error.Unsupported;
        const alloc = self.heap.allocator();
        const t = try alloc.create(Table);
        t.* = .{};
        for (schema.schema.strings) |property| {
            const value = try alloc.create(Str);
            value.* = "";
            try t.fields.put(alloc, property, .{ .string_property = value });
        }
        return .{ .model = t };
    }

    pub fn native(self: *Instance, comptime name: Builtin, args: []const Value) Err!Value {
        const a = self.heap.allocator();
        const x = if (args.len > 0) args[0] else Value.nil;
        const y = if (args.len > 1) args[1] else Value.nil;
        const z = if (args.len > 2) args[2] else Value.nil;
        if (name == .type) return .{ .string = x.typeName() };
        if (name == .tostring) return switch (x) {
            .string => x,
            .boolean => .{ .string = if (x.boolean) "true" else "false" },
            .nil => .{ .string = "nil" },
            .number => .{ .string = try formatNumber(a, x.number) },
            else => error.Unsupported,
        };
        if (name == .tonumber) {
            switch (x) {
                .number => return x,
                .string => |s| {
                    const trimmed = std.mem.trim(u8, s, " \t\n\r");
                    if (trimmed.len == 0) return .nil;
                    const parsed = std.fmt.parseFloat(f64, trimmed) catch return .nil;
                    if (!std.math.isFinite(parsed)) return .nil;
                    return num(parsed);
                },
                else => return .nil,
            }
        }
        if (name == .@"DataValue.number" or name == .@"DataValue.string" or name == .@"DataValue.boolean" or name == .@"DataValue.color") {
            const kind: DataKind = switch (name) {
                .@"DataValue.number" => .number,
                .@"DataValue.string" => .string,
                .@"DataValue.boolean" => .boolean,
                else => .color,
            };
            return self.dataValue(kind, 0, "");
        }
        if (name == .isNumber) return .{ .boolean = x == .data_value and x.data_value.kind == .number };
        if (name == .isString) return .{ .boolean = x == .data_value and x.data_value.kind == .string };
        if (name == .isBoolean) return .{ .boolean = x == .data_value and x.data_value.kind == .boolean };
        if (name == .isColor) return .{ .boolean = x == .data_value and x.data_value.kind == .color };
        if (name == .@"string.len") return num(@floatFromInt((try x.str()).len));
        if (name == .@"string.byte") {
            const s = try x.str();
            var pos: i64 = if (y == .nil) 1 else @intFromFloat(try y.n());
            if (pos < 0) pos += @as(i64, @intCast(s.len)) + 1;
            if (pos < 1 or pos > @as(i64, @intCast(s.len))) return .nil;
            return num(@floatFromInt(s[@intCast(pos - 1)]));
        }
        if (name == .@"string.sub") {
            const s = try x.str();
            const len: i64 = @intCast(s.len);
            var start: i64 = @intFromFloat(try y.n());
            var end: i64 = if (z == .nil) -1 else @intFromFloat(try z.n());
            if (start < 0) start = len + start + 1;
            if (end < 0) end = len + end + 1;
            if (start < 1) start = 1;
            if (end > len) end = len;
            if (start > end) return .{ .string = "" };
            return .{ .string = s[@intCast(start - 1)..@intCast(end)] };
        }
        if (name == .@"string.lower" or name == .@"string.upper") {
            const s = try x.str();
            const out = try a.dupe(u8, s);
            for (out) |*ch| ch.* = if (name == .@"string.lower") std.ascii.toLower(ch.*) else std.ascii.toUpper(ch.*);
            return .{ .string = out };
        }
        if (name == .@"string.format") {
            const format = try x.str();
            var out = std.ArrayList(u8).empty;
            var i: usize = 0;
            var arg: usize = 1;
            while (i < format.len) : (i += 1) {
                if (format[i] != '%') {
                    try out.append(a, format[i]);
                    continue;
                }
                i += 1;
                if (i == format.len) return error.Invalid;
                switch (format[i]) {
                    '%' => try out.append(a, '%'),
                    's' => {
                        if (arg >= args.len) return error.Invalid;
                        try out.appendSlice(a, try args[arg].str());
                        arg += 1;
                    },
                    else => return error.Unsupported,
                }
            }
            return .{ .string = out.items };
        }
        if (name == .getString) {
            if (x != .model) return error.Invalid;
            return x.model.fields.get(try y.str()) orelse .nil;
        }
        if (name == .late) return .nil;
        if (name == .print) {
            std.debug.print("{s}\n", .{try x.str()});
            return .nil;
        }
        if (name == .@"math.min") return num(@min(try x.n(), try y.n()));
        if (name == .@"math.max") return num(@max(try x.n(), try y.n()));
        if (name == .@"math.clamp") return num(@max(try y.n(), @min(try x.n(), try z.n())));
        if (name == .@"math.sqrt") return num(@sqrt(try x.n()));
        if (name == .@"math.sin") return num(@sin(try x.n()));
        if (name == .@"math.cos") return num(@cos(try x.n()));
        if (name == .warp) {
            const pt = vec(try y.pt());
            const pair = try x.sample(pt[0]);
            const tangent = vec(pair[1].vector);
            return vectorValue(vec(pair[0].vector) + scaleVec(.{ -tangent[1], tangent[0] }, pt[1]));
        }
        if (name == .contours or name == .measure) {
            const commands = switch (x) {
                .path => |p| p.commands.items,
                .path_data => |p| p.items,
                else => return error.Invalid,
            };
            const i = self.next_measure;
            self.next_measure += 1;
            if (i == self.measures.items.len or self.measures.items[i].retained) {
                const fresh = try a.create(Measure);
                fresh.* = .{};
                if (i == self.measures.items.len) try self.measures.append(a, fresh) else self.measures.items[i] = fresh;
            }
            const snapshot = self.measures.items[i];
            try snapshot.build(a, commands);
            return if (name == .measure) .{ .measure = snapshot } else snapshot.next();
        }
        if (name == .extract) {
            const dest = try at(args, 3);
            if (x != .contour or dest != .path) return error.Invalid;
            const move = args.len < 5 or args[4] != .boolean or args[4].boolean;
            try x.contour.extract(a, try y.n(), try z.n(), dest.path, move);
            return .nil;
        }
        if (name == .positionAndTangent) {
            const pair = try x.sample(try y.n());
            self.results[0] = pair[1];
            return pair[0];
        }
        if (name == .@"math.ceil") return num(@ceil(try x.n()));
        if (name == .@"math.floor") return num(@floor(try x.n()));
        if (name == .@"math.abs") return num(@abs(try x.n()));
        if (name == .@"Vector.xy") return .{ .vector = .{ @as(f32, @floatCast(try x.n())), @as(f32, @floatCast(try y.n())) } };
        if (name == .@"table.insert") {
            if (args.len != 2) return error.Unsupported;
            const len: usize = @intFromFloat(try (try x.length()).n());
            try self.put(x, len + 1, y);
            return .nil;
        }
        if (name == .@"Color.rgb" or name == .@"Color.rgba") {
            const alpha: u32 = if (name == .@"Color.rgb") 255 else try (try at(args, 3)).uint();
            return num(@floatFromInt(((alpha & 255) << 24) | (((try x.uint()) & 255) << 16) | (((try y.uint()) & 255) << 8) | (try z.uint() & 255)));
        }
        if (name == .@"Color.red" or name == .@"Color.green" or name == .@"Color.blue" or name == .@"Color.alpha") {
            const shifts = .{ .{ Builtin.@"Color.red", 16 }, .{ Builtin.@"Color.green", 8 }, .{ Builtin.@"Color.blue", 0 }, .{ Builtin.@"Color.alpha", 24 } };
            var shift: u5 = 0;
            inline for (shifts) |pair| {
                if (name == pair[0]) shift = pair[1];
            }
            const c = try x.uint();
            if (y == .number) {
                const channel: u32 = try y.uint();
                const mask: u32 = ~(@as(u32, 255) << shift);
                return num(@floatFromInt((c & mask) | ((channel & 255) << shift)));
            }
            return num(@floatFromInt((c >> shift) & 255));
        }
        if (name == .@"Gradient.linear" or name == .@"Gradient.radial") {
            const items = (try z.tab()).array.items;
            if (items.len < 2 or items.len > 64) return error.Limit;
            const g = try a.create(Gradient);
            const start = try x.pt();
            const radial = name == .@"Gradient.radial";
            const stops = try a.alloc(f64, items.len * 5);
            g.* = .{ .start = start, .end = if (radial) .{ start[0] + try y.n(), start[1] } else try y.pt(), .radial = radial, .stops = stops };
            for (items, 0..) |stop, i| {
                const color = try (try stop.field("color")).uint();
                inline for (.{ 16, 8, 0, 24 }, 0..) |shift, j| stops[5 * i + j] = @as(f64, @floatFromInt((color >> shift) & 255)) / 255;
                stops[5 * i + 4] = try (try stop.field("position")).n();
            }
            return .{ .gradient = g };
        }
        if (name == .@"Paint.with") {
            const paint = try a.create(Stroke);
            paint.* = try Stroke.fromTable(x);
            return .{ .paint = paint };
        }
        if (name == .@"Mat2D.identity") return .{ .matrix = identity };
        if (name == .@"Mat2D.withRotation") {
            const angle = try x.n();
            const c = @cos(angle);
            const s = @sin(angle);
            return .{ .matrix = .{ c, s, -s, c, 0, 0 } };
        }
        if (name == .@"math.pow") return num(std.math.pow(f64, try x.n(), try y.n()));
        if (name == .@"Mat2D.withTranslation" or name == .@"Mat2D.withScale") {
            const scale = name == .@"Mat2D.withScale";
            const point: Point = if (x == .vector) try x.pt() else .{ try x.n(), if (scale and y == .nil) try x.n() else try y.n() };
            return if (scale) .{ .scale = point } else .{ .translation = point };
        }
        if (name == .@"Path.new") {
            if (self.next_path) |i| {
                self.next_path = i + 1;
                if (i < self.update_paths.items.len) {
                    const previous = self.update_paths.items[i];
                    if (!previous.retained) {
                        previous.commands.clearRetainingCapacity();
                        previous.* = .{ .commands = previous.commands };
                        return .{ .path = previous };
                    }
                }
                const fresh = try a.create(Path);
                fresh.* = .{};
                if (i == self.update_paths.items.len) {
                    try self.update_paths.append(a, fresh);
                } else self.update_paths.items[i] = fresh;
                return .{ .path = fresh };
            }
            const p = try a.create(Path);
            p.* = .{};
            return .{ .path = p };
        }
        if (x == .path) {
            const p = x.path;
            switch (name) {
                .add => {
                    if (args.len != 2 and args.len != 3) return error.Invalid;
                    const source = switch (y) {
                        .path_data => |data| data.items,
                        .path => |other| other.commands.items,
                        else => return error.Invalid,
                    };
                    const m = if (args.len == 3) try z.affine() else identity;
                    // A self-append can reallocate the destination.
                    const commands = if (y == .path and y.path == p) try a.dupe(Command, source) else source;
                    for (commands) |cmd| try p.append(a, switch (cmd) {
                        .move => |pt| .{ .move = mapPoint(m, pt) },
                        .line => |pt| .{ .line = mapPoint(m, pt) },
                        .cubic => |c| .{ .cubic = .{ mapPoint(m, c[0]), mapPoint(m, c[1]), mapPoint(m, c[2]) } },
                        .close => .close,
                    });
                },
                .reset => {
                    p.commands.clearRetainingCapacity();
                    p.last_move = .{ 0, 0 };
                    p.current = null;
                },
                .moveTo => try p.append(a, .{ .move = try y.pt() }),
                .lineTo => try p.append(a, .{ .line = try y.pt() }),
                .close => try p.append(a, .close),
                .quadTo => {
                    const q = try y.pt();
                    const end = try z.pt();
                    try p.append(a, .{ .cubic = .{ Path.control(p.current orelse p.last_move, q), Path.control(end, q), end } });
                },
                .cubicTo => try p.append(a, .{ .cubic = .{ try y.pt(), try z.pt(), try (try at(args, 3)).pt() } }),
                else => return error.Unsupported,
            }
            return .nil;
        }
        if (name == .drawPath and x == .renderer and y == .path) {
            var draw = if (z == .paint) z.paint.* else return error.Invalid;
            draw.commands = y.path.commands.items;
            draw.transform = self.transform;
            try self.commands.appendSlice(a, draw.commands);
            try self.strokes.append(a, draw);
            return .nil;
        }
        if (x == .board and name == .instance) {
            // Instances retained from init enter on their first advance.
            // Immediate draw-time instances share the immutable descriptor.
            if (self.drawing) return .{ .static_child = x.board };
            const child = try a.create(Source);
            child.* = .{ .size = x.board.size, .board = x.board };
            return .{ .child = child };
        }
        if (x == .static_child) {
            if (name == .advance) {
                _ = try y.n();
                return .{ .boolean = false };
            }
            if (name == .draw and y == .renderer) {
                try self.placements.append(a, .{ .transform = self.transform, .ticks = 0, .board = x.static_child });
                return .nil;
            }
        }
        if (self.shaders.len == 0 and x == .artboard and name == .instance) {
            const child = try a.create(Source);
            child.* = .{ .size = x.artboard };
            return .{ .child = child };
        }
        if (self.shaders.len == 0 and x == .child) {
            const child = x.child;
            if (name == .advance) {
                const dt = try y.n();
                if (child.board != null) {
                    child.entered = true;
                    return .{ .boolean = false };
                }
                // Entry takes the first advance. The looping state starts at time zero.
                if (child.entered) child.ticks += 30 * dt else child.entered = dt != 0;
                return .{ .boolean = child.entered };
            }
            if (name == .draw and y == .renderer and !child.frame_origin) {
                if (child.entered) try self.placements.append(a, .{ .transform = self.transform, .ticks = child.ticks, .board = child.board });
                return .nil;
            }
        }
        if (x == .renderer and self.shaders.len == 0) {
            switch (name) {
                .save => try self.saves.append(a, self.transform),
                .restore => self.transform = self.saves.pop() orelse return error.Invalid,
                .transform => {
                    const t = &self.transform;
                    switch (y) {
                        .matrix => self.transform = (try (Value{ .matrix = self.transform }).multiply(y)).matrix,
                        .translation => |d| {
                            t[4] += t[0] * d[0] + t[2] * d[1];
                            t[5] += t[1] * d[0] + t[3] * d[1];
                        },
                        .scale => |d| {
                            for (0..4) |i| t[i] *= d[i / 2];
                        },
                        else => return error.Invalid,
                    }
                },
                else => return error.Unsupported,
            }
            return .nil;
        }
        if (self.shaders.len != 0) return self.gpuNative(name, args);
        return error.Unsupported;
    }
    fn one(v: Value) Err!Value {
        const items = (try v.tab()).array.items;
        if (items.len != 1) return error.Unsupported;
        return items[0];
    }
    fn expect(v: Value, comptime key: Str, want: Str) Err!void {
        if (!eq(try (try v.field(key)).str(), want)) return error.Unsupported;
    }
    const Stage = struct { shader: *const gpu.Shader, entry: Str };
    fn stage(desc: Value, kind: u8) Err!Stage {
        const mod = if (desc == .shader) desc else try desc.field("module");
        if (mod != .shader) return error.Unsupported;
        const key = if (desc == .shader) Value.nil else try desc.field("entryPoint");
        const entry = mod.shader.resolve(kind, if (key == .nil) null else try key.str()) catch return error.Unsupported;
        return .{ .shader = mod.shader, .entry = entry };
    }
    fn gpuNative(self: *Instance, comptime name: Builtin, args: []const Value) Err!Value {
        const a = self.heap.allocator();
        const x = if (args.len > 0) args[0] else Value.nil;
        const y = if (args.len > 1) args[1] else Value.nil;
        const z = if (args.len > 2) args[2] else Value.nil;
        const c = &self.canvas;
        const src = &self.source;
        if (x == .artboard and name == .instance) {
            if (src.size[0] != 0) return error.Unsupported;
            src.size = x.artboard;
            return .{ .child = src };
        }
        if (x == .child and name == .advance) {
            src.ticks += 30 * try y.n();
            return .nil;
        }
        if (x == .context and name == .canvas) {
            if (try (try y.field("width")).n() != src.size[0] or try (try y.field("height")).n() != src.size[1]) return error.Unsupported;
            return .source_canvas;
        }
        if (x == .source_canvas and name == .beginFrame and src.phase == .idle) {
            if (try (try y.field("clearColor")).uint() != 0) return error.Unsupported;
            src.phase = .frame;
            return .source_renderer;
        }
        if (x == .source_renderer and name == .save and src.phase == .frame) {
            src.phase = .saved;
            return .nil;
        }
        if (x == .child and name == .draw and y == .source_renderer and src.phase == .saved and src.frame_origin) {
            src.phase = .drawn;
            return .nil;
        }
        if (x == .source_renderer and name == .restore and src.phase == .drawn) {
            src.phase = .restored;
            return .nil;
        }
        if (x == .source_canvas and name == .endFrame and src.phase == .restored) {
            src.phase = .ready;
            return .nil;
        }
        if (x == .source_image and name == .view and src.phase == .ready) return .view;
        if (name == .@"GPUSampler.new") {
            try expect(x, "min", "linear");
            try expect(x, "mag", "linear");
            try expect(x, "wrapU", "clamp-to-edge");
            try expect(x, "wrapV", "clamp-to-edge");
            return .gpu_sampler;
        }
        if (name == .@"buffer.create" or name == .@"GPUBuffer.new") {
            const cpu = name == .@"buffer.create";
            const size = try (if (cpu) x else try x.field("size")).uint();
            if (size == 0 or size > 65536) return error.Limit;
            const data = try (if (cpu) self.tempAllocator() else a).alloc(u8, size);
            @memset(data, 0);
            if (cpu) return .{ .bytes = data };
            const usage = try (try x.field("usage")).str();
            const buf = try a.create(Buffer);
            buf.* = .{ .data = data, .usage = if (eq(usage, "uniform")) .uniform else if (eq(usage, "vertex")) .vertex else return error.Unsupported };
            const initial = try x.field("data");
            if (initial != .nil) {
                if (initial != .bytes or initial.bytes.len != size) return error.Invalid;
                @memcpy(buf.data, initial.bytes);
                buf.written = size;
            }
            return .{ .buffer = buf };
        }
        if (name == .@"buffer.writef32" and x == .bytes) {
            const offset = try y.uint();
            if (offset > x.bytes.len or x.bytes.len - offset < 4) return error.Invalid;
            const value: f32 = @floatCast(try z.n());
            std.mem.writeInt(u32, x.bytes[offset..][0..4], @bitCast(value), .little);
            return .nil;
        }
        if (name == .write and x == .buffer and y == .bytes) {
            if (args.len != 2 and (args.len != 5 or try z.uint() != 0 or try args[3].uint() != 0)) return error.Unsupported;
            const len = if (args.len == 2) y.bytes.len else try args[4].uint();
            if (len > x.buffer.data.len or len > y.bytes.len) return error.Invalid;
            @memcpy(x.buffer.data[0..len], y.bytes[0..len]);
            x.buffer.written = len;
            return .nil;
        }
        if (x == .context and name == .shader) {
            for (self.shaders) |*shader| if (eq(try y.str(), shader.name)) return .{ .shader = shader };
            return error.Unsupported;
        }
        if (x == .context and name == .gpuCanvas) {
            if (y != .nil) {
                c.width = try (try y.field("width")).uint();
                c.height = try (try y.field("height")).uint();
            }
            return .{ .canvas = c };
        }
        if (x == .canvas and name == .resize) {
            c.width = try y.uint();
            c.height = try z.uint();
            return .nil;
        }
        if (name == .@"GPUPipeline.new") {
            const vs = try stage(try x.field("vertex"), 0);
            const fragment = try x.field("fragment");
            const fs = try stage(if (fragment == .nil) .{ .shader = vs.shader } else fragment, 1);
            const layouts = try x.field("vertexLayout");
            const instanced = (try layouts.tab()).array.items.len != 0;
            const topology = try x.field("topology");
            const strip = topology != .nil and eq(try topology.str(), "triangle-strip");
            if (topology != .nil and !strip and !eq(try topology.str(), "triangle-list")) return error.Unsupported;
            if (strip) {
                const layout = try one(layouts);
                if (try (try layout.field("stride")).uint() != 16 or try layout.field("stepMode") != .nil) return error.Unsupported;
                const attrs = (try (try layout.field("attributes")).tab()).array.items;
                if (attrs.len != 2) return error.Unsupported;
                for (attrs, 0..) |attr, i| {
                    try expect(attr, "format", "float32x2");
                    if (try (try attr.field("slot")).uint() != i or try (try attr.field("offset")).uint() != 8 * i) return error.Unsupported;
                }
            } else if (instanced) {
                const layout = try one(layouts);
                try expect(layout, "stepMode", "instance");
                const attr = try one(try layout.field("attributes"));
                try expect(attr, "format", "float32x4");
                if (try (try layout.field("stride")).uint() != 16 or try (try attr.field("slot")).uint() != 0 or try (try attr.field("offset")).uint() != 0) return error.Unsupported;
            }
            const target = try one(try x.field("colorTargets"));
            try expect(target, "format", "rgba8unorm");
            const blend = try target.field("blend");
            if (blend != .nil) {
                inline for ([_]Str{ "srcColor", "dstColor", "srcAlpha", "dstAlpha" }) |k| try expect(blend, k, "one");
                try expect(blend, "colorOp", "add");
                try expect(blend, "alphaOp", "add");
            }
            const pipe = try a.create(gpu.Pipeline);
            pipe.* = .{ .shader = vs.shader, .fragment = fs.shader, .vertex_entry = vs.entry, .fragment_entry = fs.entry, .layout = if (strip) .strip_float2_uv else if (instanced) .instance_float4 else .none, .blend = if (blend != .nil) .additive else .replace };
            return .{ .pipeline = pipe };
        }
        if (x == .pipeline and name == .getBindGroupLayout and try y.uint() == 0) return .layout;
        if (name == .@"GPUBindGroup.new" and try x.field("layout") == .layout) {
            const ubo = try one(try x.field("ubos"));
            const buf = try ubo.field("buffer");
            if (try (try ubo.field("slot")).uint() != 0 or buf != .buffer or buf.buffer.usage != .uniform) return error.Unsupported;
            const textures = try x.field("textures");
            const samplers = try x.field("samplers");
            if (textures != .nil or samplers != .nil) {
                const tex = try one(textures);
                const sampler = try one(samplers);
                if (try (try tex.field("slot")).uint() != 1 or try tex.field("view") != .view or try (try sampler.field("slot")).uint() != 2 or try sampler.field("sampler") != .gpu_sampler) return error.Unsupported;
            }
            return .{ .group = .{ .buffer = buf.buffer, .textured = textures != .nil } };
        }
        if (x == .canvas and name == .beginRenderPass and c.phase == .idle) {
            const color = try one(try y.field("color"));
            try expect(color, "loadOp", "clear");
            try expect(color, "storeOp", "store");
            const clear = try color.field("clearColor");
            for (&c.clear, 1..) |*channel, i| channel.* = try (try clear.get(i)).n();
            c.phase = .pass;
            return .pass;
        }
        if (x == .pass and c.phase == .pass) {
            if (name == .setPipeline and y == .pipeline) c.pipeline = y.pipeline else if (name == .setBindGroup and z == .group and try y.uint() == 0) {
                c.uniform = z.group.buffer;
                c.textured = z.group.textured;
            } else if (name == .setVertexBuffer and z == .buffer and z.buffer.usage == .vertex and try y.uint() == 0) c.vertex = z.buffer else if (name == .draw and args.len <= 3) {
                const pipeline = c.pipeline orelse return error.Invalid;
                if (c.textured != (pipeline.layout == .strip_float2_uv)) return error.Invalid;
                if (c.textured) {
                    if (src.phase != .ready or src.size[0] != @as(f64, @floatFromInt(c.width)) or src.size[1] != @as(f64, @floatFromInt(c.height))) return error.Invalid;
                    src.phase = .idle;
                }
                const uniform = if (c.uniform) |u| u.data[0..u.written] else &.{};
                c.draw = .{ .clear = c.clear, .pipeline = pipeline.*, .width = c.width, .height = c.height, .uniform = uniform, .instances = if (c.vertex) |v| v.data[0..v.written] else &.{}, .vertices = try y.uint(), .count = if (args.len == 3) try z.uint() else 1, .scale = .{ 1, 1 }, .opacity = 1 };
                c.phase = .drawn;
            } else return error.Unsupported;
            return .nil;
        }
        if (name == .ImageSampler and eq(try x.str(), "clamp") and eq(try y.str(), "clamp") and eq(try z.str(), "bilinear")) return .sampler;
        if (x == .pass and name == .finish and c.phase == .drawn) c.phase = .finished else if (x == .renderer and name == .save and c.phase == .finished) c.phase = .saved else if (x == .renderer and name == .transform and c.phase == .saved) {
            c.draw.?.scale = if (y == .scale) y.scale else return error.Invalid;
            c.phase = .transformed;
        } else if (x == .renderer and name == .drawImage and (c.phase == .transformed or c.phase == .finished) and y == .image and z == .sampler and args.len == 5 and eq(try args[3].str(), "srcOver")) {
            c.draw.?.opacity = try args[4].n();
            c.phase = if (c.phase == .finished) .done else .image;
        } else if (x == .renderer and name == .restore and c.phase == .image) c.phase = .done else return error.Unsupported;
        return .nil;
    }
};

test "drawPath snapshots a reused path and preserves stop alpha" {
    var bytes: [8192]u8 = undefined;
    var self = Instance{ .memory = &bytes, .heap = std.heap.FixedBufferAllocator.init(&bytes) };
    const a = self.heap.allocator();
    var stops = Table{};
    var stop = Table{};
    try stop.fields.put(a, "color", try self.native(.@"Color.rgba", &.{ num(9), num(7), num(2), num(127.9) }));
    try stop.fields.put(a, "position", num(0));
    try stops.put(a, 1, .{ .table = &stop });
    try stops.put(a, 2, .{ .table = &stop });
    const zero = Value{ .vector = .{ 0, 0 } };
    const dest = Value{ .vector = .{ 30, 10 } };
    const gradient = try self.native(.@"Gradient.linear", &.{ zero, dest, .{ .table = &stops } });
    var paint = Table{};
    try paint.fields.put(a, "gradient", gradient);
    try paint.fields.put(a, "style", .{ .string = "stroke" });
    try paint.fields.put(a, "cap", .{ .string = "round" });
    try paint.fields.put(a, "join", .{ .string = "round" });
    try paint.fields.put(a, "thickness", num(2));
    const path = try self.native(.@"Path.new", &.{});
    _ = try self.native(.moveTo, &.{ path, zero });
    _ = try self.native(.cubicTo, &.{ path, zero, dest, dest });
    const brush = try self.native(.@"Paint.with", &.{.{ .table = &paint }});
    _ = try self.native(.drawPath, &.{ .renderer, path, brush });
    _ = try self.native(.reset, &.{path});
    _ = try self.native(.moveTo, &.{ path, dest });
    _ = try self.native(.cubicTo, &.{ path, dest, zero, zero });
    const previous = try brush.field("gradient");
    const radial = try self.native(.@"Gradient.radial", &.{ dest, num(40), .{ .table = &stops } });
    try self.set(brush, "gradient", radial);
    _ = try self.native(.drawPath, &.{ .renderer, path, brush });
    const draws = self.finishPaths();
    try std.testing.expect(!previous.gradient.radial and !draws[0].gradient.radial and draws[1].gradient.radial);
    try std.testing.expectEqual(Point{ 70, 10 }, draws[1].gradient.end);
    try std.testing.expectEqual(dest.vector, draws[0].commands[1].cubic[2]);
    try std.testing.expectEqual(@as(f64, 127.0 / 255.0), self.strokes.items[0].gradient.stops[3]);
}

test "per-frame uploads are reusable and cannot escape to persistent state" {
    var bytes: [1024]u8 = undefined;
    var self = Instance{
        .memory = &bytes,
        .heap = std.heap.FixedBufferAllocator.init(bytes[0..512]),
        .scratch = std.heap.FixedBufferAllocator.init(bytes[512..]),
        .in_frame = true,
    };
    var state = Table{};
    var local = Table{ .temporary = true };
    try std.testing.expectError(error.Unsupported, self.writeAllocator(&state, .{ .table = &local }));
    for (0..1000) |i| {
        self.scratch.?.reset();
        const upload = try self.gpuNative(.@"buffer.create", &.{num(16)});
        _ = try self.gpuNative(.@"buffer.writef32", &.{ upload, num(4), num(@floatFromInt(i)) });
        try std.testing.expectError(error.Unsupported, self.writeAllocator(&state, upload));
        try std.testing.expectEqual(@as(usize, 0), self.heap.end_index);
    }
}

test "bare and explicit shader arguments resolve the requested stage" {
    const module = gpu.Shader{ .name = "color", .metallib = "", .entries = "\x01\x01\x00a\x02\x00f1\x01\x01\x00b\x02\x00f2" };
    const bare = Value{ .shader = &module };
    try std.testing.expectEqualStrings("f1", (try Instance.stage(bare, 1)).entry);
    try std.testing.expectError(error.Unsupported, Instance.stage(bare, 0));
    var desc = Table{};
    defer desc.fields.deinit(std.testing.allocator);
    try desc.fields.put(std.testing.allocator, "module", bare);
    try desc.fields.put(std.testing.allocator, "entryPoint", .{ .string = "b" });
    try std.testing.expectEqualStrings("f2", (try Instance.stage(.{ .table = &desc }, 1)).entry);
}

pub fn packColor(rgba: [4]f64) f64 {
    var result: u32 = 0;
    for (rgba, [_]u5{ 16, 8, 0, 24 }) |channel, shift| {
        const v: u32 = @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
        result |= v << shift;
    }
    return @floatFromInt(result);
}

test "authored input changes wake callbacks without overwriting local writes on every tick" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.newTable();
    try s.bind(.{ .name = "blue", .value = 1 });
    try s.set(s.state, "blue", num(0));
    s.dirty = false;
    s.active = false;
    try s.inputChanged("blue", 1);
    try std.testing.expect(!s.dirty and !s.active);
    try std.testing.expectEqual(0, try (try s.state.field("blue")).n());
    try s.inputChanged("blue", 0.5);
    try std.testing.expect(s.dirty and s.active);
    try std.testing.expectEqual(0.5, try (try s.state.field("blue")).n());
    try std.testing.expectEqual(0x80FF4000, packColor(.{ 1, 0.25, 0, 0.5 }));
}

test "a source view requires a completed child frame" {
    var bytes: [4096]u8 = undefined;
    var s = Instance{ .memory = &bytes, .heap = std.heap.FixedBufferAllocator.init(&bytes) };
    const child = try s.gpuNative(.instance, &.{.{ .artboard = .{ 175, 175 } }});
    try s.set(child, "frameOrigin", .{ .boolean = true });
    _ = try s.gpuNative(.advance, &.{ child, num(0.4) });
    try std.testing.expectEqual(12, s.source.ticks);
    const desc = try s.newTable();
    try s.set(desc, "clearColor", num(0));
    const renderer = try s.gpuNative(.beginFrame, &.{ .source_canvas, desc });
    _ = try s.gpuNative(.save, &.{renderer});
    try std.testing.expectError(error.Unsupported, s.gpuNative(.view, &.{.source_image}));
    try std.testing.expectError(error.Unsupported, s.gpuNative(.restore, &.{renderer}));
    _ = try s.gpuNative(.draw, &.{ child, renderer });
    _ = try s.gpuNative(.restore, &.{renderer});
    _ = try s.gpuNative(.endFrame, &.{.source_canvas});
    try std.testing.expect(try s.gpuNative(.view, &.{.source_image}) == .view);
}

test "drawPath retains independent transforms and paint across multiple contours and frames" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    const path = try s.native(.@"Path.new", &.{});
    const desc = try s.newTable();
    try s.set(desc, "color", num(0x80ff0010));
    const paint = try s.native(.@"Paint.with", &.{desc});
    try s.set(desc, "color", num(0));
    const origin = Value{ .vector = .{ 3, 6 } };
    const end = Value{ .vector = .{ 12, 18 } };
    const translation = try s.native(.@"Mat2D.withTranslation", &.{origin});
    const scale = try s.native(.@"Mat2D.withScale", &.{num(2)});
    var used: usize = 0;
    for (0..120) |i| {
        s.beginPaths();
        _ = try s.native(.reset, &.{path});
        try s.set(paint, "style", .{ .string = "fill" });
        try s.set(paint, "feather", num(15));
        _ = try s.native(.drawPath, &.{ .renderer, path, paint });
        _ = try s.native(.moveTo, &.{ path, origin });
        _ = try s.native(.lineTo, &.{ path, end });
        _ = try s.native(.close, &.{path});
        _ = try s.native(.close, &.{path});
        _ = try s.native(.quadTo, &.{ path, end, origin });
        _ = try s.native(.save, &.{Value.renderer});
        _ = try s.native(.transform, &.{ .renderer, scale });
        _ = try s.native(.transform, &.{ .renderer, translation });
        _ = try s.native(.drawPath, &.{ .renderer, path, paint });
        _ = try s.native(.restore, &.{Value.renderer});
        try s.set(paint, "style", .{ .string = "stroke" });
        try s.set(paint, "feather", num(0));
        try s.set(paint, "cap", .{ .string = "square" });
        try s.set(paint, "join", .{ .string = "bevel" });
        _ = try s.native(.drawPath, &.{ .renderer, path, paint });
        const draws = s.finishPaths();
        try std.testing.expectEqual(3, draws.len);
        try std.testing.expectEqual(0, draws[0].commands.len);
        try std.testing.expectEqual(0x80ff0010, draws[1].color);
        try std.testing.expectEqual(15, draws[1].feather);
        try std.testing.expectEqual(0, draws[2].feather);
        try std.testing.expect(!draws[1].stroke and draws[2].stroke);
        try std.testing.expectEqual(Transform{ 2, 0, 0, 2, 6, 12 }, draws[1].transform);
        try std.testing.expectEqual(identity, draws[2].transform);
        try std.testing.expect(draws[2].cap == .square and draws[2].join == .bevel);
        const commands = draws[1].commands;
        try std.testing.expectEqual(5, commands.len);
        try std.testing.expect(commands[2] == .close);
        try std.testing.expectEqual(origin.vector, commands[3].move);
        try std.testing.expectEqual([3]Point{ .{ 9, 14 }, .{ 9, 14 }, origin.vector }, commands[4].cubic);
        if (i == 0) used = s.heap.end_index;
        try std.testing.expectEqual(used, s.heap.end_index);
    }
    try std.testing.expectError(error.Invalid, s.native(.restore, &.{Value.renderer}));
}

test "table.insert appends after the logical length, reuses trailing nil slots, and rejects wrong arity and scratch escapes" {
    var bytes: [1024]u8 = undefined;
    var self = Instance{
        .memory = &bytes,
        .heap = std.heap.FixedBufferAllocator.init(bytes[0..512]),
        .scratch = std.heap.FixedBufferAllocator.init(bytes[512..]),
        .in_frame = true,
    };
    var list = Table{};
    const t = Value{ .table = &list };
    _ = try self.native(.@"table.insert", &.{ t, num(1) });
    _ = try self.native(.@"table.insert", &.{ t, num(2) });
    try std.testing.expectEqual(@as(f64, 1), try (try t.get(1)).n());
    try std.testing.expectEqual(@as(f64, 2), try (try t.get(2)).n());
    try std.testing.expectEqual(@as(f64, 2), try (try t.length()).n());
    try self.put(t, 2, .nil);
    _ = try self.native(.@"table.insert", &.{ t, num(3) });
    try std.testing.expectEqual(@as(f64, 3), try (try t.get(2)).n());
    try std.testing.expectEqual(Value.nil, try t.get(3));
    try std.testing.expectEqual(@as(f64, 2), try (try t.length()).n());
    try std.testing.expectError(error.Unsupported, self.native(.@"table.insert", &.{t}));
    try std.testing.expectError(error.Unsupported, self.native(.@"table.insert", &.{ t, num(4), num(5) }));
    const upload = try self.gpuNative(.@"buffer.create", &.{num(16)});
    try std.testing.expectError(error.Unsupported, self.native(.@"table.insert", &.{ t, upload }));
    try std.testing.expectEqual(@as(f64, 2), try (try t.length()).n());
}

test "script children enter independently and draw immutable poses without growing each frame" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    const board = Value{ .artboard = .{ 30, 20 } };
    const first = try s.native(.instance, &.{board});
    const second = try s.native(.instance, &.{board});
    try std.testing.expect(first.child != second.child);
    s.beginPaths();
    _ = try s.native(.advance, &.{ first, num(0) });
    _ = try s.native(.draw, &.{ first, .renderer });
    try std.testing.expectEqual(0, s.placements.items.len);
    _ = try s.native(.advance, &.{ first, num(0.1) });
    _ = try s.native(.advance, &.{ first, num(0.5) });
    _ = try s.native(.advance, &.{ second, num(0.25) });
    var used: usize = 0;
    for (0..100) |i| {
        s.beginPaths();
        _ = try s.native(.save, &.{.renderer});
        _ = try s.native(.transform, &.{ .renderer, .{ .translation = .{ 20, 11 } } });
        _ = try s.native(.draw, &.{ first, .renderer });
        _ = try s.native(.restore, &.{.renderer});
        _ = try s.native(.draw, &.{ second, .renderer });
        _ = try s.native(.advance, &.{ first, num(0.5) });
        const poses = s.placements.items;
        try std.testing.expectEqual(2, poses.len);
        try std.testing.expectEqual(@as(f64, @floatFromInt(15 * (i + 1))), poses[0].ticks);
        try std.testing.expectEqual(20, poses[0].transform[4]);
        try std.testing.expectEqual(0, poses[1].ticks);
        try std.testing.expectEqual(identity, poses[1].transform);
        if (i == 0) used = s.heap.end_index;
        try std.testing.expectEqual(used, s.heap.end_index);
    }
    try s.set(first, "frameOrigin", .{ .boolean = true });
    try std.testing.expectError(error.Unsupported, s.native(.draw, &.{ first, .renderer }));
}

test "local artboard writes preserve existing instances and reuse draw storage" {
    const boards = comptime [_]BackgroundBoard{
        .{ .id = 1, .name = "left", .size = .{ 13, 17 }, .color = 0xff224466 },
        .{ .id = 2, .name = "right", .size = .{ 29, 37 }, .color = 0x88ff9900 },
    };
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.newTable();
    try s.bind(.{ .name = "panel", .board = &boards[0] });
    const old = try s.native(.instance, &.{try s.state.field("panel")});
    s.dirty = false;
    s.active = false;
    try s.selectBoard("panel", &boards, "left");
    try std.testing.expect(!s.dirty and !s.active);
    try s.selectBoard("panel", &boards, "right");
    try std.testing.expect(s.dirty and s.active);
    try std.testing.expectError(error.Unsupported, s.selectBoard("panel", &boards, "unknown"));
    _ = try s.native(.draw, &.{ old, .renderer });
    try std.testing.expectEqual(0, s.placements.items.len);
    _ = try s.native(.advance, &.{ old, num(0) });
    s.drawing = true;
    var used: usize = 0;
    for (0..1000) |i| {
        s.beginPaths();
        const fresh = try s.native(.instance, &.{try s.state.field("panel")});
        _ = try s.native(.advance, &.{ fresh, num(0) });
        _ = try s.native(.draw, &.{ old, .renderer });
        _ = try s.native(.draw, &.{ fresh, .renderer });
        try std.testing.expectEqual(1, s.placements.items[0].board.?.id);
        try std.testing.expectEqual(2, s.placements.items[1].board.?.id);
        try std.testing.expectEqual(29, try (try fresh.field("width")).n());
        if (i == 0) used = s.heap.end_index;
        try std.testing.expectEqual(used, s.heap.end_index);
    }
}

test "Data looks up the first schema and constructs independent string properties" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.models = &.{
        .{ .name = "Chip", .strings = &.{"label"} },
        .{ .name = "Chip", .strings = &.{"other"} },
        .{ .name = "Mixed", .strings = &.{}, .supported = false },
    };
    const data = Value{ .data = s.models };
    try std.testing.expect((try data.field("Unknown")) == .nil);
    try std.testing.expectError(error.Invalid, s.construct("Unknown"));
    try std.testing.expectError(error.Unsupported, s.construct("Mixed"));
    try std.testing.expectEqualStrings("function", (try (try data.field("Chip")).field("new")).typeName());
    const first = try s.construct("Chip");
    const second = try s.construct("Chip");
    const key = Value{ .string = "label" };
    const a = try s.native(.getString, &.{ first, key });
    const b = try s.native(.getString, &.{ second, key });
    try s.set(a, "value", .{ .string = "constructed" });
    try std.testing.expectEqualStrings("constructed", try (try a.field("value")).str());
    try std.testing.expectEqualStrings("", try (try b.field("value")).str());
    try std.testing.expect((try s.native(.getString, &.{ first, .{ .string = "other" } })) == .nil);
    try std.testing.expectError(error.Unsupported, s.native(.@"string.format", &.{ .{ .string = "%q" }, key }));
}

test "clockwise input reverses segment order and swaps cubic handles before the effect" {
    var commands = [_]Command{
        .{ .move = .{ 0, 0 } },
        .{ .line = .{ 1, 2 } },
        .{ .cubic = .{ .{ 3, 4 }, .{ 5, 6 }, .{ 7, 8 } } },
        .close,
    };
    reverseContour(&commands);
    try std.testing.expectEqual(Point{ 7, 8 }, commands[0].move);
    try std.testing.expectEqual([3]Point{ .{ 5, 6 }, .{ 3, 4 }, .{ 1, 2 } }, commands[1].cubic);
    try std.testing.expectEqual(Point{ 0, 0 }, commands[2].line);
    try std.testing.expect(commands[3] == .close);
}

test "path providers snapshot a shared mutable result and chain indexed PathData" {
    const Script = struct {
        fn update(s: *Instance, args: []const Value) Err!Value {
            const path = args[0];
            const data = args[1];
            const paint = try args[2].field("paint");
            if (!eq(try (try paint.field("style")).str(), "fill")) return error.Invalid;
            if ((try data.length()).number != 3) return error.Invalid;
            const cubic = try data.get(2);
            if (!eq(try (try cubic.field("type")).str(), "cubicTo")) return error.Invalid;
            _ = try s.native(.reset, &.{path});
            _ = try s.native(.moveTo, &.{ path, try (try data.get(1)).get(1) });
            _ = try s.native(.cubicTo, &.{ path, try cubic.get(2), try cubic.get(1), try cubic.get(3) });
            _ = try s.native(.close, &.{path});
            return path;
        }
        fn identity(_: *Instance, args: []const Value) Err!Value {
            return args[1];
        }
    };
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.native(.@"Path.new", &.{});
    const commands = [_]Command{
        .{ .move = .{ 0, 0 } },
        .{ .cubic = .{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } } },
        .close,
    };
    const first = try s.applyPath(0, &commands, .{}, Script.update);
    const second = try s.applyPath(1, first, .{}, Script.update);
    try std.testing.expectEqual(Point{ 3, 4 }, first[1].cubic[0]);
    try std.testing.expectEqualDeep(@as([]const Command, &commands), second);
    const third = try s.applyPath(2, first, .{}, Script.identity);
    try std.testing.expectEqualDeep(first, third);
    try std.testing.expect(first.ptr != third.ptr);
    _ = try s.applyPath(0, second, .{}, Script.update);
    const used = s.heap.end_index;
    for (0..100) |_| {
        s.paint_dirty = true;
        _ = try s.applyPath(0, second, .{}, Script.update);
        _ = try s.applyPath(1, first, .{}, Script.update);
    }
    try std.testing.expectEqual(used, s.heap.end_index);
}

pub const Cut = struct {
    start: f64 = 0,
    end: f64 = 1,
    offset: f64,
    mode: f64 = 1,
    fill: bool = false,
    dash: ?[]const f64 = null,
    percent: bool = false,
};

// Only intermediate cuts need command buffers. The caller owns a per-chain
// arena until the final scripted provider has snapshotted its result.
pub fn cutPath(comptime trim: type, alloc: Alloc, source: []const Command, cut: Cut) ![]const Command {
    const verbs = try alloc.alloc(u8, source.len);
    var pts = std.ArrayList(trim.V2).empty;
    for (source, verbs) |cmd, *verb| {
        verb.* = switch (cmd) {
            .move => 0,
            .line => 1,
            .cubic => 4,
            .close => 5,
        };
        const points: []const Point = switch (cmd) {
            .move => |p| &.{p},
            .line => |p| &.{p},
            .cubic => |*c| c,
            .close => continue,
        };
        for (points) |p| try pts.append(alloc, .{ .x = @floatCast(p[0]), .y = @floatCast(p[1]) });
    }
    var outV = std.ArrayList(u8).empty;
    var outP = std.ArrayList(trim.V2).empty;
    trim.trim_event.handler(&.{ .request = .{
        .dash = cut.dash,
        .dashOffsetPercent = cut.percent,
        .verbs = verbs,
        .pts = pts.items,
        .start = @floatCast(cut.start),
        .end = @floatCast(cut.end),
        .offset = @floatCast(cut.offset),
        .sync = @floor(cut.mode) == 2,
        .fill = cut.fill,
        .allocator = alloc,
        .outV = &outV,
        .outP = &outP,
    } });
    const result = try alloc.alloc(Command, outV.items.len);
    var i: usize = 0;
    for (outV.items, result) |verb, *cmd| {
        const p = outP.items[i..];
        cmd.* = switch (verb) {
            0 => .{ .move = .{ p[0].x, p[0].y } },
            1 => .{ .line = .{ p[0].x, p[0].y } },
            4 => .{ .cubic = .{ .{ p[0].x, p[0].y }, .{ p[1].x, p[1].y }, .{ p[2].x, p[2].y } } },
            5 => .close,
            else => unreachable,
        };
        i += switch (verb) {
            4 => @as(usize, 3),
            5 => 0,
            else => 1,
        };
    }
    return result;
}

test "compose repeater transforms and append PathData without retaining update paths" {
    const Script = struct {
        fn update(s: *Instance, args: []const Value) Err!Value {
            const dest = try s.native(.@"Path.new", &.{});
            const unit = try s.native(.@"Mat2D.identity", &.{});
            const t = try s.native(.@"Mat2D.withTranslation", &.{ num(2), num(3) });
            const r = try s.native(.@"Mat2D.withRotation", &.{num(std.math.pi / 2.0)});
            const scale = try s.native(.@"Mat2D.withScale", &.{try s.native(.@"math.pow", &.{ num(2), num(2) })});
            const m = try scale.multiply(try r.multiply(try t.multiply(unit)));
            _ = try s.native(.add, &.{ dest, args[1], m });
            return dest;
        }
    };
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = .nil;
    const src = [_]Command{ .{ .move = .{ 0, 0 } }, .{ .cubic = .{ .{ 1, 2 }, .{ 3, 4 }, .{ 5, 6 } } }, .{ .line = .{ 7, 8 } }, .close };
    const first = try s.applyPath(0, &src, .{}, Script.update);
    const second = try s.applyPath(1, first, .{}, Script.update);
    try std.testing.expect(first.ptr != second.ptr);
    const expected = [_]Point{ .{ -12, 8 }, .{ -20, 12 }, .{ -28, 20 }, .{ -36, 28 }, .{ -44, 36 }, .{ -44, -40 } };
    const actual = [_]Point{ first[0].move, first[1].cubic[0], first[1].cubic[1], first[1].cubic[2], first[2].line, second[0].move };
    for (expected, actual) |want, got| for (want, got) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-10);
    try std.testing.expect(first[3] == .close);
    const used = s.heap.end_index;
    for (0..100) |_| {
        s.paint_dirty = true;
        _ = try s.applyPath(0, &src, .{}, Script.update);
    }
    try std.testing.expectEqual(used, s.heap.end_index);
    const saved = s.update_paths.items[0];
    s.state = try s.newTable();
    try s.set(s.state, "saved", .{ .path = saved });
    s.paint_dirty = true;
    _ = try s.applyPath(0, &.{}, .{}, Script.update);
    try std.testing.expect(saved != s.update_paths.items[0]);
    try std.testing.expectEqual(src.len, saved.commands.items.len);
    try std.testing.expectEqual(@as(f64, -6), (try num(2).multiply(num(-3))).number);
}

// Clip pushes synchronously consume the two packed slices. Reuse their
// storage on the next push, independent of the paint's cached commands.
pub const ClipBuffer = struct {
    verbs: std.ArrayList(f64) = .empty,
    pts: std.ArrayList(f64) = .empty,
    pub fn reset(self: *ClipBuffer) void {
        self.verbs.clearRetainingCapacity();
        self.pts.clearRetainingCapacity();
    }
    pub fn deinit(self: *ClipBuffer) void {
        self.verbs.deinit(std.heap.page_allocator);
        self.pts.deinit(std.heap.page_allocator);
    }
    pub fn append(self: *ClipBuffer, m: Transform, commands: []const Command) Err!void {
        const a = std.heap.page_allocator;
        for (commands) |*cmd| {
            try self.verbs.append(a, switch (cmd.*) {
                .move => 0,
                .line => 1,
                .cubic => 4,
                .close => 5,
            });
            const pts: []const Point = switch (cmd.*) {
                .move => |p| &.{p},
                .line => |p| &.{p},
                .cubic => |*c| c,
                .close => continue,
            };
            for (pts) |p| try self.pts.appendSlice(a, &mapPoint(m, p));
        }
    }
};

test "whole path measure owns all contours and samples independently of iteration" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.newTable();
    const p = try s.native(.@"Path.new", &.{});
    const empty = try s.native(.measure, &.{p});
    try std.testing.expect(empty == .measure);
    try std.testing.expectEqual(@as(f64, 0), (try empty.field("length")).number);
    try std.testing.expect(!(try empty.field("isClosed")).boolean);
    try std.testing.expectEqual(Point{ 0, 0 }, (try s.native(.positionAndTangent, &.{ empty, num(1) })).vector);
    try std.testing.expectEqual(Point{ 0, 0 }, s.results[0].vector);
    const a = s.heap.allocator();
    try p.path.append(a, .{ .move = .{ 0, 0 } });
    try p.path.append(a, .{ .line = .{ 3, 0 } });
    try p.path.append(a, .close);
    const closed = try s.native(.measure, &.{p});
    try std.testing.expect((try closed.field("isClosed")).boolean);
    try p.path.append(a, .{ .move = .{ 10, 0 } });
    try p.path.append(a, .{ .line = .{ 10, 4 } });
    const first = try s.native(.contours, &.{p});
    const whole = try s.native(.measure, &.{Value{ .path_data = &p.path.commands }});
    try std.testing.expectEqual(@as(f64, 10), (try whole.field("length")).number);
    try std.testing.expect(!(try whole.field("isClosed")).boolean);
    try std.testing.expectError(error.Unsupported, whole.field("next"));
    try std.testing.expectEqual(Point{ 0, 0 }, (try s.native(.positionAndTangent, &.{ whole, num(6) })).vector);
    try std.testing.expectEqual(Point{ -1, 0 }, s.results[0].vector);
    try std.testing.expectEqual(Point{ 10, 2 }, (try s.native(.positionAndTangent, &.{ whole, num(8) })).vector);
    try std.testing.expectEqual(Point{ 0, 1 }, s.results[0].vector);
    try std.testing.expectEqual(Point{ 8, 2 }, (try s.native(.warp, &.{ whole, Value{ .vector = .{ 8, 2 } } })).vector);
    try std.testing.expectEqual(@as(f64, 4), (try (try first.field("next")).field("length")).number);
    try std.testing.expect(try first.field("next") == .nil);
    try s.set(s.state, "saved", whole);
    _ = try s.native(.reset, &.{p});
    for (0..100) |_| {
        s.begin();
        for (0..4) |_| _ = try s.native(.measure, &.{p});
    }
    try std.testing.expectEqual(4, s.measures.items.len);
    const saved = try s.state.field("saved");
    try std.testing.expectEqual(Point{ 10, 4 }, (try s.native(.positionAndTangent, &.{ saved, num(20) })).vector);
    try std.testing.expectEqual(@as(f64, 10), (try saved.field("length")).number);
}

test "contours skip empty paths, retain geometry and share a terminating iterator" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.newTable();
    const p = try s.native(.@"Path.new", &.{});
    try std.testing.expect(try s.native(.contours, &.{p}) == .nil);
    const a = s.heap.allocator();
    for ([_]Command{
        .{ .move = .{ 0, 0 } }, .{ .line = .{ 0, 0 } },                                 .close,
        .{ .move = .{ 1, 2 } }, .{ .line = .{ 4, 6 } },                                 .close,
        .{ .move = .{ 0, 0 } }, .{ .cubic = .{ .{ 0, 10 }, .{ 10, 10 }, .{ 10, 0 } } },
    }) |cmd| try p.path.append(a, cmd);
    const first = try s.native(.contours, &.{p});
    try std.testing.expect((try first.field("isClosed")).boolean);
    try std.testing.expectEqual(@as(f64, 10), (try first.field("length")).number);
    try s.set(s.state, "saved", first);
    _ = try s.native(.reset, &.{p});
    s.begin();
    try std.testing.expect(try s.native(.contours, &.{p}) == .nil);
    const saved = try s.state.field("saved");
    const pos = try s.native(.positionAndTangent, &.{ saved, num(7.5) });
    try std.testing.expectEqual(Point{ 2.5, 4 }, pos.vector);
    try std.testing.expectApproxEqAbs(@as(f64, -0.6), s.results[0].vector[0], 1e-6);
    try std.testing.expectApproxEqAbs(@as(f64, -0.8), s.results[0].vector[1], 1e-6);
    const second = try saved.field("next");
    try std.testing.expect(!(try second.field("isClosed")).boolean);
    const mid = try s.native(.positionAndTangent, &.{ second, num((try second.field("length")).number / 2) });
    try std.testing.expectApproxEqAbs(@as(f64, 5), mid.vector[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 7.5), mid.vector[1], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f64, 1), s.results[0].vector[0], 1e-5);
    try std.testing.expectEqual(Point{ 0, 0 }, (try s.native(.positionAndTangent, &.{ second, num(-1) })).vector);
    try std.testing.expectEqual(Point{ 10, 0 }, (try s.native(.positionAndTangent, &.{ second, num(100) })).vector);
    try std.testing.expect(try first.field("next") == .nil and try second.field("next") == .nil);
}

test "wave vector arithmetic and repeated contour updates stay bounded" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    const v = Value{ .vector = .{ -2, 3 } };
    try std.testing.expectEqual(Point{ -1, 1.5 }, (try v.add(try v.multiply(num(-0.5)))).vector);
    try std.testing.expectEqual(@as(f64, 5), (try num(2).add(num(3))).number);
    try std.testing.expectError(error.Invalid, v.add(num(3)));
    const p = try s.native(.@"Path.new", &.{});
    try p.path.append(s.heap.allocator(), .{ .move = .{ 0, 0 } });
    try p.path.append(s.heap.allocator(), .{ .line = .{ 2, 0 } });
    var size: usize = 0;
    for (0..100) |i| {
        s.begin();
        _ = try s.native(.contours, &.{p});
        if (i == 0) size = s.heap.end_index;
        try std.testing.expectEqual(size, s.heap.end_index);
    }
}

test "script inputs override constructor defaults and modulo follows the divisor" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    s.state = try s.newTable();
    try s.set(s.state, "sharp", .{ .boolean = true });
    try s.bind(.{ .name = "sharp", .boolean = false });
    try std.testing.expect(!(try s.state.field("sharp")).truth());
    try std.testing.expectEqual(@as(f64, 5.5), (try num(-0.5).modulo(num(6))).number);
    try std.testing.expectEqual(@as(f64, -2), (try num(4).modulo(num(-6))).number);
    try std.testing.expectError(error.Invalid, num(1).modulo(num(0)));
}

test "extract appends clipped spans across corners and preserves cubic commands" {
    const s = try Instance.create(&.{}, 0);
    defer s.destroy();
    const src = try s.native(.@"Path.new", &.{});
    const dst = try s.native(.@"Path.new", &.{});
    for ([_]Command{
        .{ .move = .{ 0, 0 } }, .{ .line = .{ 10, 0 } },                                .{ .line = .{ 10, 10 } },
        .{ .move = .{ 0, 0 } }, .{ .cubic = .{ .{ 0, 10 }, .{ 10, 10 }, .{ 10, 0 } } },
    }) |cmd| try src.path.append(s.heap.allocator(), cmd);
    const first = try s.native(.contours, &.{src});
    _ = try s.native(.extract, &.{ first, num(-5), num(10), dst });
    _ = try s.native(.extract, &.{ first, num(10), num(30), dst, Value{ .boolean = false } });
    _ = try s.native(.extract, &.{ first, num(8), num(8), dst });
    _ = try s.native(.extract, &.{ first, num(9), num(11), dst });
    const cmds = dst.path.commands.items;
    try std.testing.expectEqual(6, cmds.len);
    try std.testing.expectEqual(Point{ 0, 0 }, cmds[0].move);
    try std.testing.expectEqual(Point{ 10, 0 }, cmds[1].line);
    try std.testing.expectEqual(Point{ 10, 10 }, cmds[2].line);
    try std.testing.expectEqual(Point{ 9, 0 }, cmds[3].move);
    try std.testing.expectEqual(Point{ 10, 0 }, cmds[4].line);
    try std.testing.expectEqual(Point{ 10, 1 }, cmds[5].line);
    const second = try first.field("next");
    const half = num((try second.field("length")).number / 2);
    _ = try s.native(.extract, &.{ second, num(0), half, dst });
    try std.testing.expectEqual(8, dst.path.commands.items.len);
    const c = dst.path.commands.items[7].cubic;
    for (c, [3]Point{ .{ 0, 5 }, .{ 2.5, 7.5 }, .{ 5, 7.5 } }) |actual, expected| {
        for (actual, expected) |x, y| try std.testing.expectApproxEqAbs(y, x, 0.0001);
    }
}

test "local polygon round trip selects the outgoing tangent after a scale ULP" {
    const Key = struct { frame: f64, value: f64 };
    const keys = [_]Key{ .{ .frame = 0, .value = 1 }, .{ .frame = 30, .value = 0.5 } };
    const source = [_]Command{
        .{ .move = .{ -0.000004196293, -96 } },
        .{ .line = .{ 91.30143, -29.665632 } },
        .{ .line = .{ 56.427383, 77.665634 } },
        .{ .line = .{ -56.427376, 77.665634 } },
        .{ .line = .{ -91.30143, -29.66563 } },
        .close,
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var measure = Measure{};
    for ([_]f32{ 0.1, 0.09999931 }, [_]usize{ 2, 3 }) |seconds, edge| {
        var commands = source;
        composePolygonSource(&commands, .{ 357, 369.5 }, seconds, &keys);
        try measure.build(arena.allocator(), &commands);
        const contour = measure.next().contour;
        const sample = @as(f64, contour.length()) / 70 * 42;
        try std.testing.expectEqual(edge, contour.locate(sample).index);
    }
}

test "local polygon source respects intermediate keys and singular scale" {
    const Key = struct { frame: f64, value: f64 };
    const keys = [_]Key{ .{ .frame = 0, .value = 1 }, .{ .frame = 15, .value = 0 }, .{ .frame = 30, .value = 1 } };
    var commands = [_]Command{ .{ .move = .{ 4, 3 } }, .{ .cubic = .{ .{ 1, 2 }, .{ 2, 3 }, .{ 3, 4 } } }, .close };
    composePolygonSource(&commands, .{ 9, -1 }, 0.5, &keys);
    try std.testing.expectEqual(Point{ 9, -1 }, commands[0].move);
    for (commands[1].cubic) |pt| try std.testing.expectEqual(Point{ 9, -1 }, pt);
    try std.testing.expect(commands[2] == .close);
}
