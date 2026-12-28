// Immutable mask producers with ordered consumers. Host prepares edges only.
const std = @import("std");
const sw = @import("sw_raster.zig");
const Alloc = std.mem.Allocator;
const Span = extern struct {
    ptr: [*]const u8,
    len: usize,
    fn of(items: anytype) Span {
        const bytes = std.mem.sliceAsBytes(items);
        return .{ .ptr = bytes.ptr, .len = bytes.len };
    }
};
extern fn renderTiles(lib: Span, data: [*]const Span, info: *const [4]u32, out: [*]u8, masks: ?[*]u64) void;
const Edge = [5]i32;
const Job = [5]u32;
const Layer = [4]u32;
const Shape = struct {
    first: u32,
    count: u32,
    odd: bool,
    subtract: bool,
    parent: ?usize,
    lo: [2]i32,
    hi: [2]i32,
    tile: ?usize = null,
    job: u32 = 0,
};
const Paint = struct { shape: usize, source: [4]f32 };
fn u(n: usize) u32 {
    return std.math.cast(u32, n) orelse @panic("tile index overflow");
}
fn append(a: Alloc, list: anytype, v: std.meta.Elem(@TypeOf(list.items))) void {
    list.append(a, v) catch unreachable;
}
pub const Plan = struct {
    a: Alloc,
    edges: std.ArrayList(Edge) = .empty,
    shapes: std.ArrayList(Shape) = .empty,
    paints: std.ArrayList(Paint) = .empty,
    stack: std.ArrayList(usize) = .empty,
    verify: bool = false,
    reference: std.ArrayList([]sw.Edge) = .empty,

    pub fn emit(s: *Plan, edges: []const sw.Edge, odd: bool, paints: anytype, subtract: bool) void {
        var sh = Shape{ .first = u(s.edges.items.len), .count = u(edges.len), .odd = odd, .subtract = subtract, .parent = s.stack.getLastOrNull(), .lo = @splat(1 << 29), .hi = @splat(-(1 << 29)) };
        for (edges) |e| {
            var packed_edge: Edge = undefined;
            for (0..2) |axis| {
                if (@abs(e.a[axis]) >= 1 << 29 or @abs(e.b[axis]) >= 1 << 29) @panic("tile coordinate range");
                packed_edge[axis] = @intCast(e.a[axis]);
                packed_edge[axis + 2] = @intCast(e.b[axis]);
                sh.lo[axis] = @min(sh.lo[axis], packed_edge[axis], packed_edge[axis + 2]);
                sh.hi[axis] = @max(sh.hi[axis], packed_edge[axis], packed_edge[axis + 2]);
            }
            packed_edge[4] = e.delta;
            append(s.a, &s.edges, packed_edge);
        }
        const id = s.shapes.items.len;
        append(s.a, &s.shapes, sh);
        if (s.verify) append(s.a, &s.reference, s.a.dupe(sw.Edge, edges) catch unreachable);
        if (paints.len == 0) append(s.a, &s.stack, id);
        inline for (paints) |p| {
            if (p.kind != -1 or p.texture != null or p.mode != 3) @panic("unsupported tile paint");
            const c = p.rgba;
            append(s.a, &s.paints, .{ .shape = id, .source = .{ @floatCast(c[0] * c[3]), @floatCast(c[1] * c[3]), @floatCast(c[2] * c[3]), @floatCast(c[3]) } });
        }
    }

    pub fn resolve(s: *Plan, w: usize, h: usize, library: []const u8) []u8 {
        if (s.stack.items.len != 0) @panic("unbalanced tile clips");
        const out = s.a.alloc(u8, w * h * 4) catch unreachable;
        const cols = (w + 15) / 16;
        const n = cols * ((h + 15) / 16);
        var jobs = std.ArrayList(Job).empty;
        var ids = std.ArrayList(usize).empty;
        var clips = std.ArrayList(u32).empty;
        var layers = std.ArrayList(Layer).empty;
        var offsets = std.ArrayList(u32).empty;
        const sources = s.a.alloc([4]f32, s.paints.items.len) catch unreachable;
        for (s.paints.items, sources) |p, *v| v.* = p.source;
        var t: usize = 0;
        var total: usize = 0;
        var refs: usize = 0;
        while (t < n) {
            const start = t;
            jobs.clearRetainingCapacity();
            ids.clearRetainingCapacity();
            clips.clearRetainingCapacity();
            layers.clearRetainingCapacity();
            offsets.clearRetainingCapacity();
            append(s.a, &offsets, 0);
            if (s.shapes.items.len > 16384) @panic("single tile budget");
            while (t < n and jobs.items.len + s.shapes.items.len <= 16384) : (t += 1) {
                const x = u(t % cols * 16);
                const y = u(t / cols * 16);
                for (s.paints.items, 0..) |p, i| {
                    const sh = s.shapes.items[p.shape];
                    if (sh.hi[0] <= x * 4096 or sh.hi[1] <= y * 4096 or sh.lo[0] >= (x + 16) * 4096 or sh.lo[1] >= (y + 16) * 4096) continue;
                    const first = u(clips.items.len);
                    var next: ?usize = p.shape;
                    var own: u32 = undefined;
                    while (next) |id| {
                        const m = &s.shapes.items[id];
                        if (m.tile != t) {
                            m.tile = t;
                            m.job = u(jobs.items.len);
                            append(s.a, &jobs, .{ x, y, m.first, m.count, @intFromBool(m.odd) });
                            append(s.a, &ids, id);
                        }
                        if (id == p.shape) own = m.job else append(s.a, &clips, m.job | (if (m.subtract) @as(u32, 1 << 31) else 0));
                        next = m.parent;
                    }
                    append(s.a, &layers, .{ own, first, u(clips.items.len) - first, u(i) });
                }
                append(s.a, &offsets, u(layers.items.len));
            }
            const raw = if (s.verify) s.a.alloc(u64, jobs.items.len * 256) catch unreachable else null;
            renderTiles(Span.of(library), &.{ Span.of(s.edges.items), Span.of(jobs.items), Span.of(clips.items), Span.of(layers.items), Span.of(sources), Span.of(offsets.items) }, &.{ u(w), u(cols), u(start), u(h) }, out.ptr, if (raw) |r| r.ptr else null);
            if (raw) |r| for (jobs.items, ids.items, 0..) |j, id, k| {
                sw.verifyMask(s.reference.items[id], j[0], j[1], j[4] != 0, r[256 * k ..][0..256]);
            };
            total += jobs.items.len;
            refs += layers.items.len;
        }
        std.debug.print("TILES shapes={d} paints={d} edges={d} masks={d} refs={d}\n", .{ s.shapes.items.len, s.paints.items.len, s.edges.items.len, total, refs });
        return out;
    }
};
