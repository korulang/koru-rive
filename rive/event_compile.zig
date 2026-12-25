// Emit in stream order. Scalar tracks use a hash table and lose that order.
const std = @import("std");
const core = @import("rive_core.zig");
const Obj = core.RivObj;
fn get(o: Obj, key: u16) ?core.PropValue {
    for (o.props) |v| if (v.key == key) return v.value;
    return null;
}
fn u(o: Obj, key: u16, d: u64) u64 {
    const v = get(o, key) orelse return d;
    return v.uint;
}
fn f(o: Obj, key: u16, d: f32) f32 {
    const v = get(o, key) orelse return d;
    return v.dbl;
}
fn b(o: Obj, key: u16) bool {
    const v = get(o, key) orelse return false;
    return v.boolean;
}
fn str(o: Obj, key: u16) []const u8 {
    const v = get(o, key) orelse return "";
    return v.bytes;
}
fn quote(w: anytype, s: []const u8) !void {
    try w.writeByte('"');
    for (s) |c| try w.print("\\x{x:0>2}", .{c});
    try w.writeByte('"');
}
fn target(w: anytype, obs: []const Obj, id: i64, key: u64) !usize {
    for (obs, 0..) |o, i| {
        if (o.slot != id) continue;
        try w.writeAll(",.name=");
        try quote(w, str(o, 4));
        try w.writeAll(",.target=");
        const parent = for (obs) |other| {
            if (other.slot == o.parent) break other;
        } else obs[0];
        switch (o.type_key) {
            128 => try w.writeAll(".event"),
            131 => {
                try w.writeAll(".{.url=.{.url=");
                try quote(w, str(o, 248));
                try w.print(",.target={d}}}}}", .{u(o, 249, 0)});
            },
            407 => try w.print(".{{.audio={d}}}", .{u(o, 408, 0)}),
            122 => try w.print(".{{.nested=.{{.mount={d},.machine={d},.input={d}}}}}", .{ parent.parent, o.parent, u(o, 237, 0) }),
            501 => try w.print(".{{.vm=.{{.instance={d},.mount={d},.model={d},.property={d}}}}}", .{ o.parent, parent.parent, u(parent, 566, 0), u(o, 554, 0) }),
            613 => {
                try w.print(".{{.custom=.{{.group={d},.path=", .{o.parent});
                var path: []const u8 = "";
                for (obs[i + 1 ..]) |bind| {
                    if (bind.type_key != 447) break;
                    if (u(bind, 586, 0) == 870) path = str(bind, 588);
                }
                try quote(w, path);
                try w.writeAll("}}");
            },
            else => return error.InvalidCallbackTarget,
        }
        if (key != 395) return @intCast(id + 1);
        try w.writeAll(",.fields=&.{");
        for (obs) |child| {
            if (child.parent != id) continue;
            const kind = child.type_key;
            if (kind != 127 and kind != 129 and kind != 130 and kind != 592 and kind != 616) continue;
            try w.print(".{{.id={d},.name=", .{child.slot});
            try quote(w, str(child, 4));
            try w.writeAll(",.value=.{");
            switch (kind) {
                127 => try w.print(".number={d}", .{f(child, 243, 0)}),
                129 => try w.print(".boolean={}", .{b(child, 245)}),
                130 => {
                    try w.writeAll(".string=");
                    try quote(w, str(child, 246));
                },
                592 => try w.print(".color={d}", .{if (get(child, 836)) |v| v.color else 0}),
                616 => try w.print(".choice={d}", .{u(child, 872, 0)}),
                else => unreachable,
            }
            try w.writeAll("}},");
        }
        try w.writeByte('}');
        return 0;
    }
    return error.MissingCallbackTarget;
}
pub const Stats = struct { count: usize = 0, slots: usize = 0 };
pub fn emit(w: anytype, dec: *const core.Decoded, ab: usize, sm: ?usize, instance: usize) !Stats {
    var stats = Stats{};
    const rest = dec.objects[ab..];
    const obs = for (rest[1..], 1..) |o, i| {
        if (o.type_key == 1) break rest[0..i];
    } else rest;
    try w.print("const __ev{d}=__events.Program{{.board={d},.instance={d},.animations=&.{{", .{ instance, ab, instance });
    for (obs) |o| if (o.type_key == 31) {
        const work = b(o, 62);
        try w.print(".{{.fps={d},.start={d},.end={d},.speed={d},.mode={d}}},", .{ u(o, 56, 60), if (work) u(o, 60, 0) else 0, if (work) u(o, 61, 0) else u(o, 57, 60), f(o, 58, 1), u(o, 59, 0) });
    };
    try w.writeAll("},.specs=&.{");
    var anim: i64 = -1;
    var slot: i64 = -1;
    var key: u64 = 0;
    var state: i64 = -1;
    var ti: i64 = -1;
    var transition = false;
    var selected = false;
    for (obs, ab..) |o, i| {
        switch (o.type_key) {
            31 => anim += 1,
            25 => slot = @intCast(u(o, 51, 0)),
            26 => key = u(o, 53, 0),
            171 => {
                if (key != 395 and key != 401 and key != 869 and key != 1016) continue;
                try w.print(".{{.phase=.key,.owner={d},.id={d},.property={d},.frame={d}", .{ anim, slot, key, u(o, 67, 0) });
                stats.slots = @max(stats.slots, try target(w, obs, slot, key));
                try w.writeAll("},");
                stats.count += 1;
            },
            53 => selected = sm != null and sm.? == i,
            61, 62, 63, 64, 72, 73, 76, 527, 528 => if (selected) {
                state += 1;
                transition = false;
            },
            65, 78 => if (selected) {
                ti += 1;
                transition = true;
            },
            169, 614 => if (selected) {
                if (o.type_key == 169 and get(o,392)==null) continue;
                const end = u(o, 393, 0) == 1;
                const phase: []const u8 = if (transition) (if (end) "transition_end" else "transition_start") else (if (end) "exit" else "entry");
                const id: i64 = if (o.type_key == 169) @intCast(u(o, 392, 0)) else -1;
                try w.print(".{{.phase=.{s},.owner={d},.id={d}", .{ phase, if (transition) ti else state, id });
                if (o.type_key == 169) {
                    _ = try target(w, obs, id, 395);
                } else {
                    try w.writeAll(",.target=.{.vm_path=");
                    try quote(w, str(o, 871));
                    try w.writeByte('}');
                }
                try w.writeAll("},");
                stats.count += 1;
            },
            else => {},
        }
    }
    try w.writeAll("}};\n");
    return stats;
}
