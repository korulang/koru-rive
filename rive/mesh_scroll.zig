const std = @import("std");

pub fn parse(event: []const u8) ?[4]f64 {
    const prefix = "pointerscroll:";
    if (!std.mem.startsWith(u8, event, prefix)) return null;
    var fields = std.mem.splitScalar(u8, event[prefix.len..], ',');
    var values: [4]f64 = undefined;
    for (&values) |*v| {
        v.* = std.fmt.parseFloat(f64, fields.next() orelse return null) catch return null;
        if (!std.math.isFinite(v.*)) return null;
    }
    return if (fields.next() == null) values else null;
}

// NSlicer writes four axis-aligned corners per patch or partial tile.
// Invert placement once, then use the derivative at the hit, even when
// the other end of the wheel delta would land in a different repeat.
pub fn apply(offset: *f64, event: [4]f64, inv: [6]f64, xy: []const f64, uv: []const f64, axis: usize, pixels: f64, limit: f64, multiplier: f64) bool {
    const x = inv[0] * event[0] + inv[2] * event[1] + inv[4];
    const y = inv[1] * event[0] + inv[3] * event[1] + inv[5];
    const delta = inv[axis] * event[2] + inv[axis + 2] * event[3];
    var i = xy.len;
    while (i >= 8) {
        i -= 8;
        if (!(x >= xy[i] and x < xy[i + 4] and y >= xy[i + 1] and y < xy[i + 5])) continue;
        const k = i + axis;
        const ratio = (uv[k + 4] - uv[k]) * pixels / (xy[k + 4] - xy[k]);
        const next = std.math.clamp(offset.* + delta * ratio * multiplier, limit, 0);
        if (!std.math.isFinite(next) or next == offset.*) return false;
        offset.* = next;
        return true;
    }
    return false;
}
