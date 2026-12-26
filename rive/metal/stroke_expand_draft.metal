// S2 GPU stroke expansion — vertex-shader tessellation for chords-eligible
// strokes (join==0 miter, cap==0 butt, no stroke cubics). Each of the 15
// padded vertex slots per edge recomputes the edge; ordering is irrelevant
// (ds_always / union stencil). All math in double-single (float2 pairs)
// matching the validated G0 probe arithmetic.

struct DS { float hi; float lo; };
static inline DS ds2(float hi, float lo) { DS d; d.hi = hi; d.lo = lo; return d; }

static inline DS ds_norm(float hi, float lo) {
    // renormalize so |lo| <= ulp(hi)/2-ish; inputs are already near-normalized
    float s = hi + lo;
    float v = s - hi;
    float e = (hi - (s - v)) + (lo - v);
    return ds2(s, e);
}
static inline DS ds_add(DS a, DS b) {
    float s = a.hi + b.hi;
    float v = s - a.hi;
    float e = (a.hi - (s - v)) + (b.hi - v);
    e += a.lo + b.lo;
    return ds2(s, e);
}
static inline DS ds_neg(DS a) { return ds2(-a.hi, -a.lo); }
static inline DS ds_sub(DS a, DS b) { return ds_add(a, ds_neg(b)); }
static inline DS ds_mul(DS a, DS b) {
    float p = a.hi * b.hi;
    float e = fma(a.hi, b.hi, -p);
    e += a.hi * b.lo + a.lo * b.hi;
    // second-order term a.lo*b.lo is below ds precision for our magnitudes
    return ds2(p, e);
}
static inline DS ds_mul_f32(DS a, float b) {
    // b is an exactly-representable f32 constant or f32-derived value
    float p = a.hi * b;
    float e = fma(a.hi, b, -p);
    e += a.lo * b;
    return ds2(p, e);
}
static inline DS ds_recip(DS b) {
    // Newton iteration in ds: r = r*(2 - b*r), seeded with f32 reciprocal.
    // Two iterations reach ds precision (~1e-14 rel); verified vs f64 sim.
    DS r = ds2(1.0f / b.hi, 0.0f);
    DS two = ds2(2.0f, 0.0f);
    r = ds_mul(r, ds_sub(two, ds_mul(b, r)));
    r = ds_mul(r, ds_sub(two, ds_mul(b, r)));
    return r;
}
static inline DS ds_div(DS a, DS b) { return ds_mul(a, ds_recip(b)); }
static inline DS ds_sqrt(DS a) {
    float y = sqrt(a.hi);
    DS r = ds2(y, 0.0f);
    DS e = ds_sub(a, ds_mul(r, r));
    DS corr = ds_div(e, ds_mul_f32(r, 2.0f));
    return ds_add(r, corr);
}
// compare a <= b for ds values (hi dominates; lo breaks exact ties)
static inline bool ds_le(DS a, DS b) {
    if (a.hi != b.hi) return a.hi < b.hi;
    return a.lo <= b.lo;
}
static inline bool ds_lt(DS a, DS b) {
    if (a.hi != b.hi) return a.hi < b.hi;
    return a.lo < b.lo;
}
static inline bool ds_gt(DS a, DS b) { return ds_lt(b, a); }
static inline bool ds_ge(DS a, DS b) { return ds_le(b, a); }

struct Pt { DS x; DS y; };
static inline Pt pt2(DS x, DS y) { Pt p; p.x = x; p.y = y; return p; }
static inline Pt pt_xf(DS m0, DS m1, DS m2, DS m3, DS m4, DS m5, Pt p) {
    // px = m0*x + m2*y + m4 ; py = m1*x + m3*y + m5
    Pt r;
    r.x = ds_add(ds_add(ds_mul(m0, p.x), ds_mul(m2, p.y)), m4);
    r.y = ds_add(ds_add(ds_mul(m1, p.x), ds_mul(m3, p.y)), m5);
    return r;
}

// StrokeVP: packed by CPU; all f64-derived values stored as ds float pairs.
struct StrokeVP {
    float mS[12];   // final transform S = strokeBase orelse ctm, ds pairs row-major [m0,m1,m2,m3,m4,m5]
    float mM[12];   // stroke-space transform M = basis orelse identity
    float halfw[2];  // stroke half width, ds
    float one[2];   // ds 1.0
    float c125[2];  // ds 0.125
    float c1e9[2];  // ds 1e-9 (negative threshold uses abs compare)
    float c16[2];   // ds 16.0 (grid)
    float grid;     // 1.0 when stroke_grid quantization applies
    float refine;   // Coverage.refine
    float fbw;
    float fbh;
    float color[4];
    float spare[4];
};

// work blob (buffer 2), u32 words:
//   [0]=ncontours [1]=total_edges [2]=closed_count [3]=pad
//   contours: ncont * 4 u32 {pt_off, count, closed, edge_base}
//   edges:    E * 2 u32 {contour_idx, i}
//   ends:     C * 1 u32 {contour_idx}

vertex VOut mtlStrokeVert(uint vid [[vertex_id]],
                          device const float4* pts [[buffer(1)]],
                          device const uint* work [[buffer(2)]],
                          constant StrokeVP* vp [[buffer(3)]]) {
    VOut o;
    uint ncont = work[0];
    uint E = work[1];
    uint C = work[2];
    uint e15 = E * 15;

    uint cidx, i;
    uint slot;      // 0..8 join tris, 9..14 quad
    bool is_end = false;
    if (vid < e15) {
        uint e = vid / 15;
        slot = vid - e * 15;
        uint eb = 4 + ncont * 4 + e * 2;
        cidx = work[eb];
        i = work[eb + 1];
    } else {
        uint r = (vid - e15) / 9;
        uint eo = 4 + ncont * 4 + E * 2;
        cidx = work[eo + r];
        slot = (vid - e15) - r * 9;
        is_end = true;
    }

    // contour record
    uint coff = 4 + cidx * 4;
    uint pt_off = work[coff];
    uint count = work[coff + 1];
    uint closed = work[coff + 2];
    uint edges_n = closed != 0 ? count : (count > 0 ? count - 1 : 0);

    // load matrices as ds
    DS mS[6]; DS mM[6];
    for (int k = 0; k < 6; k++) {
        mS[k] = ds2(vp->mS[k*2], vp->mS[k*2+1]);
        mM[k] = ds2(vp->mM[k*2], vp->mM[k*2+1]);
    }
    DS halfW = ds2(vp->halfw[0], vp->halfw[1]);
    DS one = ds2(vp->one[0], vp->one[1]);

    // helper lambdas aren't first-class in MSL; inline via repeated code.

    // ---- resolve this vertex's stroke-space position ----
    // We compute (a) the edge endpoints, (b) join geometry when needed.
    // To keep registers sane we compute per-vertex; 15x redundancy is fine.

    Pt outp;   // stroke-space point for this vertex (pre-S)
    bool valid = false;

    // edge dir cache for scans: recompute on demand
    // dirOf(k): dir of edge k in this contour (stroke space), plus its endpoints
    // We implement scans inline.

    if (!is_end) {
        // ---- edge slot ----
        // endpoints
        float4 pa = pts[pt_off + i];
        float4 pb = pts[pt_off + ((i + 1) % count)];
        Pt la = pt2(ds2(pa.x, pa.y), ds2(pa.z, pa.w));
        Pt lb = pt2(ds2(pb.x, pb.y), ds2(pb.z, pb.w));
        Pt a = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], la);
        Pt b = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], lb);
        DS dx = ds_sub(b.x, a.x);
        DS dy = ds_sub(b.y, a.y);
        DS l2 = ds_add(ds_mul(dx,dx), ds_mul(dy,dy));
        DS len = ds_sqrt(l2);
        bool degenerate = ds_le(len, ds2(vp->c1e9[0], vp->c1e9[1]));

        if (slot >= 9) {
            // quad: 2 tris, corners (a+n, b+n, b-n) and (a+n, b-n, a-n)
            if (degenerate) {
                outp = a; valid = true;
            } else {
                // dir = delta/len ; n = perp(dir)*half = (-dy/len*half, dx/len*half)
                DS inv = ds_div(one, len);
                // nx = -dy*inv*half ; ny = dx*inv*half
                DS tx = ds_mul(ds_mul(dy, inv), halfW);
                DS ty = ds_mul(ds_mul(dx, inv), halfW);
                DS nx2 = ds_neg(tx);
                DS ny2 = ty;
                // corner select: qs = slot-9 in 0..5
                uint qs = slot - 9;
                // tri0: (a+n, b+n, b-n); tri1: (a+n, b-n, a-n)
                // corner positions: pick sign pair per corner
                // c0: a+n ; c1: b+n ; c2: b-n ; c3: a+n ; c4: b-n ; c5: a-n
                Pt base; DS sx, sy; bool useB;
                if (qs == 0 || qs == 3) { base = a; sx = nx2; sy = ny2; }
                else if (qs == 1 || qs == 4) { base = b; sx = nx2; sy = ny2; }
                else if (qs == 2) { base = b; sx = ds_neg(nx2); sy = ds_neg(ny2); }
                else { base = a; sx = ds_neg(nx2); sy = ds_neg(ny2); }
                outp.x = ds_add(base.x, sx);
                outp.y = ds_add(base.y, sy);
                valid = true;
            }
        } else {
            // join: 3 tri slots. Need prev non-degenerate dir (nearest k<i)
            // and current dir. If none -> degenerate.
            // scan back for prev non-degenerate edge
            int pk = -1;
            Pt pdir; Pt paintA; // not needed fully
            for (int k = (int)i - 1; k >= 0; k--) {
                float4 qa = pts[pt_off + k];
                float4 qb = pts[pt_off + ((k + 1) % count)];
                Pt la2 = pt2(ds2(qa.x, qa.y), ds2(qa.z, qa.w));
                Pt lb2 = pt2(ds2(qb.x, qb.y), ds2(qb.z, qb.w));
                Pt aa = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], la2);
                Pt bb = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], lb2);
                DS ddx = ds_sub(bb.x, aa.x);
                DS ddy = ds_sub(bb.y, aa.y);
                DS ll = ds_sqrt(ds_add(ds_mul(ddx,ddx), ds_mul(ddy,ddy)));
                if (!ds_le(ll, ds2(vp->c1e9[0], vp->c1e9[1]))) {
                    pdir.x = ds_div(ddx, ll);
                    pdir.y = ds_div(ddy, ll);
                    pk = k;
                    break;
                }
            }
            if (degenerate || pk < 0) {
                outp = a; valid = true; // degenerate: collapse to a
            } else {
                // next dir = current edge dir
                DS inv2 = ds_div(one, len);
                Pt ndir;
                ndir.x = ds_mul(dx, inv2);
                ndir.y = ds_mul(dy, inv2);
                // turn = prev.x*next.y - prev.y*next.x ; dot = prev·next
                DS turn = ds_sub(ds_mul(pdir.x, ndir.y), ds_mul(pdir.y, ndir.x));
                DS dot = ds_add(ds_mul(pdir.x, ndir.x), ds_mul(pdir.y, ndir.y));
                // |turn| < 1e-9 -> nothing (degenerate output)
                DS absTurn = turn.hi < 0.0f ? ds_neg(turn) : turn;
                if (ds_le(absTurn, ds2(vp->c1e9[0], vp->c1e9[1]))) {
                    outp = a; valid = true;
                } else {
                    // side = turn>0 ? halfW : -half
                    DS side = ds_gt(turn, ds2(0.0f,0.0f)) ? halfW : ds_neg(halfW);
                    // a_off = (prev.y*side, -prev.x*side); b_off = (next.y*side, -next.x*side)
                    DS aox = ds_mul(pdir.y, side);
                    DS aoy = ds_neg(ds_mul(pdir.x, side));
                    DS box = ds_mul(ndir.y, side);
                    DS boy = ds_neg(ds_mul(ndir.x, side));
                    // u = p + a_off ; v = p + b_off  (p = a, the join vertex)
                    Pt u, v;
                    u.x = ds_add(a.x, aox); u.y = ds_add(a.y, aoy);
                    v.x = ds_add(a.x, box); v.y = ds_add(a.y, boy);
                    // tri slots: t = slot/3 (0,1,2), corner = slot%3
                    uint t = slot / 3;
                    uint cn = slot - t * 3;
                    Pt pos;
                    if (t == 0) {
                        // refine ? (p - a_off, u, v) : (p, u, v)
                        if (vp->refine > 0.5f) {
                            if (cn == 0) { pos.x = ds_sub(a.x, aox); pos.y = ds_sub(a.y, aoy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else {
                            if (cn == 0) pos = a; else if (cn == 1) pos = u; else pos = v;
                        }
                    } else if (t == 1) {
                        // refine ? (p - b_off, u, v) : degenerate
                        if (vp->refine > 0.5f) {
                            if (cn == 0) { pos.x = ds_sub(a.x, box); pos.y = ds_sub(a.y, boy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else { pos = a; }
                    } else {
                        // tip: denom = 1 + dot ; denom >= 0.125 -> (u, tip, v) else degenerate
                        DS denom = ds_add(one, dot);
                        if (ds_ge(denom, ds2(vp->c125[0], vp->c125[1]))) {
                            // tip = p + (a_off + b_off)/denom
                            DS sx = ds_add(aox, box);
                            DS sy = ds_add(aoy, boy);
                            DS tx2 = ds_div(sx, denom);
                            DS ty2 = ds_div(sy, denom);
                            Pt tip;
                            tip.x = ds_add(a.x, tx2); tip.y = ds_add(a.y, ty2);
                            if (cn == 0) pos = u; else if (cn == 1) pos = tip; else pos = v;
                        } else { pos = a; }
                    }
                    outp = pos; valid = true;
                }
            }
        }
    } else {
        // ---- end join (closed contours only) ----
        // find first & last non-degenerate edges
        int firstK = -1; int lastK = -1;
        Pt firstDir, lastDir, startPt;
        for (int k = 0; k < (int)edges_n; k++) {
            float4 qa = pts[pt_off + k];
            float4 qb = pts[pt_off + ((k + 1) % count)];
            Pt la2 = pt2(ds2(qa.x, qa.y), ds2(qa.z, qa.w));
            Pt lb2 = pt2(ds2(qb.x, qb.y), ds2(qb.z, qb.w));
            Pt aa = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], la2);
            Pt bb = pt_xf(mM[0],mM[1],mM[2],mM[3],mM[4],mM[5], lb2);
            DS ddx = ds_sub(bb.x, aa.x);
            DS ddy = ds_sub(bb.y, aa.y);
            DS ll = ds_sqrt(ds_add(ds_mul(ddx,ddx), ds_mul(ddy,ddy)));
            if (!ds_le(ll, ds2(vp->c1e9[0], vp->c1e9[1]))) {
                if (firstK < 0) {
                    firstK = k;
                    firstDir.x = ds_div(ddx, ll); firstDir.y = ds_div(ddy, ll);
                    startPt = aa;
                }
                lastK = k;
                lastDir.x = ds_div(ddx, ll); lastDir.y = ds_div(ddy, ll);
            }
        }
        if (firstK < 0 || lastK < 0 || firstK == lastK) {
            // single non-degenerate edge (or none): CPU emits strokeJoin(startPt,last,first)
            // with last==first dir -> turn ~0 -> typically nothing; collapse to startPt
            if (firstK >= 0) outp = startPt; else outp = pt2(ds2(0,0), ds2(0,0));
            valid = true;
        } else {
            // join at startPt between lastDir (prev/outgoing) and firstDir (next/incoming)
            // same join math as above with p = startPt, prev = lastDir, next = firstDir
            DS turn = ds_sub(ds_mul(lastDir.x, firstDir.y), ds_mul(lastDir.y, firstDir.x));
            DS dot = ds_add(ds_mul(lastDir.x, firstDir.x), ds_mul(lastDir.y, firstDir.y));
            DS absTurn = turn.hi < 0.0f ? ds_neg(turn) : turn;
            Pt p = startPt;
            if (ds_le(absTurn, ds2(vp->c1e9[0], vp->c1e9[1]))) {
                outp = p; valid = true;
            } else {
                DS side = ds_gt(turn, ds2(0.0f,0.0f)) ? halfW : ds_neg(halfW);
                DS aox = ds_mul(lastDir.y, side);
                DS aoy = ds_neg(ds_mul(lastDir.x, side));
                DS box = ds_mul(firstDir.y, side);
                DS boy = ds_neg(ds_mul(firstDir.x, side));
                Pt u, v;
                u.x = ds_add(p.x, aox); u.y = ds_add(p.y, aoy);
                v.x = ds_add(p.x, box); v.y = ds_add(p.y, boy);
                uint t = slot / 3;
                uint cn = slot - t * 3;
                Pt pos;
                if (t == 0) {
                    if (vp->refine > 0.5f) {
                        if (cn == 0) { pos.x = ds_sub(p.x, aox); pos.y = ds_sub(p.y, aoy); }
                        else if (cn == 1) pos = u; else pos = v;
                    } else {
                        if (cn == 0) pos = p; else if (cn == 1) pos = u; else pos = v;
                    }
                } else if (t == 1) {
                    if (vp->refine > 0.5f) {
                        if (cn == 0) { pos.x = ds_sub(p.x, box); pos.y = ds_sub(p.y, boy); }
                        else if (cn == 1) pos = u; else pos = v;
                    } else { pos = p; }
                } else {
                    DS denom = ds_add(one, dot);
                    if (ds_ge(denom, ds2(vp->c125[0], vp->c125[1]))) {
                        DS sx = ds_add(aox, box);
                        DS sy = ds_add(aoy, boy);
                        DS tx2 = ds_div(sx, denom);
                        DS ty2 = ds_div(sy, denom);
                        Pt tip;
                        tip.x = ds_add(p.x, tx2); tip.y = ds_add(p.y, ty2);
                        if (cn == 0) pos = u; else if (cn == 1) pos = tip; else pos = v;
                    } else { pos = p; }
                }
                outp = pos; valid = true;
            }
        }
    }

    if (!valid) { outp = pt2(ds2(0.0f,0.0f), ds2(0.0f,0.0f)); }

    // device transform S (ds) -> grid quantize -> NDC f32
    Pt d = pt_xf(mS[0],mS[1],mS[2],mS[3],mS[4],mS[5], outp);
    DS px = d.x, py = d.y;
    if (vp->grid > 0.5f) {
        // round(px*16)/16 in ds: scale by 16 (exact), round hi, /16
        DS sx = ds_mul_f32(px, 16.0f);
        DS sy = ds_mul_f32(py, 16.0f);
        float rx = round(sx.hi + sx.lo);
        float ry = round(sy.hi + sy.lo);
        px = ds2(rx * (1.0f/16.0f), 0.0f);
        py = ds2(ry * (1.0f/16.0f), 0.0f);
    }
    // NDC in ds then single f32 cast: x/W*2-1, 1-y/H*2
    DS w = ds2(vp->fbw, 0.0f);
    DS h = ds2(vp->fbh, 0.0f);
    DS nx = ds_sub(ds_mul_f32(ds_div(px, w), 2.0f), ds2(1.0f, 0.0f));
    DS ny = ds_sub(ds2(1.0f, 0.0f), ds_mul_f32(ds_div(py, h), 2.0f));
    o.pos = float4(nx.hi + nx.lo, ny.hi + ny.lo, 0.0f, 1.0f);
    o.col = float4(vp->color[0], vp->color[1], vp->color[2], vp->color[3]);
    return o;
}
