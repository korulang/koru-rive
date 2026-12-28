// Lower a keyed size once for both the glyph transform and intrinsic layout.
// A single auto-sized line without tracking scales uniformly. Keep absolute
// padding and gap outside that scale, including through nested hug boxes.
const std = @import("std");
const Expr = []const u8;

pub fn Emitter(comptime kids: anytype, comptime run: anytype, comptime key: anytype, comptime num: anytype, comptime uint: anytype, comptime style: anytype, comptime extent: anytype, comptime lit: anytype, comptime flex: anytype) type {
    return struct {
        pub fn ratio(a: std.mem.Allocator, dec: anytype, ci: anytype, evals: anytype, i: usize, anim: Expr) ?Expr {
            if (uint(dec.objects[i].props, 284, 0) != 0) return null;
            for (kids(ci, @intCast(i))) |child| {
                const r = run(dec, ci, child, null) orelse continue;
                if (r.font.multi_run or r.spacing != 0 or std.mem.indexOfScalar(u8, r.bytes, '\n') != null) return null;
                const size = key(evals, a, r.style, 274, "s", anim) orelse return null;
                return std.fmt.allocPrint(a, "({s} / {s})", .{ size, lit(a, num(dec.objects[r.style].props, 274, 12)) }) catch unreachable;
            }
            return null;
        }

        pub fn hug(a: std.mem.Allocator, dec: anytype, ci: anytype, evals: anytype, i: usize, axis: u16, depth: usize) ?Expr {
            if (depth >= 32) return null;
            const obj = dec.objects[i];
            if (obj.type_key == 134) {
                const scale = ratio(a, dec, ci, evals, i, "anim") orelse return null;
                var mounted = false;
                return std.fmt.allocPrint(a, "({s} * {s})", .{ lit(a, extent(dec, ci, i, axis, 0, &mounted)), scale }) catch unreachable;
            }
            const st = style(dec, ci, i);
            if (obj.type_key != 409 or uint(st, 655 + axis, 0) != 2 or uint(st, 604, 0) != 0) return null;
            const main = (uint(st, 598, 2) >= 2) == (axis == 0);
            var expr: ?Expr = null;
            var live = false;
            for (kids(ci, @intCast(i))) |child| {
                const kid = dec.objects[child];
                if (kid.type_key != 134 and !flex(dec, ci, child)) continue;
                if (uint(kid.props, 129, 0) & 1 != 0 or uint(style(dec, ci, child), 597, 0) == 2) continue;
                const val = hug(a, dec, ci, evals, child, axis, depth + 1);
                live = live or val != null;
                var mounted = false;
                const part = val orelse lit(a, extent(dec, ci, child, axis, 0, &mounted));
                expr = if (expr) |prev| if (main)
                    std.fmt.allocPrint(a, "{s} + {s} + {s}", .{ prev, lit(a, num(st, 498 + axis, 0)), part }) catch unreachable
                else
                    std.fmt.allocPrint(a, "@max({s}, {s})", .{ prev, part }) catch unreachable else part;
            }
            if (!live) return null;
            const pad = num(st, 512 + axis * 2, 0) + num(st, 513 + axis * 2, 0);
            return std.fmt.allocPrint(a, "({s} + {s})", .{ expr.?, lit(a, pad) }) catch unreachable;
        }
    };
}
