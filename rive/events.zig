const std = @import("std");
pub const Phase = enum { key, entry, exit, transition_start, transition_end };
pub const Field = struct {
    id: i64,
    name: []const u8,
    value: union(enum) { number: f32, boolean: bool, string: []const u8, color: u32, choice: u64 },
};
pub const Target = union(enum) {
    event: void,
    url: struct { url: []const u8, target: u64 },
    audio: u64,
    nested: struct { mount: i64, machine: i64, input: u64 },
    custom: struct { group: i64, path: []const u8 },
    vm: struct { instance: i64, mount: i64, model: u64, property: u64 },
    vm_path: []const u8,
};
pub const Spec = struct {
    phase: Phase,
    owner: i64,
    id: i64,
    property: u16 = 0,
    frame: u32 = 0,
    name: []const u8 = "",
    target: Target,
    fields: []const Field = &.{},
};
pub const Record = struct {
    spec: *const Spec,
    board: usize,
    instance: usize,
    layer: usize,
    seconds: f32,
    delay: f32,
    cycle: i64,
    count: u64,
};
pub const Timeline = struct { fps: f32, start: f32, end: f32, speed: f32, mode: u64 };
pub const Program = struct {
    board: usize,
    instance: usize,
    animations: []const Timeline,
    specs: []const Spec,
    pub fn animation(p: Program, id: i64) ?Timeline {
        if (id < 0 or id >= p.animations.len) return null;
        return p.animations[@intCast(id)];
    }
};
pub fn Queue(comptime capacity: usize) type {
    return struct {
        data: [capacity]Record = undefined,
        len: usize = 0,
        dropped: usize = 0,
        pub fn items(q: *const @This()) []const Record {
            return q.data[0..q.len];
        }
        pub fn clear(q: *@This()) void {
            q.len = 0;
            q.dropped = 0;
        }
        fn push(q: *@This(), r: Record) void {
            if (capacity == 0 or q.len == capacity) {
                q.dropped += 1;
                return;
            }
            q.data[q.len] = r;
            q.len += 1;
        }
    };
}
pub const Layer = struct {
    time: f32 = 0,
    started: bool = false,
    direction: f32 = 1,
    cycle: i64 = 0,
    pending: i64 = -1,
    pub fn seek(self: *Layer, t: f32) void {
        self.time = t;
        self.started = true;
        self.cycle = 0;
    }
    fn segment(self: *Layer, q: anytype, p: Program, li: usize, id: i64, a: Timeline, from: f32, to: f32, pong: bool, counts: []u64) void {
        if (from == to) return;
        const first = from == (if (a.speed < 0) a.end else a.start) / a.fps;
        if (first and pong) return;
        // Preserve KeyedObject order even when different objects key different times.
        for (p.specs) |*s| {
            if (s.phase != .key or s.owner != id) continue;
            const t = @as(f32, @floatFromInt(s.frame)) / a.fps;
            if (if (from < to) t > to or t < from else t < to or t > from) continue;
            if (t == from and !first) continue;
            var count: u64 = 0;
            switch (s.target) {
                .vm, .custom, .nested => {
                    const index: usize = @intCast(s.id);
                    counts[index] +%= 1;
                    count = counts[index];
                },
                else => {},
            }
            q.push(.{ .spec = s, .board = p.board, .instance = p.instance, .layer = li, .seconds = t, .delay = to - t, .cycle = self.cycle, .count = count });
        }
    }
    pub fn advance(self: *Layer, q: anytype, p: Program, li: usize, id: i64, elapsed: f64, counts: []u64) void {
        if (p.specs.len == 0) return;
        const a = p.animation(id) orelse return;
        if (a.fps <= 0 or a.end <= a.start) return;
        const delta = @as(f32, @floatCast(elapsed)) * a.speed * self.direction;
        if (delta == 0 or !std.math.isFinite(delta)) return;
        const from = if (self.started) self.time else (if (a.speed < 0) a.end else a.start) / a.fps;
        self.started = true;
        self.time = from + delta;
        self.segment(q, p, li, id, a, from, self.time, false, counts);
        var frames = self.time * a.fps;
        const range = a.end - a.start;
        switch (a.mode) {
            1 => {
                // LinearAnimationInstance reports the unwrapped interval and one remainder.
                if (delta > 0 and frames >= a.end) {
                    self.time = (a.start + @rem(frames - a.start, range)) / a.fps;
                    self.cycle += 1;
                    self.segment(q, p, li, id, a, 0, self.time, false, counts);
                } else if (delta < 0 and frames <= a.start) {
                    self.time = (a.end - @rem(a.start - frames, range)) / a.fps;
                    self.cycle -= 1;
                    self.segment(q, p, li, id, a, a.end / a.fps, self.time, false, counts);
                }
            },
            2 => {
                var forward = delta > 0;
                var pong = true;
                while (if (forward) frames >= a.end else frames < a.start) {
                    const edge = if (forward) a.end else a.start;
                    const next = edge + (edge - frames);
                    if (!std.math.isFinite(next) or @abs(frames) / range > 1e6) {
                        q.dropped += 1;
                        return;
                    }
                    frames = next;
                    self.time = frames / a.fps;
                    self.direction *= -1;
                    forward = !forward;
                    self.cycle += 1;
                    self.segment(q, p, li, id, a, edge / a.fps, self.time, pong, counts);
                    pong = !pong;
                }
            },
            else => if (frames > a.end or frames < a.start) {
                self.time = std.math.clamp(frames, a.start, a.end) / a.fps;
            },
        }
    }
    fn fire(q: anytype, p: Program, li: usize, phase: Phase, id: i64) void {
        for (p.specs) |*s| if (s.phase == phase and s.owner == id) {
            q.push(.{ .spec = s, .board = p.board, .instance = p.instance, .layer = li, .seconds = 0, .delay = 0, .cycle = 0, .count = 0 });
        };
    }
    pub fn finish(self: *Layer, q: anytype, p: Program, li: usize) void {
        if (self.pending >= 0) fire(q, p, li, .transition_end, self.pending);
        self.pending = -1;
    }
    pub fn change(self: *Layer, q: anytype, p: Program, li: usize, old: i64, new: i64, ti: usize, mix: f64) void {
        fire(q, p, li, .exit, old);
        fire(q, p, li, .entry, new);
        fire(q, p, li, .transition_start, @intCast(ti));
        self.* = .{ .pending = @intCast(ti) };
        if (mix == 0) self.finish(q, p, li);
    }
};
