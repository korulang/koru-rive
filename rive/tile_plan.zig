// Immutable mask producers with ordered consumers. Host prepares edges only.
const std = @import("std");
const sw = @import("sw_raster.zig");
const Alloc = std.mem.Allocator;
const Image = @import("sw_image.zig");

// Single-entry cache owned by the tile history. Compare the
// complete URI, including for callers that reuse a mutable byte buffer.
// Borrow the first cached image until submission. Eviction flushes its
// bytes into the frame before freeing them. Metal owns its own copy.
const CachedImage = struct { uri: []const u8, image: Image };
var cached: ?CachedImage = null;

var image_version: u64 = 0;

pub fn tileImage(plan: *Plan, tmp: Alloc, uri: []const u8) !Image {
    if (plan.history.cached) |entry| if (std.mem.eql(u8, entry.uri, uri)) return entry.image;
    var image = try Image.decode(tmp, uri);
    if (uri.len + image.pixels.len > 16 * 1024 * 1024) return image;
    const a = std.heap.page_allocator;
    const key = a.dupe(u8, uri) catch return image;
    image.pixels = a.dupe(u8, image.pixels) catch {
        a.free(key);
        return image;
    };
    if (plan.history.cached) |old| {
        plan.materialize();
        a.free(old.uri);
        a.free(old.image.pixels);
    }
    plan.history.image_version += 1;
    plan.history.cached = .{ .uri = key, .image = image };
    return image;
}

const Span = extern struct {
    ptr: [*]const u8,
    len: usize,
    fn of(items: anytype) Span {
        const bytes = std.mem.sliceAsBytes(items);
        return .{ .ptr = bytes.ptr, .len = bytes.len };
    }
};
extern fn renderTiles(lib: Span, data: [*]const Span, info: *const [8]u32, version: u64, out: ?[*]u8, masks: ?[*]u64) void;
const Edge = [5]i32;
const Job = [6]u32;

// One closed layout per compiled renderer. Slots are stable across instances.
// Scratch occupies the first 16K mask tiles. The immutable suffix is filled
// on first demand, so initially invisible paints need no speculative work.
const scratch = 16384;
// At most 80 MiB of retained masks. Fixed producers are eligible on
// first use. Others must first hit the slot's immutable device-edge memo.
const max_retained = 40960;
const Key = struct { slot: u32, x: u32, y: u32 };
// Tile-major for locality. A retained mask index fits in 16 bits and
// zero is never a retained index. Keep the sparse map for large layouts.
fn prepare(history: *History, slots: []const Slot, tiles: usize, cols: usize) void {
    if (history.owner == slots.ptr and history.grid[0] == tiles and history.grid[1] == cols) return;
    history.grid = .{ tiles, cols };
    const len = if (slots.len * tiles <= 4 * 1024 * 1024) slots.len * tiles * 2 else 0;
    if (history.direct.len != len) {
        if (history.direct.len != 0) std.heap.page_allocator.free(history.direct);
        history.direct = std.heap.page_allocator.alloc(u16, len) catch &.{};
    }
    @memset(history.direct, 0);
    history.occupied = 0;
    history.owner = slots.ptr;
    history.retained.clearRetainingCapacity();
    history.capacity = u(@min(max_retained, slots.len * tiles));
}

// Each history owns one persistent output. Only tiles free of live
// paints on BOTH frames may keep their bytes. A departing overlay must
// redraw its old bounds even when the current stack is empty.
const keep: u32 = 1 << 31;

fn markLive(live: []bool, cols: usize, lo: [2]i32, hi: [2]i32) void {
    const x0 = @min(cols, @as(usize, @intCast(@max(lo[0], 0))) >> 16);
    const x1 = @min(cols, (@as(usize, @intCast(@max(hi[0], 0))) + 65535) >> 16);
    const rows = live.len / cols;
    const y0 = @min(rows, @as(usize, @intCast(@max(lo[1], 0))) >> 16);
    const y1 = @min(rows, (@as(usize, @intCast(@max(hi[1], 0))) + 65535) >> 16);
    for (y0..y1) |y| @memset(live[y * cols + x0 .. y * cols + x1], true);
}

const Layer = [4]u32;
const Band = struct { first: u32, count: u32 };
// Stored with the exact device geometry, never reused for a transformed
// replay. The memo arena bounds this addition to at most one 20-byte
// record per remembered software edge.
pub const PackedEdges = struct {
    edges: []const Edge,
    lo: [2]i32 = @splat(1 << 29),
    hi: [2]i32 = @splat(-(1 << 29)),

    fn init(a: Alloc, edges: []const sw.Edge) PackedEdges {
        const result = a.alloc(Edge, edges.len) catch unreachable;
        var sh = PackedEdges{ .edges = result };
        for (edges, result) |e, *dest| {
            var packed_edge: Edge = undefined;
            for (0..2) |axis| {
                if (@abs(e.a[axis]) >= 1 << 29 or @abs(e.b[axis]) >= 1 << 29) @panic("tile coordinate range");
                packed_edge[axis] = @intCast(e.a[axis]);
                packed_edge[axis + 2] = @intCast(e.b[axis]);
                sh.lo[axis] = @min(sh.lo[axis], packed_edge[axis], packed_edge[axis + 2]);
                sh.hi[axis] = @max(sh.hi[axis], packed_edge[axis], packed_edge[axis + 2]);
            }
            packed_edge[4] = e.delta;
            dest.* = packed_edge;
        }
        return sh;
    }
};

const Shape = struct {
    soft: ?u32 = null,
    edges: []const Edge,
    odd: bool,
    subtract: bool,
    parent: ?usize,
    lo: [2]i32,
    hi: [2]i32,
    tile: ?usize = null,
    job: u32 = 0,
    // Tiles are visited in row order. A producer needs only its last
    // materialized band within the current upload strip.
    band_row: ?u32 = null,
    band_strip: usize = 0,
    band: Band = undefined,
    memo_hit: bool = false,
};
const Paint = struct { shape: usize, source: Source };
const Source = extern struct {
    rgba: [4]f32,
    straight: [4]f32,
    inv: [6]f32,
    atlas: [4]u32 = @splat(0),
    kind: i32,
    mode: u32,
    amount: f32,
    opacity: f32,
    offset: u32,
    count: u32,
    width: u32,
    height: u32,
};
comptime {
    if (@sizeOf(Source) != 104) @compileError("Metal paint layout");
}

// Each compiled paint ordinal can retain one exact gradient. Coverage,
// clip stack and destination are independent of the source at pixel center.
// Keep a bounded first rectangle. A move beyond it shades normally.
const Gradient = struct {
    key: []const u8,
    kind: i32,
    mode: u32,
    rect: [4]u32 = @splat(0),
    height: u32 = 0,
};

fn cacheGradient(history: *History, i: usize, p: *Source, stops: []const [2]f32, lo: [2]i32, hi: [2]i32, w: usize, h: usize) void {
    if (p.kind < 0 or p.kind > 2 or p.count == 0 or p.count > 64) return;
    // Includes all high and low words of inverse, axis, opacity and stops.
    const key = std.mem.sliceAsBytes(stops[p.offset..][0 .. 11 + 5 * p.count]);
    const entry = &history.gradients[i];
    if (entry.* == null) {
        entry.* = .{ .key = history.gradient_store.allocator().dupe(u8, key) catch unreachable, .kind = p.kind, .mode = p.mode };
        return;
    }
    const g = &entry.*.?;
    if (g.kind != p.kind or g.mode != p.mode or !std.mem.eql(u8, key, g.key)) return;
    if (g.height == 0) {
        const x = u(@min(w, @as(usize, @intCast(@max(0, lo[0]))) >> 12));
        const y = u(@min(h, @as(usize, @intCast(@max(0, lo[1]))) >> 12));
        const width = u(@min(w, (@as(usize, @intCast(@max(0, hi[0]))) + 4095) >> 12)) - x;
        const height = u(@min(h, (@as(usize, @intCast(@max(0, hi[1]))) + 4095) >> 12)) - y;
        const pixels = width * height;
        if (pixels == 0 or pixels > 4 * 1024 * 1024 - history.gradient_pixels) return;
        g.rect = .{ x, y, width, history.gradient_pixels };
        g.height = height;
        history.gradient_pixels += pixels;
    }
    p.atlas = g.rect;
    p.height = g.height;
}

fn u(n: usize) u32 {
    return std.math.cast(u32, n) orelse @panic("tile index overflow");
}
fn append(a: Alloc, list: anytype, v: std.meta.Elem(@TypeOf(list.items))) void {
    list.append(a, v) catch unreachable;
}
pub const Slot = struct { constant: bool = false, fixed: bool = false, ordinal: usize, parent: usize, role: enum { paint, clip, subtract } };
// Start after the geometry memo warms. Freeze a leading paint sequence,
// shortening it permanently on the first changed input. Compare even
// hidden paints so a newly visible one cannot slip underneath a hit.
const Prefix = struct {
    owner: ?[*]const Slot = null,
    limit: ?u32 = null,
    key: [65536]u8 = undefined,
    used: usize = 0,

    fn accept(p: *Prefix, bytes: []const u8) bool {
        if (bytes.len > p.key.len - p.used) return false;
        const dst = p.key[p.used..][0..bytes.len];
        p.used += bytes.len;
        if (p.limit == null) @memcpy(dst, bytes) else if (!std.mem.eql(u8, dst, bytes)) return false;
        return true;
    }

    fn count(p: *Prefix, s: *Plan) u32 {
        const slots = s.layout.?;
        if (p.owner != slots.ptr) {
            p.owner = slots.ptr;
            p.limit = null;
            return 0;
        }
        p.used = 0;
        var n: u32 = 0;
        outer: for (s.paints.items) |*paint| {
            if (p.limit == n) break;
            var next: ?usize = paint.shape;
            while (next) |id| {
                const m = s.shapes.items[id];
                if (!slots[id].fixed and !m.memo_hit) break :outer;
                if (!p.accept(std.mem.asBytes(&id)) or !p.accept(&.{@intFromBool(m.odd)})) break :outer;
                next = m.parent;
            }
            const v = &paint.source;
            if (!p.accept(std.mem.asBytes(v))) break;
            if (v.kind == 3) {
                if (s.borrowed == null or !p.accept(std.mem.asBytes(&s.history.image_version))) break;
            } else if (v.kind >= 0) {
                if (!p.accept(std.mem.sliceAsBytes(s.stops.items[v.offset..][0 .. 11 + 5 * v.count]))) break;
            }
            n += 1;
        }
        p.limit = n;
        return n;
    }
};

// CPU cache indices and their Metal backing must have the same lifetime.
pub const History = struct {
    cached: ?CachedImage = null,
    image_version: u64 = 0,
    sources: sw.Sources = .{ .alloc = std.heap.page_allocator },
    geometry: sw.GeometryStore = .{},
    retained: std.AutoHashMapUnmanaged(Key, u32) = .empty,
    capacity: u32 = 0,
    owner: ?[*]const Slot = null,
    direct: []u16 = &.{},
    occupied: u32 = 0,
    grid: [2]usize = .{ 0, 0 },
    previous: []bool = &.{},
    previous_layout: ?[*]const Slot = null,
    previous_size: [2]usize = .{ 0, 0 },
    gradients: []?Gradient = &.{},
    gradient_store: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator),
    gradient_pixels: u32 = 0,
    gradient_owner: ?[*]const Slot = null,
    prefix: Prefix = .{},

    pub fn deinit(self: *History) void {
        const a = std.heap.page_allocator;
        if (self.cached) |entry| {
            a.free(entry.uri);
            a.free(entry.image.pixels);
        }
        var images = self.sources.images.valueIterator();
        while (images.next()) |im| a.free(im.pixels);
        self.sources.images.deinit(a);
        self.retained.deinit(a);
        a.free(self.direct);
        a.free(self.previous);
        self.gradient_store.deinit();
        self.geometry.store.deinit();
    }
};

var standalone: History = .{};

pub const Plan = struct {
    history: *History = &standalone,
    layout: ?[]const Slot = null,
    a: Alloc,
    edge_count: usize = 0,
    shapes: std.ArrayList(Shape) = .empty,
    paints: std.ArrayList(Paint) = .empty,
    stack: std.ArrayList(usize) = .empty,
    stops: std.ArrayList([2]f32) = .empty,
    texels: std.ArrayList(u8) = .empty,
    borrowed: ?[]const u8 = null,
    has_soft: bool = false,
    capture: bool = true,
    verify: bool = false,
    strip_limit: usize = 16384,
    reference: std.ArrayList([]sw.Edge) = .empty,

    fn materialize(s: *Plan) void {
        if (s.borrowed) |pixels| {
            s.texels.appendSlice(s.a, pixels) catch unreachable;
            s.borrowed = null;
        }
    }

    fn pair(s: *Plan, v: f64) void {
        const high: f32 = @floatCast(v);
        append(s.a, &s.stops, .{ high, @floatCast(v - high) });
    }

    // Only the exact, immutable device-edge entry is eligible. A replay
    // with a different matrix still needs fresh GPU membership.
    pub fn emitMemo(s: *Plan, allocator: Alloc, cache: *?PackedEdges, edges: []const sw.Edge, odd: bool, paints: anytype, subtract: bool) void {
        if (cache.* == null) cache.* = PackedEdges.init(allocator, edges);
        s.emitPacked(cache.*.?, edges, odd, paints, subtract);
        s.shapes.items[s.shapes.items.len - 1].memo_hit = true;
    }

    pub fn invalidateMemoMasks(s: *Plan) void {
        const history = s.history;
        history.owner = null;
        history.prefix.owner = null;
    }

    pub fn emit(s: *Plan, edges: []const sw.Edge, odd: bool, paints: anytype, subtract: bool) void {
        s.emitPacked(PackedEdges.init(s.a, edges), edges, odd, paints, subtract);
    }

    // Soft coverage lives in the same read-only float-pair upload as stops.
    // Its tag is disjoint from mask indices and the clip complement bit.
    pub fn emitSoft(s: *Plan, mask: []const f64, paints: anytype) void {
        s.has_soft = true;
        s.emit(&.{}, false, paints, false);
        const sh = &s.shapes.items[s.shapes.items.len - 1];
        sh.lo = @splat(0);
        sh.hi = @splat(1 << 29);
        if (s.stops.items.len + mask.len >= 1 << 30) @panic("soft mask upload too large");
        sh.soft = u(s.stops.items.len) | (1 << 30);
        for (mask) |v| s.pair(v);
    }

    fn emitPacked(s: *Plan, geometry: PackedEdges, edges: []const sw.Edge, odd: bool, paints: anytype, subtract: bool) void {
        var sh = Shape{ .edges = geometry.edges, .odd = odd, .subtract = subtract, .parent = s.stack.getLastOrNull(), .lo = geometry.lo, .hi = geometry.hi };
        if (s.layout) |slots| {
            const slot = slots[s.shapes.items.len];
            const expected: ?usize = if (slot.parent == 0) null else slot.parent - 1;
            if (expected != sh.parent or (slot.role == .paint) != (paints.len != 0) or (slot.role == .subtract) != subtract)
                std.debug.panic("tiles: coverage topology changed at verb {d}", .{slot.ordinal});
            sh.parent = expected;
        }
        s.edge_count += edges.len;
        const id = s.shapes.items.len;
        append(s.a, &s.shapes, sh);
        if (s.verify) append(s.a, &s.reference, s.a.dupe(sw.Edge, edges) catch unreachable);
        if (paints.len == 0) append(s.a, &s.stack, id);
        inline for (paints) |p| {
            const c = p.rgba;
            var src = Source{
                .rgba = .{ @floatCast(c[0] * c[3]), @floatCast(c[1] * c[3]), @floatCast(c[2] * c[3]), @floatCast(c[3]) },
                .straight = undefined,
                .inv = undefined,
                .kind = @intCast(p.kind),
                .mode = @intCast(p.mode),
                .amount = @floatCast(p.amount),
                .opacity = @floatCast(p.opacity),
                .offset = u(s.stops.items.len),
                .count = u(p.stops.len / 5),
                .width = 0,
                .height = 0,
            };
            for (&src.straight, c) |*d, v| d.* = @floatCast(v);
            for (&src.inv, p.inv) |*d, v| d.* = @floatCast(v);
            if (p.kind >= 0) {
                for (p.inv) |v| s.pair(v);
                for ([_]f64{ p.start[0], p.start[1], p.end[0], p.end[1], p.opacity }) |v| s.pair(v);
                for (p.stops) |v| s.pair(v);
            }
            if (p.texture) |im| {
                // Preserve the unsnapped inverse through texel-space mapping.
                src.width = u(im.width);
                src.height = u(im.height);
                src.opacity = @floatCast(p.opacity);
                for (p.inv, 0..) |v, k| {
                    const dim: f64 = @floatFromInt(if (k % 2 == 0) im.width else im.height);
                    src.inv[k] = @floatCast(v * dim);
                }
                src.kind = 3;
                src.count = u(im.channels);
                if (s.texels.items.len == 0 and s.history.cached != null and im.pixels.ptr == s.history.cached.?.image.pixels.ptr) {
                    s.borrowed = im.pixels;
                    src.offset = 0;
                } else {
                    s.materialize();
                    src.offset = u(s.texels.items.len);
                    s.texels.appendSlice(s.a, im.pixels) catch unreachable;
                }
            }
            append(s.a, &s.paints, .{ .shape = id, .source = src });
        }
    }

    pub fn resolve(s: *Plan, w: usize, h: usize, library: []const u8) []u8 {
        const history = s.history;
        if (s.layout) |slots| if (slots.len != s.shapes.items.len) @panic("tiles: incomplete coverage plan");
        if (s.stack.items.len != 0) @panic("unbalanced tile clips");
        const out: []u8 = if (s.capture) s.a.alloc(u8, w * h * 4) catch unreachable else &[_]u8{};
        const cols = (w + 15) / 16;
        const n = cols * ((h + 15) / 16);
        const reuse = !s.has_soft and !s.verify and s.layout != null and std.posix.getenv("SPIKE3_TILE_NO_REUSE") == null;
        if (reuse) prepare(history, s.layout.?, n, cols);
        const frozen = if (reuse and w * h <= 1024 * 1024 and std.posix.getenv("SPIKE3_TILE_NO_PREFIX") == null) history.prefix.count(s) else 0;
        var binned = std.ArrayList(Edge).empty;
        var jobs = std.ArrayList(Job).empty;
        var ids = std.ArrayList(usize).empty;
        var clips = std.ArrayList(u32).empty;
        var layers = std.ArrayList(Layer).empty;
        var offsets = std.ArrayList(u32).empty;
        const sources = s.a.alloc(Source, s.paints.items.len) catch unreachable;
        // Preserve painter order and slot identities. A positive clip can
        // only shrink a paint's bounds. A subtractive clip cannot bound it.
        const Candidate = struct { paint: usize, shape: usize, lo: [2]i32, hi: [2]i32 };
        const shade_cache = reuse and std.posix.getenv("SPIKE3_TILE_NO_ATLAS") == null;
        const reset = shade_cache and (history.gradient_owner != s.layout.?.ptr or history.gradients.len != sources.len);
        if (reset) {
            _ = history.gradient_store.reset(.free_all);
            history.gradients = history.gradient_store.allocator().alloc(?Gradient, sources.len) catch unreachable;
            @memset(history.gradients, null);
            history.gradient_pixels = 0;
            history.gradient_owner = s.layout.?.ptr;
        }
        var visible = std.ArrayList(Candidate).empty;
        for (s.paints.items, sources, 0..) |p, *v, i| {
            v.* = p.source;
            if (v.kind < 0 and v.straight[3] == 0) continue;
            if (v.kind >= 0 and v.opacity == 0) continue;
            const sh = s.shapes.items[p.shape];
            var bound = Candidate{ .paint = i, .shape = p.shape, .lo = sh.lo, .hi = sh.hi };
            var next = sh.parent;
            while (next) |id| {
                const clip = s.shapes.items[id];
                if (!clip.subtract) {
                    for (0..2) |axis| {
                        bound.lo[axis] = @max(bound.lo[axis], clip.lo[axis]);
                        bound.hi[axis] = @min(bound.hi[axis], clip.hi[axis]);
                    }
                }
                next = clip.parent;
            }
            if (bound.lo[0] < bound.hi[0] and bound.lo[1] < bound.hi[1]) {
                if (shade_cache) cacheGradient(history, i, v, s.stops.items, bound.lo, bound.hi, w, h);
                append(s.a, &visible, bound);
            }
        }
        const colors = reuse and std.posix.getenv("SPIKE3_TILE_NO_COLOR") == null;
        const live: []bool = if (colors) s.a.alloc(bool, n) catch unreachable else &[_]bool{};
        if (colors) {
            if (history.previous_layout != s.layout.?.ptr or history.previous_size[0] != w or history.previous_size[1] != h) {
                if (history.previous.len != 0) std.heap.page_allocator.free(history.previous);
                history.previous = std.heap.page_allocator.alloc(bool, n) catch unreachable;
                @memset(history.previous, true);
                history.previous_size = .{ w, h };
                history.previous_layout = s.layout.?.ptr;
            }
            @memset(live, false);
            for (visible.items) |v| {
                if (!s.layout.?[v.shape].constant) markLive(live, cols, v.lo, v.hi);
            }
        } else history.previous_layout = null;
        // The compiler fixes painter order. Filter it once per active
        // tile row and keep that order across strip boundaries.
        const RowPaint = struct { paint: u32, shape: u32, left: i32, right: i32 };
        const row = s.a.alloc(RowPaint, visible.items.len) catch unreachable;
        var last_y: ?u32 = null;
        var count: usize = 0;
        var t: usize = 0;
        var total: usize = 0;
        var refs: usize = 0;
        while (t < n) {
            const start = t;
            binned.clearRetainingCapacity();
            jobs.clearRetainingCapacity();
            ids.clearRetainingCapacity();
            clips.clearRetainingCapacity();
            layers.clearRetainingCapacity();
            offsets.clearRetainingCapacity();
            append(s.a, &offsets, 0);
            if (s.strip_limit > 16384 or s.shapes.items.len > s.strip_limit) @panic("single tile budget");
            while (t < n and jobs.items.len + s.shapes.items.len <= s.strip_limit) : (t += 1) {
                if (colors and !live[t] and !history.previous[t]) {
                    offsets.items[offsets.items.len - 1] |= keep;
                    append(s.a, &offsets, u(layers.items.len));
                    continue;
                }
                const x = u(t % cols * 16);
                const y = u(t / cols * 16);
                if (last_y != y) {
                    last_y = y;
                    count = 0;
                    for (visible.items) |v| {
                        if (v.hi[1] <= y * 4096 or v.lo[1] >= (y + 16) * 4096) continue;
                        row[count] = .{ .paint = u(v.paint), .shape = u(v.shape), .left = v.lo[0], .right = v.hi[0] };
                        count += 1;
                    }
                }
                for (row[0..count]) |sh| {
                    if (sh.right <= x * 4096 or sh.left >= (x + 16) * 4096) continue;
                    const first = u(clips.items.len);
                    var next: ?usize = sh.shape;
                    var own: u32 = undefined;
                    while (next) |id| {
                        const m = &s.shapes.items[id];
                        if (m.soft) |offset| {
                            m.job = offset;
                        } else if (m.tile != t) {
                            m.tile = t;
                            m.job = u(jobs.items.len);
                            var produce = true;
                            if (reuse and (s.layout.?[id].fixed or m.memo_hit)) {
                                const slot = 2 * u(id) + @as(u32, @intFromBool(m.odd));
                                const key = Key{ .slot = slot, .x = x, .y = y };
                                if (history.direct.len != 0) {
                                    const cell = &history.direct[t * s.shapes.items.len * 2 + slot];
                                    if (cell.* != 0) {
                                        m.job = cell.*;
                                        produce = false;
                                    } else if (history.occupied < history.capacity) {
                                        m.job = scratch + history.occupied;
                                        history.occupied += 1;
                                        cell.* = @intCast(m.job);
                                    }
                                } else if (history.retained.get(key)) |index| {
                                    m.job = index;
                                    produce = false;
                                } else if (history.retained.count() < history.capacity) {
                                    m.job = scratch + history.retained.count();
                                    history.retained.put(std.heap.page_allocator, key, m.job) catch unreachable;
                                }
                            }
                            if (produce) {
                                // A retained mask needs no edges at all. On
                                // misses include all crossings to the left,
                                // restricting only the half-open y range.
                                if (m.band_row != y or m.band_strip != start) {
                                    const top = y * 4096;
                                    const bottom = top + 65536;
                                    const first_edge = u(binned.items.len);
                                    if (m.hi[1] > top and m.lo[1] < bottom) {
                                        for (m.edges) |e| {
                                            if (e[1] < bottom and e[3] > top) append(s.a, &binned, e);
                                        }
                                    }
                                    m.band_row = y;
                                    m.band_strip = start;
                                    m.band = .{ .first = first_edge, .count = u(binned.items.len) - first_edge };
                                }
                                const band = m.band;
                                append(s.a, &jobs, .{ x, y, band.first, band.count, @intFromBool(m.odd), m.job });
                                if (s.verify) append(s.a, &ids, id);
                            }
                        }
                        if (id == sh.shape) own = m.job else append(s.a, &clips, m.job | (if (m.subtract) @as(u32, 1 << 31) else 0));
                        next = m.parent;
                    }
                    append(s.a, &layers, .{ own, first, u(clips.items.len) - first, u(sh.paint) });
                }
                append(s.a, &offsets, u(layers.items.len));
            }
            const raw = if (s.verify) s.a.alloc(u64, jobs.items.len * 256) catch unreachable else null;
            renderTiles(Span.of(library), &.{ Span.of(binned.items), Span.of(jobs.items), Span.of(clips.items), Span.of(layers.items), Span.of(sources), Span.of(offsets.items), Span.of(s.stops.items), Span.of(s.borrowed orelse s.texels.items) }, &.{ u(w), u(cols), u(start), u(h), if (history.capacity == 0) 0 else scratch + history.capacity, history.gradient_pixels, @intFromBool(reset), frozen }, if (s.borrowed != null) history.image_version else 0, if (s.capture) out.ptr else null, if (raw) |r| r.ptr else null);
            if (raw) |r| for (jobs.items, ids.items, 0..) |j, id, k| {
                sw.verifyMask(s.reference.items[id], j[0], j[1], j[4] != 0, r[256 * k ..][0..256]);
            };
            total += jobs.items.len;
            refs += layers.items.len;
        }
        if (colors) @memcpy(history.previous, live);
        if (s.capture) std.debug.print("TILES shapes={d} paints={d} edges={d} masks={d} refs={d}\n", .{ s.shapes.items.len, s.paints.items.len, s.edge_count, total, refs });
        return out;
    }
};
