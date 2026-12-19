// Second consumer of the actual generated scene. No render pass or readback.
// The nonzero frame and half opacity expose dropped frame IDs and modulation.
const std = @import("std");
const scene = @import("output_emitted.zig").koru_kr.koru_spike3;
const frame = 71;
const print = std.debug.print;

const Effect = enum { push, move, line, cubic, close, feather, solidFill, solidStroke, gradientFill, gradientStroke, pop };
var observed = std.EnumSet(Effect).initEmpty();

const Recorder = struct {
    fn check(f: i64) void {
        if (f != frame) @panic("script operation lost its frame");
    }
    pub fn push(t: anytype) void {
        observed.insert(.push);
        check(t.f);
        print("{d},{d} ", .{ t.e, t.g });
    }
    pub fn move(p: anytype) void {
        observed.insert(.move);
        check(p.f);
        print("M", .{});
    }
    pub fn line(p: anytype) void {
        observed.insert(.line);
        check(p.f);
        print("L", .{});
    }
    pub fn cubic(p: anytype) void {
        observed.insert(.cubic);
        check(p.f);
        print("C", .{});
    }
    pub fn close(f: i64) void {
        observed.insert(.close);
        check(f);
        print("Z", .{});
    }
    pub fn feather(p: anytype) void {
        observed.insert(.feather);
        check(p.f);
        print(" feather{d}", .{p.strength});
    }
    pub fn pop(f: i64) void {
        observed.insert(.pop);
        check(f);
        print("\n", .{});
    }
    pub fn solidStroke(p: anytype) void {
        observed.insert(.solidStroke);
        stroke(p);
    }
    fn stroke(p: anytype) void {
        check(p.f);
        print(" stroke {d}/{d}/{d}", .{ p.thickness, p.join, p.cap });
    }
    pub fn solidFill(p: anytype) void {
        observed.insert(.solidFill);
        check(p.f);
        print(" fill {d}", .{@round(p.a * 510)});
    }
    fn gradient(p: anytype) void {
        check(p.f);
        if (p.opacity != 0.5 or p.stops.len % 5 != 0) @panic("invalid gradient");
        print(" gradient {d}/{d}", .{ p.kind, p.stops.len / 5 });
    }
    pub fn gradientFill(p: anytype) void {
        observed.insert(.gradientFill);
        gradient(p);
    }
    pub fn gradientStroke(p: anytype) void {
        observed.insert(.gradientStroke);
        gradient(p);
        stroke(p);
    }
};

pub fn main() void {
    const s = scene.create_event.handler(&.{});
    defer scene.free_event.handler(&.{ .s = s });
    scene.advance_event.handler(&.{ .s = s, .dt = 1.0 / 30.0 });
    s.f = frame;
    const result = scene.scriptOps_event.handler(&.{ .scene = s, .index = 0, .alpha = 0.5 }, Recorder);
    print("draws {d}\neffects ", .{result.done});
    var it = observed.iterator();
    while (it.next()) |effect| print("{s} ", .{@tagName(effect)});
    print("\n", .{});
}
