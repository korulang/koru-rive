// Emit local vertices once per live parametric contour. Placement follows
// the same path-to-shape transform as an authored points path.
pub fn vertices(code: anytype, vv: anytype, rectangle: bool, rw: []const u8, rh: []const u8, ox: []const u8, oy: []const u8, circle: []const u8) void {
    if (rectangle) {
        code.print("    const rw:f64={s}; const rh:f64={s}; const x0=-({s})*rw; const y0=-({s})*rh;\n", .{ rw, rh, ox, oy }) catch unreachable;
        for ([_][]const u8{ "x0, y0", "x0+rw, y0", "x0+rw, y0+rh", "x0, y0+rh" }) |corner| {
            vv.print("        .{{ .cubic=false, .pos=.{{{s}}}, .ip=.{{0,0}}, .op=.{{0,0}}, .rad=0 }},\n", .{corner}) catch unreachable;
        }
    } else {
        code.print("    const rw:f64={s}; const rh:f64={s}; const rx=rw*0.5; const ry=rh*0.5; const ecx=-({s})*rw+rx; const ecy=-({s})*rh+ry; const cc={s};\n", .{ rw, rh, ox, oy, circle }) catch unreachable;
        vv.writeAll("        .{ .cubic=true, .pos=.{ecx, ecy-ry}, .ip=.{ecx-rx*cc, ecy-ry}, .op=.{ecx+rx*cc, ecy-ry}, .rad=0 },\n" ++
            "        .{ .cubic=true, .pos=.{ecx+rx, ecy}, .ip=.{ecx+rx, ecy-ry*cc}, .op=.{ecx+rx, ecy+ry*cc}, .rad=0 },\n" ++
            "        .{ .cubic=true, .pos=.{ecx, ecy+ry}, .ip=.{ecx+rx*cc, ecy+ry}, .op=.{ecx-rx*cc, ecy+ry}, .rad=0 },\n" ++
            "        .{ .cubic=true, .pos=.{ecx-rx, ecy}, .ip=.{ecx-rx, ecy+ry*cc}, .op=.{ecx-rx, ecy-ry*cc}, .rad=0 },\n") catch unreachable;
    }
}
