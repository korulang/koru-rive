// Pose math emitted once per scene containing constraints.
pub const helpers =
    \\fn __blendAngle(a: f64, b: f64, strength: f64) f64 {
    \\    const tau = 2 * std.math.pi;
    \\    var diff = @rem(b, tau) - @rem(a, tau);
    \\    if (diff > std.math.pi) diff -= tau else if (diff < -std.math.pi) diff += tau;
    \\    return a + diff * strength;
    \\}
    \\fn __rotationWorld(world: [6]f64, target: [6]f64, src: ?[6]f64, parent: ?[6]f64, dstLocal: bool, clampLocal: bool, factor: ?f64, offset: f64, lower: ?f64, upper: ?f64, strength: f64) [6]f64 {
    \\    var goal = target;
    \\    if (src) |p| {
    \\        if (__minv6d(p) == 0) return world;
    \\        goal = __mm6(__minv6(p), goal);
    \\    }
    \\    var a = __mdec(world);
    \\    var b = __mdec(goal);
    \\    b[4] = if (factor) |f| b[4] * f + offset else if (dstLocal) 0 else a[4];
    \\    if (dstLocal) b = __mdec(__mm6(parent.?, __mcomp(b)));
    \\    if (clampLocal) {
    \\        if (__minv6d(parent.?) == 0) return world;
    \\        b = __mdec(__mm6(__minv6(parent.?), __mcomp(b)));
    \\    }
    \\    if (lower != null or upper != null) {
    \\        const center = if (lower != null and upper != null) (lower.? + upper.?) * 0.5 else lower orelse upper.?;
    \\        const tau = 2 * std.math.pi;
    \\        b[4] -= tau * @floor((b[4] - center + std.math.pi) / tau);
    \\        if (upper) |hi| b[4] = @min(b[4], hi);
    \\        if (lower) |lo| b[4] = @max(b[4], lo);
    \\    }
    \\    if (clampLocal) b = __mdec(__mm6(parent.?, __mcomp(b)));
    \\    a[4] = __blendAngle(a[4], b[4], strength);
    \\    return __mcomp(a);
    \\}
    \\fn __transformWorld(world: [6]f64, target: [6]f64, src: ?[6]f64, dst: ?[6]f64, strength: f64) [6]f64 {
    \\    var goal = target;
    \\    if (src) |p| {
    \\        if (__minv6d(p) == 0) return world;
    \\        goal = __mm6(__minv6(p), goal);
    \\    }
    \\    if (dst) |p| goal = __mm6(p, goal);
    \\    const a = __mdec(world);
    \\    var b = __mdec(goal);
    \\    for (0..6) |i| {
    \\        b[i] = if (i == 4) __blendAngle(a[i], b[i], strength) else a[i] * (1 - strength) + b[i] * strength;
    \\    }
    \\    return __mcomp(b);
    \\}
    \\
++
    // Solve in the root parent's coordinates so mirrored artboards bend
    // identically. Each link uses the same unsolved lengths and target.
    \\fn __ikPair(first: [6]f64, child: [6]f64, end: [6]f64, goal: [6]f64, invert: bool) [2]f64 {
    \\    const ax = end[4] - child[4];
    \\    const ay = end[5] - child[5];
    \\    const bx = child[4] - first[4];
    \\    const by = child[5] - first[5];
    \\    const cx = goal[4] - first[4];
    \\    const cy = goal[5] - first[5];
    \\    const a = @sqrt(ax*ax + ay*ay);
    \\    const b = @sqrt(bx*bx + by*by);
    \\    const c = @sqrt(cx*cx + cy*cy);
    \\    const bend: f64 = if (invert) 1 else -1;
    \\    const A = std.math.acos(@max(-1, @min(1, (-a*a + b*b + c*c)/(2*b*c))));
    \\    const C = std.math.acos(@max(-1, @min(1, (a*a + b*b - c*c)/(2*a*b))));
    \\    return .{ std.math.atan2(cy, cx) - bend*A, bend*(std.math.pi - C) };
    \\}
    \\fn __solveChain(comptime n: usize, parent: [6]f64, locals: [n][6]f64, length: f64, target: [6]f64, invert: bool, strength: f64) [n][6]f64 {
    \\    // Build from the incoming pose. Keep local translations/scales/skew
    \\    // independent of the intermediate solves, including a constrained root.
    \\    var components: [n][6]f64 = undefined;
    \\    var angles: [n]f64 = undefined;
    \\    var worlds: [n][6]f64 = undefined;
    \\    var inverse: [n][6]f64 = undefined;
    \\    var base = parent;
    \\    for (0..n) |j| {
    \\        components[j] = __mdec(locals[j]);
    \\        angles[j] = components[j][4];
    \\        inverse[j] = if (__minv6d(base)==0) .{1,0,0,1,0,0} else __minv6(base);
    \\        worlds[j] = __mm6(base, locals[j]);
    \\        base = worlds[j];
    \\    }
    \\    if (n == 1) {
    \\        const goal = __mm6(inverse[0], target);
    \\        angles[0] = std.math.atan2(goal[5]-locals[0][5],goal[4]-locals[0][4]);
    \\    } else {
    \\        const last = n-1;
    \\        for (0..last) |i| {
    \\            const tip = __mm6(worlds[last], .{1,0,0,1,length,0});
    \\            const child = worlds[i+1];
    \\            const pair = __ikPair(__mm6(inverse[i],worlds[i]), __mm6(inverse[i],child), __mm6(inverse[i],tip), __mm6(inverse[i],target), invert);
    \\            angles[i] = pair[0];
    \\            angles[i+1] = pair[1];
    \\            if (i+1 != last) {
    \\                const inv = inverse[i+2];
    \\                const dx = tip[4]-child[4];
    \\                const dy = tip[5]-child[5];
    \\                angles[i+1] -= std.math.atan2(inv[1]*dx+inv[3]*dy,inv[0]*dx+inv[2]*dy);
    \\            }
    \\            for (i..i+2) |j| {
    \\                var c = components[j];
    \\                c[4] = angles[j];
    \\                worlds[j] = __mm6(if(j==0)parent else worlds[j-1], __mcomp(c));
    \\            }
    \\            // Native solve2 recomposes only the tip after the pair.
    \\            if (i+1 != last) worlds[last] = __mm6(worlds[last-1], locals[last]);
    \\            for (i+1..last) |j| {
    \\                const p = worlds[j-1];
    \\                if (__minv6d(p)!=0) inverse[j] = __minv6(p);
    \\            }
    \\        }
    \\    }
    \\    if (strength != 1 or n==1) {
    \\        for (0..n) |j| {
    \\            var c = components[j];
    \\            c[4] = __blendAngle(c[4],angles[j],strength);
    \\            worlds[j] = __mm6(if(j==0)parent else worlds[j-1],__mcomp(c));
    \\        }
    \\    }
    \\    return worlds;
    \\}
    \\
;
