const std = @import("std");

/// Map (artboard, animation ordinal) to the driving (object, property).
pub fn collect(allocator: std.mem.Allocator, dec: anytype, comptime propU: anytype) std.AutoHashMap(u64, u64) {
    // Scoped by owning artboard: joystick xId/yId are animation()
    // indices within the joystick's OWN artboard (rive-cpp
    // joystick.cpp:35-36), so a bare ordinal collides across the
    // file's many artboards (echo: FacesIcons anims 3-5 inherited
    // Main_Artboard/Kids joystick scrub and froze on joy-init).
    var m = std.AutoHashMap(u64, u64).init(allocator);
    const joyDbg = std.posix.getenv("SPIKE3_DEBUG_JOY") != null;
    var joyAb: i64 = -1;
    for (dec.objects, 0..) |*jo, jidx| {
        if (jo.type_key == 1) joyAb = @intCast(jidx);
        if (jo.type_key != 148) continue;
        // Ordinal zero is the first animation. Match the axis
        // initializer's sentinel for a missing binding.
        const missing = std.math.maxInt(u64);
        const xid = propU(jo.props, 301, missing);
        const yid = propU(jo.props, 302, missing);
        if (joyDbg) std.debug.print("JOY obj={d} ab={d} xid={d} yid={d}\n", .{ jidx, joyAb, xid, yid });
        if (joyAb < 0) continue;
        const jbase = @as(u64, @intCast(joyAb)) << 32;
        if (xid != missing) m.put(jbase | xid, (jidx << 16) | 299) catch unreachable;
        if (yid != missing) m.put(jbase | yid, (jidx << 16) | 300) catch unreachable;
    }
    if (joyDbg) {
        var ab2: i64 = -1;
        var ord2: i64 = 0;
        for (dec.objects, 0..) |*ao, ai| {
            if (ao.type_key == 1) {
                ab2 = @intCast(ai);
                ord2 = 0;
                continue;
            }
            if (ao.type_key == 31 or ao.type_key == 61) {
                std.debug.print("ANIMLIST ab={d} ord={d} obj={d} tk={d}\n", .{ ab2, ord2, ai, ao.type_key });
                ord2 += 1;
            }
        }
    }
    return m;
}
