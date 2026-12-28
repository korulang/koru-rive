const std = @import("std");

/// Static projection of load-scene render verbs at entry.
pub fn Serializer(comptime ast: type, comptime ff: anytype) type {
    return struct {
        // Image dimensions and normalized origins are emitted as literals.
        fn imageOffset(size: []const u8, origin: []const u8) f64 {
            const extent = std.fmt.parseFloat(f64, size) catch unreachable;
            return -extent * (std.fmt.parseFloat(f64, origin) catch unreachable);
        }
        fn arg(args: []const ast.Arg, name: []const u8) ?[]const u8 {
            for (args) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
            return null;
        }
        fn byte(alloc: std.mem.Allocator, s: []const u8) []const u8 {
            const v = std.fmt.parseFloat(f64, s) catch 0.0;
            const b: u8 = @intFromFloat(@round(v * 255.0));
            return std.fmt.allocPrint(alloc, "{d}", .{b}) catch unreachable;
        }
        pub fn kf(alloc: std.mem.Allocator, bindVals: *std.StringHashMap([]const u8), s: []const u8) []const u8 {
            // Registered matrix terms, or a scalar call with optional parent offset.
            if (bindVals.get(s)) |v| return v;
            const plus = std.mem.indexOf(u8, s, " + ");
            const call = if (plus) |p| s[p + 3 ..] else s;
            if (!std.mem.startsWith(u8, call, "__eval_")) return s;
            const end = std.mem.indexOfScalar(u8, call, '(') orelse return s;
            const value = bindVals.get(call[0..end]) orelse return s;
            const offset = plus orelse return value;
            const a = std.fmt.parseFloat(f64, s[0..offset]) catch return s;
            const b = std.fmt.parseFloat(f64, value) catch return s;
            return ff(alloc, a + b);
        }
        // paintAlpha and chainOpacityExpr emit products of literal and
        // keyed factors. Resolve the entire product or leave it unsupported.
        pub fn opacity(alloc: std.mem.Allocator, values: *std.StringHashMap([]const u8), expr: []const u8) []const u8 {
            if (std.mem.indexOf(u8, expr, " * ") == null) return kf(alloc, values, expr);
            var product: f64 = 1;
            var factors = std.mem.splitSequence(u8, expr, " * ");
            while (factors.next()) |raw| {
                const factor = std.mem.trim(u8, raw, " ()");
                // Solo and draw-target visibility use an exact slot test.
                // Only fold the positive single-slot gate, never its inverse.
                const suffix = ") @as(f64, 1.0) else @as(f64, 0.0";
                if (std.mem.startsWith(u8, factor, "if (__eval_") and std.mem.endsWith(u8, factor, suffix)) {
                    const predicate = factor[4 .. factor.len - suffix.len];
                    const eq = std.mem.indexOf(u8, predicate, " == ") orelse return expr;
                    const slot = std.fmt.parseFloat(f64, predicate[eq + 4 ..]) catch return expr;
                    const selected = std.fmt.parseFloat(f64, kf(alloc, values, predicate[0..eq])) catch return expr;
                    if (selected != slot) product = 0;
                    continue;
                }
                const literal = if (std.mem.startsWith(u8, factor, "__eval_")) blk: {
                    const lp = std.mem.indexOfScalar(u8, factor, '(') orelse return expr;
                    // trim removed the closing parentheses of the call.
                    const call = std.fmt.allocPrint(alloc, "{s})", .{factor}) catch unreachable;
                    break :blk values.get(call) orelse values.get(factor[0..lp]) orelse return expr;
                } else values.get(factor) orelse factor;
                product *= std.fmt.parseFloat(f64, literal) catch return expr;
            }
            return ff(alloc, product);
        }
        pub fn gradient(alloc: std.mem.Allocator, defs: *std.ArrayList(u8), id: usize, radial: bool, coords: [4]f64, stops: []const f64) void {
            const out = defs.writer(alloc);
            const x, const y, const ex, const ey = coords;
            if (radial) {
                const r = @sqrt((ex - x) * (ex - x) + (ey - y) * (ey - y));
                out.print("<radialGradient id=\"g{d}\" gradientUnits=\"userSpaceOnUse\" cx=\"{d}\" cy=\"{d}\" r=\"{d}\">", .{ id, x, y, r }) catch unreachable;
            } else {
                out.print("<linearGradient id=\"g{d}\" gradientUnits=\"userSpaceOnUse\" x1=\"{d}\" y1=\"{d}\" x2=\"{d}\" y2=\"{d}\">", .{ id, x, y, ex, ey }) catch unreachable;
            }
            var it = std.mem.window(f64, stops, 5, 5);
            while (it.next()) |s| {
                var rgb: [3]u8 = undefined;
                for (&rgb, s[0..3]) |*channel, v| channel.* = @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
                out.print("<stop offset=\"{d}%\" stop-color=\"rgb({d},{d},{d})\" stop-opacity=\"{d}\"/>", .{ s[4] * 100, rgb[0], rgb[1], rgb[2], s[3] }) catch unreachable;
            }
            out.writeAll(if (radial) "</radialGradient>" else "</linearGradient>") catch unreachable;
        }
        // rive/shapes/paint/blend_mode.hpp. Amount only applies to
        // additive (12), which has no equivalent parameter here.
        fn blendStyle(args: []const ast.Arg) []const u8 {
            const mode = std.fmt.parseInt(u8, arg(args, "blend") orelse return "", 10) catch return "";
            return switch (mode) {
                14 => " style=\"mix-blend-mode:screen\"",
                15 => " style=\"mix-blend-mode:overlay\"",
                16 => " style=\"mix-blend-mode:darken\"",
                17 => " style=\"mix-blend-mode:lighten\"",
                18 => " style=\"mix-blend-mode:color-dodge\"",
                19 => " style=\"mix-blend-mode:color-burn\"",
                20 => " style=\"mix-blend-mode:hard-light\"",
                21 => " style=\"mix-blend-mode:soft-light\"",
                22 => " style=\"mix-blend-mode:difference\"",
                23 => " style=\"mix-blend-mode:exclusion\"",
                24 => " style=\"mix-blend-mode:multiply\"",
                25 => " style=\"mix-blend-mode:hue\"",
                26 => " style=\"mix-blend-mode:saturation\"",
                27 => " style=\"mix-blend-mode:color\"",
                28 => " style=\"mix-blend-mode:luminosity\"",
                else => "",
            };
        }
        pub fn worldClip(alloc: std.mem.Allocator, defs: *std.ArrayList(u8), id: usize, verbs: []const u8, points: anytype, odd: bool) void {
            const out = defs.writer(alloc);
            out.print("<clipPath id=\"c{d}\" clipPathUnits=\"userSpaceOnUse\"><path clip-rule=\"{s}\" d=\"", .{ id, if (odd) "evenodd" else "nonzero" }) catch unreachable;
            var i: usize = 0;
            for (verbs) |verb| {
                const cmd: u8 = switch (verb) {
                    0 => 'M',
                    1 => 'L',
                    4 => 'C',
                    5 => 'Z',
                    else => unreachable,
                };
                out.writeByte(cmd) catch unreachable;
                if (verb == 5) continue;
                const count: usize = if (verb == 4) 3 else 1;
                for (points[i..][0..count]) |pt| out.print(" {d} {d}", .{ pt.x, pt.y }) catch unreachable;
                i += count;
            }
            out.writeAll("\"/></clipPath>") catch unreachable;
        }
        // Apply after transparency culling, so hidden live coordinates
        // never leak into a mask definition.
        fn fillStyle(alloc: std.mem.Allocator, out: *std.ArrayList(u8), style: []const u8, inner: ?[2]f64, path: []const u8, seq: *usize) []const u8 {
            const shift = inner orelse return style;
            if (shift[0] == 0 and shift[1] == 0)
                return std.fmt.allocPrint(alloc, " visibility=\"hidden\"{s}", .{style}) catch unreachable;
            // Subtract the translated silhouette via a luminance mask.
            // The painted path supplies the original clip.
            const id = seq.*;
            seq.* += 1;
            out.writer(alloc).print("<mask id=\"m{d}\"><path fill=\"white\" d=\"{s}\"/><path fill=\"black\" transform=\"translate({d} {d})\" d=\"{s}\"/></mask>\n", .{ id, path, shift[0], shift[1], path }) catch unreachable;
            return std.fmt.allocPrint(alloc, " mask=\"url(#m{d})\"{s}", .{ id, style }) catch unreachable;
        }
        pub fn of(alloc: std.mem.Allocator, invs: []const ast.Invocation, abW: f32, abH: f32, gradDefs: []const u8, bindVals: *std.StringHashMap([]const u8)) []const u8 {
            var out = std.ArrayList(u8).empty;
            // Contain the fractional artboard in the integer pixel viewport.
            // Match Canvas2D's miter limit (SVG otherwise defaults to 4).
            out.writer(alloc).print(
                "<?xml version=\"1.0\"?>\n<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\" viewBox=\"0 0 {d} {d}\" stroke-miterlimit=\"10\">\n",
                .{ @max(1, @round(abW)), @max(1, @round(abH)), abW, abH },
            ) catch unreachable;
            if (gradDefs.len > 0) {
                out.appendSlice(alloc, "<defs>") catch unreachable;
                out.appendSlice(alloc, gradDefs) catch unreachable;
                out.appendSlice(alloc, "</defs>\n") catch unreachable;
            }

            var d = std.ArrayList(u8).empty;
            // pathMove starts a new path only after a paint. Consecutive
            // paints reuse geometry, consecutive moves add contours.
            var painted = false;
            var groupStart: usize = 0;
            var groupBody: usize = 0;
            var gradSeq: usize = 0;
            var inner: ?[2]f64 = null;
            var axes = [4]f64{ 1, 0, 0, 1 };
            var maskId: usize = 0;
            var pendingClip: ?[]const u8 = null;
            var clips = std.ArrayList(bool).empty;
            defer clips.deinit(alloc);
            for (invs) |inv| {
                const cat = if (inv.path.segments.len > 0) inv.path.segments[0] else "";
                const opRaw = if (inv.path.segments.len > 1) inv.path.segments[1] else "";
                // Local and feather clips have independent stack entries.
                // Only world-space contours are registered here.
                if (std.mem.eql(u8, cat, "clip")) {
                    if (std.mem.startsWith(u8, opRaw, "push")) {
                        const id = bindVals.get(arg(inv.args, "verbs") orelse "");
                        clips.append(alloc, id != null) catch unreachable;
                        // A local clip is pushed under a temporary transform.
                        // Its entry contour is in world coordinates, so open
                        // the SVG scope after that transform has been popped.
                        if (std.mem.startsWith(u8, opRaw, "pushLocal")) {
                            pendingClip = id;
                        } else if (id) |key| out.writer(alloc).print("<g clip-path=\"url(#c{s})\">\n", .{key}) catch unreachable;
                    } else if (std.mem.eql(u8, opRaw, "pop") and (clips.pop() orelse false)) {
                        out.appendSlice(alloc, "</g>\n") catch unreachable;
                    }
                    continue;
                }
                // Feather::rebuildInnerPath subtracts the offset silhouette
                // from its bounds. Clipping that inverse to the original
                // silhouette leaves no interior at zero blur and offset.
                if (std.mem.eql(u8, cat, "feather")) {
                    inner = null;
                    if (!std.mem.eql(u8, opRaw, "pushInner")) continue;
                    var samples: [3]f64 = undefined;
                    for ([_][]const u8{ "strength", "offX", "offY" }, &samples) |key, *v| {
                        const expr = arg(inv.args, key) orelse unreachable;
                        v.* = std.fmt.parseFloat(f64, kf(alloc, bindVals, expr)) catch std.math.nan(f64);
                    }
                    const strength, const x, const y = samples;
                    if (strength != 0 or !std.math.isFinite(x + y)) continue;
                    inner = .{ x, y };
                    if (std.mem.eql(u8, arg(inv.args, "spaceWorld") orelse "", "1")) {
                        const det = axes[0] * axes[3] - axes[1] * axes[2];
                        if (!std.math.isFinite(det)) inner = null else if (det != 0) {
                            inner = .{ (axes[3] * x - axes[2] * y) / det, (axes[0] * y - axes[1] * x) / det };
                        }
                    }
                    continue;
                }
                const style: []const u8 = if (std.mem.endsWith(u8, opRaw, "Blend")) blendStyle(inv.args) else "";
                const op = if (std.mem.endsWith(u8, opRaw, "Blend")) opRaw[0 .. opRaw.len - 5] else opRaw;
                // Hidden paints still consume the path. Avoid serializing
                // their live vertex expressions into the static SVG.
                if (std.mem.eql(u8, cat, "draw")) painted = true;
                if (std.mem.eql(u8, cat, "transform") and std.mem.eql(u8, op, "push")) {
                    groupStart = out.items.len;
                    const a = kf(alloc, bindVals, arg(inv.args, "a") orelse "1.0");
                    const b = kf(alloc, bindVals, arg(inv.args, "b") orelse "0.0");
                    const c = kf(alloc, bindVals, arg(inv.args, "c") orelse "0.0");
                    const dd = kf(alloc, bindVals, arg(inv.args, "d") orelse "1.0");
                    for (&axes, [_][]const u8{ a, b, c, dd }) |*axis, expr| axis.* = std.fmt.parseFloat(f64, expr) catch std.math.nan(f64);
                    const e = kf(alloc, bindVals, arg(inv.args, "e") orelse "0.0");
                    const g = kf(alloc, bindVals, arg(inv.args, "g") orelse "0.0");
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<g transform=\"matrix({s} {s} {s} {s} {s} {s})\">\n", .{ a, b, c, dd, e, g }) catch unreachable) catch unreachable;
                    groupBody = out.items.len; // Transform changes preserve the current path.
                } else if (std.mem.eql(u8, cat, "transform") and std.mem.eql(u8, op, "pop")) {
                    // A clip-only transform has no SVG children. Its live
                    // clip matrix must not leak into the document as Zig.
                    if (groupBody != 0 and out.items.len == groupBody)
                        out.shrinkRetainingCapacity(groupStart)
                    else
                        out.appendSlice(alloc, "</g>\n") catch unreachable;
                    groupBody = 0;
                    if (pendingClip) |key| {
                        out.writer(alloc).print("<g clip-path=\"url(#c{s})\">\n", .{key}) catch unreachable;
                        pendingClip = null;
                    }
                } else if (std.mem.eql(u8, cat, "path") and std.mem.eql(u8, op, "move")) {
                    const x = arg(inv.args, "x") orelse "0.0";
                    const y = arg(inv.args, "y") orelse "0.0";
                    if (painted) d.clearRetainingCapacity();
                    painted = false;
                    if (d.items.len > 0) d.appendSlice(alloc, " ") catch unreachable;
                    d.appendSlice(alloc, std.fmt.allocPrint(alloc, "M {s} {s}", .{ x, y }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "path") and std.mem.eql(u8, op, "line")) {
                    const x = arg(inv.args, "x") orelse "0.0";
                    const y = arg(inv.args, "y") orelse "0.0";
                    d.appendSlice(alloc, std.fmt.allocPrint(alloc, " L {s} {s}", .{ x, y }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "path") and std.mem.eql(u8, op, "cubic")) {
                    const c1x = arg(inv.args, "c1x") orelse "0.0";
                    const c1y = arg(inv.args, "c1y") orelse "0.0";
                    const c2x = arg(inv.args, "c2x") orelse "0.0";
                    const c2y = arg(inv.args, "c2y") orelse "0.0";
                    const x = arg(inv.args, "x") orelse "0.0";
                    const y = arg(inv.args, "y") orelse "0.0";
                    d.appendSlice(alloc, std.fmt.allocPrint(alloc, " C {s} {s} {s} {s} {s} {s}", .{ c1x, c1y, c2x, c2y, x, y }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "path") and std.mem.eql(u8, op, "close")) {
                    d.appendSlice(alloc, " Z") catch unreachable;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.eql(u8, op, "fill")) {
                    const rr = byte(alloc, kf(alloc, bindVals, arg(inv.args, "r") orelse "0.0"));
                    const gg = byte(alloc, kf(alloc, bindVals, arg(inv.args, "g") orelse "0.0"));
                    const bb = byte(alloc, kf(alloc, bindVals, arg(inv.args, "b") orelse "0.0"));
                    const al = opacity(alloc, bindVals, arg(inv.args, "a") orelse "1.0");
                    if ((std.fmt.parseFloat(f64, al) catch -1) == 0) continue;
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<path{s} d=\"{s}\" fill=\"rgb({s},{s},{s})\" fill-opacity=\"{s}\"/>\n", .{ fillStyle(alloc, &out, style, inner, d.items, &maskId), d.items, rr, gg, bb, al }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.eql(u8, op, "stroke")) {
                    const rr = byte(alloc, kf(alloc, bindVals, arg(inv.args, "r") orelse "0.0"));
                    const gg = byte(alloc, kf(alloc, bindVals, arg(inv.args, "g") orelse "0.0"));
                    const bb = byte(alloc, kf(alloc, bindVals, arg(inv.args, "b") orelse "0.0"));
                    const al = opacity(alloc, bindVals, arg(inv.args, "a") orelse "1.0");
                    if ((std.fmt.parseFloat(f64, al) catch -1) == 0) continue;
                    const t = kf(alloc, bindVals, arg(inv.args, "thickness") orelse "1.0");
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<path{s} d=\"{s}\" fill=\"none\" stroke=\"rgb({s},{s},{s})\" stroke-opacity=\"{s}\" stroke-width=\"{s}\"/>\n", .{ style, d.items, rr, gg, bb, al, t }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.endsWith(u8, op, "AngularGradient")) {
                    // SVG 1.1 lacks sweep gradients. The skipped paint still
                    // owns an ID, even though it contributes no SVG stops.
                    gradSeq += 1;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.eql(u8, op, "fillGradient")) {
                    defer gradSeq += 1;
                    const opc = opacity(alloc, bindVals, arg(inv.args, "opacity") orelse "1.0");
                    if ((std.fmt.parseFloat(f64, opc) catch -1) == 0) continue;
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<path{s} d=\"{s}\" fill=\"url(#g{d})\" opacity=\"{s}\"/>\n", .{ fillStyle(alloc, &out, style, inner, d.items, &maskId), d.items, gradSeq, opc }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.eql(u8, op, "strokeGradient")) {
                    defer gradSeq += 1;
                    const opc = opacity(alloc, bindVals, arg(inv.args, "opacity") orelse "1.0");
                    if ((std.fmt.parseFloat(f64, opc) catch -1) == 0) continue;
                    const t = kf(alloc, bindVals, arg(inv.args, "thickness") orelse "1.0");
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<path{s} d=\"{s}\" fill=\"none\" stroke=\"url(#g{d})\" opacity=\"{s}\" stroke-width=\"{s}\"/>\n", .{ style, d.items, gradSeq, opc, t }) catch unreachable) catch unreachable;
                } else if (std.mem.eql(u8, cat, "draw") and std.mem.eql(u8, op, "image")) {
                    const raw = arg(inv.args, "bytes") orelse "";
                    const href = if (raw.len >= 2 and raw[0] == '"' and raw[raw.len - 1] == '"') raw[1 .. raw.len - 1] else raw;
                    const iw = arg(inv.args, "w") orelse "0.0";
                    const ih = arg(inv.args, "h") orelse "0.0";
                    const x = imageOffset(iw, arg(inv.args, "ox") orelse unreachable);
                    const y = imageOffset(ih, arg(inv.args, "oy") orelse unreachable);
                    const alpha = opacity(alloc, bindVals, arg(inv.args, "o") orelse "1.0");
                    out.appendSlice(alloc, std.fmt.allocPrint(alloc, "<image{s} href=\"{s}\" x=\"{d}\" y=\"{d}\" width=\"{s}\" height=\"{s}\" opacity=\"{s}\"/>\n", .{ style, href, x, y, iw, ih, alpha }) catch unreachable) catch unreachable;
                }
            }
            out.appendSlice(alloc, "</svg>\n") catch unreachable;
            return out.toOwnedSlice(alloc) catch unreachable;
        }
    };
}
