const std = @import("std");
const Rect = [4]f32;
const Matrix = [6]f64;
fn box(r: Rect) Matrix {
    return .{ r[2], 0, 0, r[3], r[0], r[1] };
}
pub const Track = struct { collection: u8, kind: u8, value: f32, max_kind: u8 = 0, max: f32 = 0 };
pub const Cell = struct { slot: usize, col: i32 = 0, row: i32 = 0, w: usize = 1, h: usize = 1 };
fn size(kind: u8, value: f32, extent: f32) f32 {
    return switch (kind) {
        1 => value,
        2 => value * extent / 100,
        else => 0,
    };
}
fn line(v: i32, n: usize) usize {
    return if (v < 0) n -| @as(usize, @intCast(-v)) else @intCast(@max(1, v) - 1);
}
pub fn Grid(comptime nt: usize, comptime nc: usize) type {
    return struct {
        const Self = @This();
        const cap = nt + nc + 1;
        width: f32,
        height: f32,
        rtl: bool,
        gap: [2]f32,
        tracks: [nt]Track,
        cells: [nc]Cell,
        rects: [nc]Rect = @splat(.{ 0, 0, 0, 0 }),
        pub fn resize(g: *Self, w: f32, h: f32) void {
            g.width = w;
            g.height = h;
        }
        pub fn place(g: *Self, cell: Cell) bool {
            for (&g.cells) |*c| {
                if (c.slot == cell.slot) {
                    c.* = cell;
                    return true;
                }
            }
            return false;
        }
        pub fn matrix(g: *const Self, i: usize) Matrix {
            return box(g.rects[i]);
        }
        fn axis(g: *Self, dim: usize, n: usize) [cap + 1]f32 {
            var lens = [_]f32{0} ** cap;
            var weights = lens;
            const extent = if (dim == 0) g.width else g.height;
            var remaining = extent - g.gap[dim] * @as(f32, @floatFromInt(n -| 1));
            var fr: f32 = 0;
            var i: usize = 0;
            var implicit: usize = 0;
            for (g.tracks) |t| {
                if (t.collection == dim + 2) implicit += 1;
            }
            for (0..n) |k| {
                var j: usize = 0;
                var chosen: ?Track = null;
                for (g.tracks) |t| {
                    if (t.collection == dim) {
                        if (j == k) chosen = t;
                        j += 1;
                    }
                }
                if (chosen == null and implicit > 0) {
                    var skip = (k - j) % implicit;
                    for (g.tracks) |t| {
                        if (t.collection == dim + 2) {
                            if (skip == 0) {
                                chosen = t;
                                break;
                            }
                            skip -= 1;
                        }
                    }
                }
                const t = chosen orelse continue;
                const lo = size(t.kind, t.value, extent);
                lens[k] = if (t.max_kind > 0) @max(lo, size(t.max_kind - 1, t.max, extent)) else lo;
                weights[k] = if (t.max_kind == 4) t.max else if (t.kind == 3) t.value else 0;
                fr += weights[k];
                remaining -= lens[k];
            }
            var starts = [_]f32{0} ** (cap + 1);
            while (i < n) : (i += 1) starts[i + 1] = starts[i] + lens[i] + weights[i] * @max(0, remaining) / @max(1, fr) + g.gap[dim];
            return starts;
        }
        pub fn reflow(g: *Self) void {
            var nx: usize = 0;
            var ny: usize = 0;
            for (g.tracks) |t| {
                if (t.collection == 0) nx += 1;
                if (t.collection == 1) ny += 1;
            }
            const ex = nx;
            const ey = ny;
            for (g.cells) |c| nx = @max(nx, @min(cap, line(c.col, ex) + c.w));
            var pos: [nc][4]usize = @splat(.{ 0, 0, 0, 0 });
            var cursor: usize = 0;
            for (0..3) |phase| {
                for (g.cells, 0..) |c, i| {
                    const priority: usize = if (c.row != 0 and c.col != 0) 0 else if (c.row != 0) 1 else 2;
                    if (priority != phase) continue;
                    const w = std.math.clamp(c.w, 1, nx);
                    const h = std.math.clamp(c.h, 1, cap);
                    var x = if (c.col != 0) @min(nx - w, line(c.col, ex)) else if (phase == 2) cursor % nx else 0;
                    var y = if (c.row != 0) @min(cap - h, line(c.row, ey)) else cursor / nx;
                    if (phase == 2 and c.col != 0 and x < cursor % nx) y += 1;
                    if (phase != 0) {
                        while (y + h <= cap) {
                            if (x + w > nx) {
                                if (c.row != 0) break;
                                x = 0;
                                y += 1;
                                continue;
                            }
                            for (pos) |p| {
                                if (p[2] != 0 and x < p[0] + p[2] and x + w > p[0] and y < p[1] + p[3] and y + h > p[1]) break;
                            } else break;
                            if (c.col != 0) y += 1 else x += 1;
                        }
                    }
                    x = @min(x, nx - w);
                    y = @min(y, cap - h);
                    pos[i] = .{ x, y, w, h };
                    ny = @max(ny, y + h);
                    if (phase == 2) cursor = y * nx + x + w;
                }
            }
            const xs = g.axis(0, nx);
            const ys = g.axis(1, ny);
            for (pos, 0..) |p, i| {
                const w = xs[p[0] + p[2]] - xs[p[0]] - g.gap[0];
                g.rects[i] = .{ if (g.rtl) g.width - xs[p[0]] - w else xs[p[0]], ys[p[1]], w, ys[p[1] + p[3]] - ys[p[1]] - g.gap[1] };
            }
        }
    };
}
pub const Action = enum { down, move, up };
pub fn Scroll(comptime n: usize) type {
    return struct {
        const Self = @This();
        viewport: Rect,
        pad: [4]f32,
        heights: [n]f32,
        gap: f32,
        multiplier: f32,
        snap: bool,
        virtual: bool,
        buffer: usize,
        elastic: f32,
        friction: f32,
        speed_scale: f32,
        track: Rect,
        threshold: f32,
        raw: f32 = 0,
        dragging: bool = false,
        last: f32 = 0,
        time: f32 = 0,
        velocity: f32 = 0,
        accel: f32 = 0,
        running: bool = false,
        speed: f32 = 0,
        decay: f32 = 0,
        target: f32 = 0,
        landing: ?f32 = null,
        hosts: [n]?usize = @splat(null),
        // A slot lives across mounts. Always rebind its logical row before paint.
        bindings: [n]?usize = @splat(null),
        pool: [n]usize = undefined,
        free: usize = 0,
        created: usize = 0,
        starts: [n + 1]f32 = @splat(0),
        pub fn start(s: *const Self, i: usize) f32 {
            return s.starts[i];
        }
        pub fn extent(s: *const Self) f32 {
            return @max(0, s.start(n) - s.gap);
        }
        fn view(s: *const Self) f32 {
            return @max(0, s.viewport[3] - s.pad[2]);
        }
        pub fn limit(s: *const Self) f32 {
            return @min(0, s.view() - s.extent() - s.pad[3]);
        }
        pub fn offset(s: *const Self) f32 {
            const edge = std.math.clamp(s.raw, s.limit(), 0);
            if (edge == s.raw or !(s.running or s.dragging)) return edge;
            return edge + std.math.copysign(std.math.pow(f32, @abs(s.raw - edge), s.elastic), s.raw - edge);
        }
        pub fn thumb(s: *const Self) [2]f32 {
            const height = s.track[3] * (if (s.extent() == 0) @as(f32, 1) else @min(1, s.view() / s.extent()));
            const travel = s.track[3] - height;
            const y = if (s.limit() == 0) 0 else s.offset() / s.limit() * travel;
            return .{ @max(y, 0), height + @min(0, y) - @max(0, y - travel) };
        }
        pub fn thumbMatrix(s: *const Self) Matrix {
            const r = s.thumb();
            return box(.{ s.track[0], s.track[1] + r[0], s.track[2], r[1] });
        }
        pub fn rowMatrix(s: *const Self, index: usize) Matrix {
            const host = s.hosts[index] orelse return box(.{ 0, 0, 0, 0 });
            const i = s.bindings[host] orelse return box(.{ 0, 0, 0, 0 });
            return box(.{ s.viewport[0] + s.pad[0], s.viewport[1] + s.pad[2] + s.start(i) + s.offset(), s.viewport[2] - s.pad[0] - s.pad[1], s.heights[i] });
        }
        pub fn pointer(s: *Self, action: Action, x: f32, y: f32, t: f32) void {
            switch (action) {
                .down => {
                    const r = s.viewport;
                    if (x < r[0] or x >= r[0] + r[2] or y < r[1] or y >= r[1] + r[3]) return;
                    s.running = false;
                    s.dragging = true;
                    s.last = y;
                    s.accel = 0;
                    s.velocity = 0;
                    s.time = 0;
                },
                .move => {
                    if (!s.dragging or @abs(y - s.last) <= s.threshold and s.time == 0) return;
                    const dy = (y - s.last) * s.multiplier;
                    const now = @trunc(t * 1e6);
                    const dt = (now - s.time) / 1e6;
                    if (dt > 0) {
                        const speed = dy / dt;
                        s.accel = (speed + s.velocity) / dt;
                        s.velocity = speed;
                    }
                    s.time = now;
                    s.last = y;
                    s.raw += dy;
                },
                .up => {
                    if (!s.dragging) return;
                    s.dragging = false;
                    s.running = true;
                    s.decay = s.friction;
                    s.landing = null;
                    s.speed = if (s.limit() < 0 and @abs(s.accel) > 100) s.accel * 0.16 * 0.16 * 0.1 * s.speed_scale else 0;
                    s.target = std.math.clamp(s.raw, s.limit(), 0);
                    if (s.snap and s.limit() < 0) {
                        const end = -(s.raw + s.speed / s.decay);
                        var goal: f32 = 0;
                        for (0..n) |i| {
                            const p = s.start(i);
                            if (@abs(end - p) < @abs(end - goal)) goal = p;
                        }
                        if (@abs(end + s.limit()) < @abs(end - goal)) goal = -s.limit();
                        s.landing = @max(-goal, s.limit());
                        s.speed = (s.landing.? - s.raw) * s.decay;
                    }
                },
            }
        }
        pub fn advance(s: *Self, dt: f32) void {
            for (s.heights, 0..) |h, i| s.starts[i + 1] = s.starts[i] + h + s.gap;
            if (n == 0) return;
            s.update(dt);
            // StateMachineInstance drains advanceInternal(0) after layout.
            if (s.running) s.update(0);
        }
        fn update(s: *Self, dt: f32) void {
            if (s.running) {
                if (s.speed != 0) {
                    s.raw += s.speed * dt;
                    if (s.raw < s.limit() or s.raw > 0) s.decay *= 4;
                    s.speed += -s.speed * @min(1, dt * s.decay);
                    if (@abs(s.speed) < 5) {
                        s.speed = 0;
                        s.target = std.math.clamp(s.raw, s.limit(), 0);
                    }
                } else if (@abs(s.target - s.raw) < 0.1) {
                    s.raw = s.landing orelse s.target;
                    s.running = false;
                } else s.raw += (s.target - s.raw) * @min(1, dt * 15);
            }
            const top = -s.offset();
            var first: usize = 0;
            var end: usize = n;
            if (s.virtual) {
                while (first + 1 < n and s.start(first) + s.heights[first] <= top) first += 1;
                while (end > first + 1 and s.start(end - 1) >= top + s.view()) end -= 1;
                first -|= s.buffer;
                end = @min(n, end + s.buffer);
            }
            for (&s.hosts, 0..) |*host, i| {
                if (i >= first and i < end) continue;
                if (host.*) |id| {
                    s.bindings[id] = null;
                    s.pool[s.free] = id;
                    s.free += 1;
                    host.* = null;
                }
            }
            for (s.hosts[first..end], first..) |host, i| {
                if (host != null) continue;
                if (s.free > 0) {
                    s.free -= 1;
                    s.hosts[i] = s.pool[s.free];
                } else {
                    s.hosts[i] = s.created;
                    s.created += 1;
                }
                s.bindings[s.hosts[i].?] = i;
            }
        }
    };
}

pub fn step(state: anytype, dt: f32) void {
    inline for (std.meta.fields(@TypeOf(state.*))) |field| {
        const obj = &@field(state, field.name);
        if (@hasDecl(field.type, "advance")) obj.advance(dt) else obj.reflow();
    }
}
pub fn pointer(state: anytype, action: Action, x: f32, y: f32, t: f32) void {
    inline for (std.meta.fields(@TypeOf(state.*))) |field| {
        if (@hasDecl(field.type, "pointer")) @field(state, field.name).pointer(action, x, y, t);
    }
}

// RIVE_INPUTS is keyed by elapsed ticks. Pointer coordinates here, like
// layoutPointer, are local to the artboard. An optional third value supplies
// the input timestamp independently of the animation clock.
pub fn scheduled(state: anytype, event: []const u8, elapsed: f32) void {
    const colon = std.mem.indexOfScalar(u8, event, ':') orelse return;
    const name = event[0..colon];
    const action: Action = if (std.mem.eql(u8, name, "pointerdown")) .down else if (std.mem.eql(u8, name, "pointermove")) .move else if (std.mem.eql(u8, name, "pointerup")) .up else return;
    var args = std.mem.splitScalar(u8, event[colon + 1 ..], ',');
    const x = std.fmt.parseFloat(f32, args.next() orelse return) catch return;
    const y = std.fmt.parseFloat(f32, args.next() orelse return) catch return;
    const t = if (args.next()) |text| std.fmt.parseFloat(f32, text) catch return else elapsed;
    pointer(state, action, x, y, t);
}
