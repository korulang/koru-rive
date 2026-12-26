#include <metal_stdlib>
using namespace metal;
struct Vtx { packed_float2 pos; packed_float4 col; };
struct VOut { float4 pos [[position]]; float4 col; };
vertex VOut mtlVert(uint vid [[vertex_id]], constant Vtx* verts [[buffer(0)]]) {
    Vtx v = verts[vid];
    VOut o; o.pos = float4(v.pos, 0.0, 1.0); o.col = v.col; return o;
}
static inline float clipCoverage(texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return t.read(uint2(uv)).a;
}
fragment float4 mtlFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]]) {
    return float4(in.col.rgb, in.col.a * clipCoverage(clipTex, in.pos.xy));
}
// Device-space horizontal segment (left, right, center y, radius).
fragment float4 mtlCapsuleFrag(VOut in [[stage_in]], constant float4& capsule [[buffer(0)]]) {
    float2 nearest = float2(clamp(in.pos.x, capsule.x, capsule.y), capsule.z);
    float coverage = saturate(capsule.w + 0.5 - distance(in.pos.xy, nearest));
    return float4(in.col.rgb, in.col.a * coverage);
}
fragment float4 mtlClipFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]]) {
    float c = clipCoverage(clipTex, in.pos.xy);
    return float4(c, c, c, c);
}
// The root clip is opaque at each covered sample. BGRA8 resolve
// divides by four, so each sample contributes a distinct bit to red.
// Keep alpha as ordinary coverage for all other consumers.
fragment float4 mtlMajorityClip(VOut in [[stage_in]], uint sid [[sample_id]]) {
    return float4(float(4u << sid) / 255.0, 0, 0, 1);
}
static inline float majorityCoverage(texture2d<float> t, float2 p, uint sid) {
    float4 mask = t.read(uint2(p));
    uint bits = uint(round(mask.r * 255));
    return popcount(bits) == 3 ? float((bits >> sid) & 1u) : mask.a;
}
struct GradParams { float4 inv0; float4 inv1; float4 grad; float4 misc; };
static inline float4 gradient(VOut in, constant GradParams* gp, constant float* stops, float clip) {
    float2 f = in.pos.xy;
    float2 l = float2(gp->inv0.x * f.x + gp->inv0.z * f.y + gp->inv1.x,
                      gp->inv0.y * f.x + gp->inv0.w * f.y + gp->inv1.y);
    float t;
    if (gp->inv1.z < 0.5) {
        float2 d = gp->grad.zw - gp->grad.xy;
        float l2 = dot(d, d);
        t = l2 > 1e-12 ? dot(l - gp->grad.xy, d) / l2 : 0.0;
    } else if (gp->inv1.z < 1.5) {
        float r = length(gp->grad.zw - gp->grad.xy);
        t = r > 1e-9 ? length(l - gp->grad.xy) / r : 0.0;
    } else {
        t = atan2(l.y, l.x) / 6.28318530718;
        t -= floor(t);
    }
    t = clamp(t, 0.0, 1.0);
    int n = int(gp->inv1.w + 0.5);
    if (n <= 0) return float4(0.0);
    int i = 0;
    while (i + 1 < n && stops[(i + 1) * 5 + 4] < t) i += 1;
    float4 c0 = float4(stops[i * 5 + 0], stops[i * 5 + 1], stops[i * 5 + 2], stops[i * 5 + 3]);
    if (i + 1 >= n) return float4(c0.rgb, c0.a * gp->misc.x * clip);
    float4 c1 = float4(stops[(i + 1) * 5 + 0], stops[(i + 1) * 5 + 1], stops[(i + 1) * 5 + 2], stops[(i + 1) * 5 + 3]);
    float pi = stops[i * 5 + 4];
    float pj = stops[(i + 1) * 5 + 4];
    float u = pj > pi ? clamp((t - pi) / (pj - pi), 0.0, 1.0) : 0.0;
    float4 c = mix(c0, c1, u);
    return float4(c.rgb, c.a * gp->misc.x * clip);
}
fragment float4 mtlGradFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]]) {
    return gradient(in, gp, stops, clipCoverage(clipTex, in.pos.xy));
}
fragment float4 mtlMajorityGrad(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]]) {
    return gradient(in, gp, stops, majorityCoverage(clipTex, in.pos.xy, sid));
}

// ---- programmable blending (LEG 2) -------------------------------------
// W3C compositing-1: Cs' = (1-aB)Cs + aB*B(Cb,Cs) applied in place, then
// src-over. dst arrives premultiplied via [[color(0)]]; cs/aS are straight.
// mode = rive BlendMode (blend_mode.hpp): 12 additive (PLS semantics:
// srcOver whose dst attenuation uses aS*(1-amt) while src adds at full
// premul), 14..28 the W3C separable + HSL modes, anything else -> srcOver.
struct BlendParams { uint mode; float amt; uint inset; };
static float blendLumC(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
static float3 blendClipC(float3 c) {
    float l = blendLumC(c);
    float n = min(c.r, min(c.g, c.b));
    float x = max(c.r, max(c.g, c.b));
    if (n < 0.0) c = l + (c - l) * (l / (l - n));
    if (x > 1.0) c = l + (c - l) * ((1.0 - l) / (x - l));
    return c;
}
static float3 blendSetLum(float3 c, float l) { return blendClipC(c + (l - blendLumC(c))); }
static float3 blendSetSat(float3 c, float s) {
    float mx = max(c.r, max(c.g, c.b));
    float mn = min(c.r, min(c.g, c.b));
    if (mx > mn) c = (c - mn) * (s / (mx - mn));
    return c;
}
static float blendSatC(float3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
static float blendSoftD(float x) { return x <= 0.25 ? x * ((16.0 * x - 12.0) * x + 4.0) : sqrt(x); }
static float blendHardF(float cb, float cs) { return cs <= 0.5 ? 2.0 * cb * cs : cb + (2.0 * cs - 1.0) - cb * (2.0 * cs - 1.0); }
static float blendOverF(float cb, float cs) { return cb <= 0.5 ? 2.0 * cb * cs : cs + (2.0 * cb - 1.0) - cs * (2.0 * cb - 1.0); }
static float blendDodgeF(float cb, float cs) {
    if (cb == 0.0) return 0.0;
    if (cs == 1.0) return 1.0;
    return min(1.0, cb / (1.0 - cs));
}
static float blendBurnF(float cb, float cs) {
    if (cb == 1.0) return 1.0;
    if (cs == 0.0) return 0.0;
    return 1.0 - min(1.0, (1.0 - cb) / cs);
}
static float blendSoftF(float cb, float cs) {
    if (cs <= 0.5) return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
    return cb + (2.0 * cs - 1.0) * (blendSoftD(cb) - cb);
}
static float3 blendB(uint mode, float3 cb, float3 cs) {
    float3 r = cs;
    if (mode == 14u) r = cb + cs - cb * cs;
    else if (mode == 15u) r = float3(blendOverF(cb.r, cs.r), blendOverF(cb.g, cs.g), blendOverF(cb.b, cs.b));
    else if (mode == 16u) r = min(cb, cs);
    else if (mode == 17u) r = max(cb, cs);
    else if (mode == 18u) r = float3(blendDodgeF(cb.r, cs.r), blendDodgeF(cb.g, cs.g), blendDodgeF(cb.b, cs.b));
    else if (mode == 19u) r = float3(blendBurnF(cb.r, cs.r), blendBurnF(cb.g, cs.g), blendBurnF(cb.b, cs.b));
    else if (mode == 20u) r = float3(blendHardF(cb.r, cs.r), blendHardF(cb.g, cs.g), blendHardF(cb.b, cs.b));
    else if (mode == 21u) r = float3(blendSoftF(cb.r, cs.r), blendSoftF(cb.g, cs.g), blendSoftF(cb.b, cs.b));
    else if (mode == 22u) r = abs(cb - cs);
    else if (mode == 23u) r = cb + cs - 2.0 * cb * cs;
    else if (mode == 24u) r = cb * cs;
    else if (mode == 25u) r = blendSetLum(blendSetSat(cs, blendSatC(cb)), blendLumC(cb));
    else if (mode == 26u) r = blendSetLum(blendSetSat(cb, blendSatC(cs)), blendLumC(cb));
    else if (mode == 27u) r = blendSetLum(cs, blendLumC(cb));
    else if (mode == 28u) r = blendSetLum(cb, blendLumC(cs));
    return r;
}
static float4 blendCompose(BlendParams bp, float3 cs, float aS, float4 dst) {
    if (bp.mode == 12u) {
        // ORACLE-EXPERIMENT: canvas2d 'lighter' is binary — nonzero amount composes full addition
        float ae = bp.amt > 0.0 ? 0.0 : aS;
        return float4(cs * aS + dst.rgb * (1.0 - ae), ae + dst.a * (1.0 - ae));
    }
    float aB = dst.a;
    float3 cb = aB > 0.000001 ? dst.rgb / aB : float3(0.0);
    float3 b = blendB(bp.mode, cb, cs);
    float3 co = aS * (1.0 - aB) * cs + aS * aB * b + (1.0 - aS) * aB * cb;
    return float4(co, aS + aB * (1.0 - aS));
}
fragment float4 mtlFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant BlendParams* bp [[buffer(0)]], float4 dst [[color(0)]]) {
    float coverage = bp->inset ? clipTex.read(uint2(in.pos.xy)).r : clipCoverage(clipTex, in.pos.xy);
    float aS = in.col.a * coverage;
    return blendCompose(*bp, in.col.rgb, aS, dst);
}
static inline float4 gradientBlend(VOut in, constant GradParams* gp, constant float* stops, float clip, constant BlendParams* bp, float4 dst) {
    float2 f = in.pos.xy;
    float2 l = float2(gp->inv0.x * f.x + gp->inv0.z * f.y + gp->inv1.x,
                      gp->inv0.y * f.x + gp->inv0.w * f.y + gp->inv1.y);
    float t;
    if (gp->inv1.z < 0.5) {
        float2 d = gp->grad.zw - gp->grad.xy;
        float l2 = dot(d, d);
        t = l2 > 1e-12 ? dot(l - gp->grad.xy, d) / l2 : 0.0;
    } else if (gp->inv1.z < 1.5) {
        float r = length(gp->grad.zw - gp->grad.xy);
        t = r > 1e-9 ? length(l - gp->grad.xy) / r : 0.0;
    } else {
        t = atan2(l.y, l.x) / 6.28318530718;
        t -= floor(t);
    }
    t = clamp(t, 0.0, 1.0);
    int n = int(gp->inv1.w + 0.5);
    if (n <= 0) return dst;
    int i = 0;
    while (i + 1 < n && stops[(i + 1) * 5 + 4] < t) i += 1;
    float4 c0 = float4(stops[i * 5 + 0], stops[i * 5 + 1], stops[i * 5 + 2], stops[i * 5 + 3]);
    if (i + 1 >= n) {
        float4 c = float4(c0.rgb, c0.a * gp->misc.x * clip);
        return blendCompose(*bp, c.rgb, c.a, dst);
    }
    float4 c1 = float4(stops[(i + 1) * 5 + 0], stops[(i + 1) * 5 + 1], stops[(i + 1) * 5 + 2], stops[(i + 1) * 5 + 3]);
    float pi = stops[i * 5 + 4];
    float pj = stops[(i + 1) * 5 + 4];
    float u = pj > pi ? clamp((t - pi) / (pj - pi), 0.0, 1.0) : 0.0;
    float4 c = mix(c0, c1, u);
    float4 cs = float4(c.rgb, c.a * gp->misc.x * clip);
    return blendCompose(*bp, cs.rgb, cs.a, dst);
}
fragment float4 mtlGradFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], float4 dst [[color(0)]]) {
    return gradientBlend(in, gp, stops, clipCoverage(clipTex, in.pos.xy), bp, dst);
}
fragment float4 mtlMajorityGradBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], float4 dst [[color(0)]]) {
    return gradientBlend(in, gp, stops, majorityCoverage(clipTex, in.pos.xy, sid), bp, dst);
}


// Keep the original entry points above unchanged. Even an untaken tile
// guard changes ordinary gradient blend output on Metal (Echo ticks 3 and 8).
static inline bool activeTile(device const uint* tiles, float2 position) {
    uint2 tile = uint2(position) >> 5;
    return !tiles[0] || tiles[1 + tile.y * (tiles[0] & 0x7fffffffu) + tile.x] != 0;
}
// A tagged directory binds immutable 32x32 RG tiles of the resolved
// mask. Preserve both the inset/majority channel and ordinary alpha.
static inline float4 replayClip(texture2d<float> t, float2 p, device const uint* tiles) {
    if (t.get_width() == 1 && t.get_height() == 1) return t.read(uint2(0));
    uint2 xy = uint2(p);
    if (!(tiles[0] & 0x80000000u)) return t.read(xy);
    uint slot = tiles[1 + (xy.y >> 5) * (tiles[0] & 0x7fffffffu) + (xy.x >> 5)] - 1;
    uint2 uv = (uint2(slot & 31, slot >> 5) << 5) + (xy & 31);
    return t.read(uv).rggg;
}
fragment float4 regionalFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return float4(in.col.rgb, in.col.a * replayClip(clipTex, in.pos.xy, tiles).a);
}
fragment float4 regionalCapsuleFrag(VOut in [[stage_in]], constant float4& capsule [[buffer(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    float2 nearest = float2(clamp(in.pos.x, capsule.x, capsule.y), capsule.z);
    float coverage = saturate(capsule.w + 0.5 - distance(in.pos.xy, nearest));
    return float4(in.col.rgb, in.col.a * coverage);
}
static inline float regionalMajorityCoverage(texture2d<float> t, float2 p, uint sid, device const uint* tiles) {
    float4 mask = replayClip(t, p, tiles);
    uint bits = uint(round(mask.r * 255));
    return popcount(bits) == 3 ? float((bits >> sid) & 1u) : mask.a;
}
fragment float4 regionalGradFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return gradient(in, gp, stops, replayClip(clipTex, in.pos.xy, tiles).a);
}
fragment float4 regionalMajorityGrad(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return gradient(in, gp, stops, regionalMajorityCoverage(clipTex, in.pos.xy, sid, tiles));
}
fragment float4 regionalFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant BlendParams* bp [[buffer(0)]], float4 dst [[color(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    float coverage = bp->inset ? replayClip(clipTex, in.pos.xy, tiles).r : replayClip(clipTex, in.pos.xy, tiles).a;
    float aS = in.col.a * coverage;
    return blendCompose(*bp, in.col.rgb, aS, dst);
}
fragment float4 regionalGradFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], float4 dst [[color(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return gradientBlend(in, gp, stops, replayClip(clipTex, in.pos.xy, tiles).a, bp, dst);
}
fragment float4 regionalMajorityGradBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], float4 dst [[color(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return gradientBlend(in, gp, stops, regionalMajorityCoverage(clipTex, in.pos.xy, sid, tiles), bp, dst);
}

// Sum resolved premultiplied bytes exactly. 32 * 255 fits in ushort.
// Keep the two encoders separate so no texture needs read-write access.
kernel void coverageAdd(texture2d<float, access::read> src [[texture(0)]],
                        device ushort4 *sum [[buffer(0)]],
                        constant uint &phase [[buffer(1)]], device const uint* tiles [[buffer(2)]],
                        uint2 p [[thread_position_in_grid]]) {
    // Charge invariant pixels once per 16-phase grid, using its full anchor.
    bool fixed = !activeTile(tiles, float2(p));
    if (fixed && (phase & 15u)) return;
    uint i = p.y * src.get_width() + p.x;
    ushort4 bytes = ushort4(rint(src.read(p) * 255.0f));
    if (fixed) bytes *= 16;
    sum[i] = phase == 0 ? bytes : sum[i] + bytes;
}
kernel void coverageResolve(texture2d<float, access::write> dst [[texture(0)]],
                            device const ushort4 *sum [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    uint i = p.y * dst.get_width() + p.x;
    dst.write(rint(float4(sum[i]) / 32.0f) / 255.0f, p);
}

kernel void packReplayMask(texture2d<float, access::read> src [[texture(0)]],
                           texture2d<float, access::write> dst [[texture(1)]],
                           device const uint* origins [[buffer(0)]], uint3 t [[thread_position_in_grid]]) {
    uint entry = origins[t.z];
    if (!entry) return;
    uint tile = entry - 1;
    uint2 p = (uint2(tile & 65535u, tile >> 16) << 5) + t.xy;
    if (p.x >= src.get_width() || p.y >= src.get_height()) return;
    uint2 uv = (uint2(t.z & 31, t.z >> 5) << 5) + t.xy;
    dst.write(src.read(p).raaa, uv);
}

// The coarse 32px support still determines accumulation and mask addressing.
// Interior cells outside the finer edge support reuse this grid's anchor.
kernel void coverageAddCells(texture2d<float, access::read> src [[texture(0)]],
                             device ushort4 *sum [[buffer(0)]], constant uint &phase [[buffer(1)]],
                             device const uint *tiles [[buffer(2)]], device uint *cache [[buffer(3)]],
                             uint2 p [[thread_position_in_grid]]) {
    uint entry = tiles[1 + (p.y >> 5) * tiles[0] + (p.x >> 5)];
    bool first = !(phase & 15u);
    if (!entry && !first) return;
    uint i = p.y * src.get_width() + p.x;
    ushort4 bytes;
    if (!entry) {
        bytes = ushort4(rint(src.read(p) * 255.0f)) * 16;
    } else {
        uint2 xy = p & 31u;
        uint bit = (xy.y >> 3) * (32 >> 3) + (xy.x >> 3);
        uint base = (entry - 1) * 1026u;
        bool moving = cache[base + (bit >> 5)] & (1u << (bit & 31u));
        uint k = base + 2 + xy.y * 32 + xy.x;
        if (first || moving) {
            bytes = ushort4(rint(src.read(p) * 255.0f));
            if (!moving) cache[k] = as_type<uint>(uchar4(bytes));
        } else {
            bytes = ushort4(as_type<uchar4>(cache[k]));
        }
    }
    sum[i] = phase == 0 ? bytes : sum[i] + bytes;
}
