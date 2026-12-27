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
// Channel-aware mask bake: with clip levels channel-resident, bake passes
// bind the resolved channel attachments as textures and fold their product
// into coverage — the value tileMaterialize would have produced, without
// the extra fullscreen pass and commit.
static inline float4 tileCovTexRead(texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return t.read(uint2(uv));
}
static inline float tileChannelsSampled(constant uint& td, texture2d<float> cov1, texture2d<float> cov2, float2 p) {
    float4 c1 = tileCovTexRead(cov1, p);
    float4 c2 = tileCovTexRead(cov2, p);
    float c = c1.x;
    if (td > 1) c *= c1.y;
    if (td > 2) c *= c1.z;
    if (td > 3) c *= c1.w;
    if (td > 4) c *= c2.x;
    if (td > 5) c *= c2.y;
    if (td > 6) c *= c2.z;
    if (td > 7) c *= c2.w;
    return c;
}
fragment float4 mtlClipFragCov(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], texture2d<float> cov1 [[texture(1)]], texture2d<float> cov2 [[texture(2)]], constant uint& td [[buffer(0)]]) {
    float c = clipCoverage(clipTex, in.pos.xy) * tileChannelsSampled(td, cov1, cov2, in.pos.xy);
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

// ---- tile-deferred clip stack (attachment 1) -----------------------------
// Two RGBA8 MSAA attachments carry eight clip levels as coverage channels.
// Level k lives in attachment k/4, channel k%4; td (buffer 7) is the live
// level count, so stale deeper channels never enter the product.
static inline float tileChannels(constant uint& td, float4 cov1, float4 cov2) {
    float c = cov1.x;
    if (td > 1) c *= cov1.y;
    if (td > 2) c *= cov1.z;
    if (td > 3) c *= cov1.w;
    if (td > 4) c *= cov2.x;
    if (td > 5) c *= cov2.y;
    if (td > 6) c *= cov2.z;
    if (td > 7) c *= cov2.w;
    return c;
}
static inline float tileCoverage(constant uint& td, float4 cov1, float4 cov2, texture2d<float> clipTex, float2 p) {
    return tileChannels(td, cov1, cov2) * clipCoverage(clipTex, p);
}
fragment float4 mtlTileFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant uint& td [[buffer(7)]]) {
    return float4(in.col.rgb, in.col.a * tileCoverage(td, cov, cov2, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant BlendParams* bp [[buffer(0)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float base = bp->inset ? clipTex.read(uint2(in.pos.xy)).r : clipCoverage(clipTex, in.pos.xy);
    float aS = in.col.a * tileChannels(td, cov, cov2) * base;
    return blendCompose(*bp, in.col.rgb, aS, dst);
}
fragment float4 mtlTileGradFrag(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant uint& td [[buffer(7)]]) {
    return gradient(in, gp, stops, tileCoverage(td, cov, cov2, clipTex, in.pos.xy));
}
fragment float4 mtlTileGradFragBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    return gradientBlend(in, gp, stops, tileCoverage(td, cov, cov2, clipTex, in.pos.xy), bp, dst);
}
// Attachment-1-only variants: no live level ever reached channel 4 this
// frame, so the pass has no second coverage attachment and these frags
// skip the cov2 fetch entirely. td<=4 makes the cov2 product terms dead.
static inline float tileChannels1(constant uint& td, float4 cov1) {
    float c = cov1.x;
    if (td > 1) c *= cov1.y;
    if (td > 2) c *= cov1.z;
    if (td > 3) c *= cov1.w;
    return c;
}
static inline float tileCoverage1(constant uint& td, float4 cov1, texture2d<float> clipTex, float2 p) {
    return tileChannels1(td, cov1) * clipCoverage(clipTex, p);
}
fragment float4 mtlTileFrag1(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    return float4(in.col.rgb, in.col.a * tileCoverage1(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragBlend1(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant BlendParams* bp [[buffer(0)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float base = bp->inset ? clipTex.read(uint2(in.pos.xy)).r : clipCoverage(clipTex, in.pos.xy);
    float aS = in.col.a * tileChannels1(td, cov) * base;
    return blendCompose(*bp, in.col.rgb, aS, dst);
}
fragment float4 mtlTileGradFrag1(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant uint& td [[buffer(7)]]) {
    return gradient(in, gp, stops, tileCoverage1(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileGradFragBlend1(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    return gradientBlend(in, gp, stops, tileCoverage1(td, cov, clipTex, in.pos.xy), bp, dst);
}
// Channel clear/write for clip pushes. tc = {channel, write}: write!=0 sets
// the channel to 1 on stencil-gated samples, write==0 clears it to 0. Other
// channels pass through untouched so sibling clip levels stay live.
// mtlTileCov writes attachment 1 channels, mtlTileCov2 attachment 2; both
// take the channel index local to their attachment (level % 4).
struct TileCovOut { float4 c [[color(1)]]; };
fragment TileCovOut mtlTileCov(VOut in [[stage_in]], float4 d1 [[color(1)]], constant uint2& tc [[buffer(0)]]) {
    float4 c = d1;
    float v = tc.y == 0 ? 0.0 : 1.0;
    if (tc.x == 0) c.x = v; else if (tc.x == 1) c.y = v; else if (tc.x == 2) c.z = v; else c.w = v;
    TileCovOut o;
    o.c = c;
    return o;
}
struct TileCovOut2 { float4 c [[color(2)]]; };
fragment TileCovOut2 mtlTileCov2(VOut in [[stage_in]], float4 d2 [[color(2)]], constant uint2& tc [[buffer(0)]]) {
    float4 c = d2;
    float v = tc.y == 0 ? 0.0 : 1.0;
    if (tc.x == 0) c.x = v; else if (tc.x == 1) c.y = v; else if (tc.x == 2) c.z = v; else c.w = v;
    TileCovOut2 o;
    o.c = c;
    return o;
}

// R8 bit-packed channels (MSAA1 only): all eight clip levels live as bits
// in one R8 attachment's .r. Coverage is binary per level at one sample,
// so the channel product collapses to a mask test — every live bit set.
// Clip-buffer token mode (td bit31 set, low bits = clipID): attachment 1 is
// RGBA8 pack(cov, idHi, idLo, 1) and coverage is valid only where the
// stored clipID matches the draw's innermost clip.
static inline float tilePacked(constant uint& td, float4 cov) {
    if (td & 0x80000000u) {
        if (td & 0x40000000u) return 1.0;
        if (td & 0x20000000u) return 0.0;
        uint id = (uint(cov.g * 255.0 + 0.5) << 8) | uint(cov.b * 255.0 + 0.5);
        return id == (td & 0x7fffffffu) ? cov.r : 0.0;
    }
    uint b = uint(cov.r * 255.0 + 0.5);
    uint live = (1u << td) - 1u;
    return ((b & live) == live) ? 1.0 : 0.0;
}
static inline float tilePackedCoverage(constant uint& td, float4 cov, texture2d<float> clipTex, float2 p) {
    return tilePacked(td, cov) * clipCoverage(clipTex, p);
}
static inline float tilePackedSampled(constant uint& td, texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return tilePacked(td, t.read(uint2(uv)));
}
fragment float4 mtlTileFragR8(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    return float4(in.col.rgb, in.col.a * tilePackedCoverage(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragBlendR8(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant BlendParams* bp [[buffer(0)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float base = bp->inset ? clipTex.read(uint2(in.pos.xy)).r : clipCoverage(clipTex, in.pos.xy);
    float aS = in.col.a * tilePacked(td, cov) * base;
    return blendCompose(*bp, in.col.rgb, aS, dst);
}
fragment float4 mtlTileGradFragR8(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant uint& td [[buffer(7)]]) {
    return gradient(in, gp, stops, tilePackedCoverage(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileGradFragBlendR8(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> clipTex [[texture(0)]], float4 cov [[color(1)]], constant GradParams* gp [[buffer(0)]], constant float* stops [[buffer(1)]], constant BlendParams* bp [[buffer(2)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    return gradientBlend(in, gp, stops, tilePackedCoverage(td, cov, clipTex, in.pos.xy), bp, dst);
}
fragment float4 mtlClipFragCovR8(VOut in [[stage_in]], texture2d<float> clipTex [[texture(0)]], texture2d<float> cov8 [[texture(1)]], constant uint& td [[buffer(0)]]) {
    float c = clipCoverage(clipTex, in.pos.xy) * tilePackedSampled(td, cov8, in.pos.xy);
    return float4(c, c, c, c);
}
// Channel clear/write on the packed byte: tc = {channel 0-7, write}.
// Read-modify-write preserves the other seven levels' bits.
struct TileCovR8Out { float4 c [[color(1)]]; };
fragment TileCovR8Out mtlTileCovR8(VOut in [[stage_in]], float4 d [[color(1)]], constant uint2& tc [[buffer(0)]]) {
    uint b = uint(d.r * 255.0 + 0.5);
    const uint bit = 1u << tc.x;
    b = tc.y == 0 ? (b & ~bit) : (b | bit);
    TileCovR8Out o;
    o.c = float4(float(b) / 255.0, 0.0, 0.0, 1.0);
    return o;
}

// Clip-buffer update draw (validity-token mechanism): dst holds
// pack(cov, clipID) per pixel. The frag folds the parent's stored coverage —
// valid only where the stored ID is the parent's — and stamps its own ID.
// parentID == 0 means no live parent (outermost level): full silhouette
// coverage. Store-overwrite semantics mean no clears are ever needed; stale
// pixels fail the ID check and read as zero.
struct ClipBufU { uint parentID; uint myID; };
struct ClipBufOut { float4 c [[color(1)]]; };
fragment ClipBufOut mtlClipBufUpdate(VOut in [[stage_in]], float4 d [[color(1)]], constant ClipBufU& u [[buffer(0)]]) {
    uint did = (uint(d.g * 255.0 + 0.5) << 8) | uint(d.b * 255.0 + 0.5);
    // did == myID: re-emission reads this level's own previous write. The
    // stored coverage is still the parent's fold (ancestors cannot change
    // while this level sits on the stack), so keep it — the frag must be
    // idempotent or every ensure rebuild zeroes nested coverage.
    float pc = did == u.myID ? d.r : (u.parentID == 0 ? 1.0 : (did == u.parentID ? d.r : 0.0));
    ClipBufOut o;
    o.c = float4(pc, float((u.myID >> 8) & 255u) / 255.0, float(u.myID & 255u) / 255.0, 1.0);
    return o;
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

// ---- GPU stroke expansion (S2) -------------------------------------
// Chords-eligible strokes (join==0, cap==0, no stroke cubics) expand in
// the vertex shader from the flattened centerline. See stroke_expand_draft
// history; each of the 15 padded vertex slots per edge recomputes the edge.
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

// round() half away from zero on a ds value. round(hi) then correct with
// the exact residual (hi - rh) + lo, which stays small enough for f32.
static inline float dsRoundHalfAway(DS s) {
    float rh = round(s.hi);
    float rem = (s.hi - rh) + s.lo;
    if (rem > 0.5f) return rh + 1.0f;
    if (rem < -0.5f) return rh - 1.0f;
    return rh;
}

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
//   [0]=ncontours [1]=total_edges [2]=ncurved [3]=pad
//   contours: ncont * 4 u32 {pt_off, count, closed, end_off}
//             pt_off is the flat_pts index (all contours packed) and also
//             the global edge index base used for stroke_cubics matching
//   edges:    E * 2 u32 {contour_idx, i}
//   curved:   ncurved * 6 u32 {contour_idx, i, in.x, in.y, out.x, out.y}
//             dirs are f32 bit patterns; tangent (or chord-fallback) unit
//             vectors the CPU emit loop derives from stroke_cubics spans
// Vertex layout v2 (join/cap are stroke-uniform, carried in vp.spare):
//   join_kind 0=miter 1=round(disc) 2=bevel ; cap_kind 0=butt 1=round 2=square
//   J = join slots per join = join_kind==1 ? steps*3 : 9
//   edge stride = J + 6 (join region then quad)
//   per contour end region: closed -> J (seam join) ; open -> cap_kind==1 ?
//   steps*6 (two discs) : cap_kind==2 ? 12 (two quads) : 0

struct CurvedHit {
    bool found;
    float2 in;
    float2 out;
};

// Linear scan over the curved-edge table; ncurved is small (bounded by the
// number of sampled cubic edges in the stroke).
CurvedHit curvedLookup(device const uint* work, uint cbase, uint ncurved,
                       uint cidx, uint i) {
    CurvedHit h;
    h.found = false;
    h.in = float2(0.0f);
    h.out = float2(0.0f);
    for (uint r = 0; r < ncurved; r++) {
        uint o = cbase + r * 6;
        if (work[o] == cidx and work[o + 1] == i) {
            h.found = true;
            h.in = float2(as_type<float>(work[o + 2]), as_type<float>(work[o + 3]));
            h.out = float2(as_type<float>(work[o + 4]), as_type<float>(work[o + 5]));
            return h;
        }
    }
    return h;
}

vertex VOut mtlStrokeVert(uint vid [[vertex_id]],
                          device const float4* pts [[buffer(1)]],
                          device const uint* work [[buffer(2)]],
                          constant StrokeVP* vp [[buffer(3)]]) {
    VOut o;
    uint ncont = work[0];
    uint E = work[1];
    uint ncurved = work[2];
    uint cbase = 4 + ncont * 4 + E * 2;
    uint join_kind = uint(vp->spare[0] + 0.5f);
    uint cap_kind = uint(vp->spare[1] + 0.5f);
    uint steps = uint(vp->spare[2] + 0.5f);
    uint J = join_kind == 1 ? steps * 3 : 9;
    uint stride = J + 6;
    uint eRegion = E * stride;
    uint capFan = steps * 6;

    uint cidx, i;
    uint slot;
    bool is_end = false;
    uint end_slot = 0;
    if (vid < eRegion) {
        uint e = vid / stride;
        slot = vid - e * stride;
        uint eb = 4 + ncont * 4 + e * 2;
        cidx = work[eb];
        i = work[eb + 1];
    } else {
        uint rem = vid - eRegion;
        uint acc = 0;
        for (uint c = 0; c < ncont; c++) {
            uint rc = 4 + c * 4;
            uint es = work[rc + 2] != 0 ? J :
                (cap_kind == 1 ? capFan : (cap_kind == 2 ? 12u : 0u));
            if (rem >= acc and rem < acc + es) {
                cidx = c;
                end_slot = rem - acc;
                is_end = true;
                break;
            }
            acc += es;
        }
        if (!is_end) { cidx = 0; end_slot = 0; is_end = true; }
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
        // Curved-span record: tangent dirs the CPU emit loop derives from
        // stroke_cubics. in = dir at edge start, out = dir at edge end.
        CurvedHit cd = curvedLookup(work, cbase, ncurved, cidx, i);

        if (slot >= J) {
            // quad: 2 tris. Chord edges: (a+n, b+n, b-n),(a+n, b-n, a-n).
            // Curved edges use tangent normals: a-side perp(incoming),
            // b-side perp(outgoing) — CPU strokeTri pair, same corner order.
            if (degenerate) {
                outp = a; valid = true;
            } else {
                DS inv = ds_div(one, len);
                // chord normal fallback: n = perp(dir)*half
                DS cx = ds_mul(ds_mul(dy, inv), halfW);
                DS cy = ds_mul(ds_mul(dx, inv), halfW);
                DS nax, nay, nbx, nby;
                if (cd.found) {
                    DS inx = ds2(cd.in.x, 0.0f);
                    DS iny = ds2(cd.in.y, 0.0f);
                    DS outx = ds2(cd.out.x, 0.0f);
                    DS outy = ds2(cd.out.y, 0.0f);
                    nax = ds_neg(ds_mul(iny, halfW)); nay = ds_mul(inx, halfW);
                    nbx = ds_neg(ds_mul(outy, halfW)); nby = ds_mul(outx, halfW);
                } else {
                    nax = ds_neg(cx); nay = cy;
                    nbx = nax; nby = nay;
                }
                // corner select: qs = slot-J in 0..5
                // c0: a+na ; c1: b+nb ; c2: b-nb ; c3: a+na ; c4: b-nb ; c5: a-na
                uint qs = slot - J;
                Pt base; DS sx, sy;
                if (qs == 0 || qs == 3) { base = a; sx = nax; sy = nay; }
                else if (qs == 1) { base = b; sx = nbx; sy = nby; }
                else if (qs == 2 || qs == 4) { base = b; sx = ds_neg(nbx); sy = ds_neg(nby); }
                else { base = a; sx = ds_neg(nax); sy = ds_neg(nay); }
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
            if (join_kind == 1) {
                // round join: full disc fan at the edge start, emitted for
                // every non-first non-degenerate edge (CPU strokeJoin returns
                // strokeDisc before any turn test when scale == null).
                if (degenerate || pk < 0) {
                    outp = a; valid = true;
                } else {
                    uint ft = slot / 3;
                    uint fcn = slot - ft * 3;
                    float alpha = 6.28318530718f / float(steps);
                    float c0 = cos(float(ft) * alpha);
                    float s0 = sin(float(ft) * alpha);
                    float c1, s1;
                    if (ft + 1 == steps) { c1 = 1.0f; s1 = 0.0f; }
                    else { c1 = cos(float(ft + 1) * alpha); s1 = sin(float(ft + 1) * alpha); }
                    DS ox = ds_mul_f32(halfW, c0);
                    DS oy = ds_mul_f32(halfW, s0);
                    DS ox1 = ds_mul_f32(halfW, c1);
                    DS oy1 = ds_mul_f32(halfW, s1);
                    Pt pos;
                    if (fcn == 0) pos = a;
                    else if (fcn == 1) { pos.x = ds_add(a.x, ox); pos.y = ds_add(a.y, oy); }
                    else { pos.x = ds_add(a.x, ox1); pos.y = ds_add(a.y, oy1); }
                    outp = pos; valid = true;
                }
            } else if (degenerate || pk < 0) {
                outp = a; valid = true; // degenerate: collapse to a
            } else {
                // next dir = current edge's incoming dir: tangent for curved
                // edges, chord dir otherwise (CPU strokeJoin's `incoming`).
                Pt ndir;
                if (cd.found) {
                    ndir.x = ds2(cd.in.x, 0.0f);
                    ndir.y = ds2(cd.in.y, 0.0f);
                } else {
                    DS inv2 = ds_div(one, len);
                    ndir.x = ds_mul(dx, inv2);
                    ndir.y = ds_mul(dy, inv2);
                }
                // prev dir = previous edge's outgoing dir (tangent-aware).
                CurvedHit pcd = curvedLookup(work, cbase, ncurved, cidx, uint(pk));
                if (pcd.found) {
                    pdir.x = ds2(pcd.out.x, 0.0f);
                    pdir.y = ds2(pcd.out.y, 0.0f);
                }
                // turn = prev.x*next.y - prev.y*next.x ; dot = prev·next
                DS turn = ds_sub(ds_mul(pdir.x, ndir.y), ds_mul(pdir.y, ndir.x));
                DS dot = ds_add(ds_mul(pdir.x, ndir.x), ds_mul(pdir.y, ndir.y));
                // |turn| < 1e-9 -> nothing (degenerate output)
                DS absTurn = turn.hi < 0.0f ? ds_neg(turn) : turn;
                if (ds_lt(absTurn, ds2(vp->c1e9[0], vp->c1e9[1]))) {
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
                        // join 0 only: refine ? (p - a_off, u, v) : (p, u, v)
                        // join 2 (bevel) always takes the plain (p, u, v) tri.
                        if (vp->refine > 0.5f and join_kind == 0) {
                            if (cn == 0) { pos.x = ds_sub(a.x, aox); pos.y = ds_sub(a.y, aoy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else {
                            if (cn == 0) pos = a; else if (cn == 1) pos = u; else pos = v;
                        }
                    } else if (t == 1) {
                        // refine ? (p - b_off, u, v) : degenerate (join 0 only)
                        if (vp->refine > 0.5f and join_kind == 0) {
                            if (cn == 0) { pos.x = ds_sub(a.x, box); pos.y = ds_sub(a.y, boy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else { pos = a; }
                    } else {
                        // tip (join 0 only): denom = 1 + dot ; denom >= 0.125 -> (u, tip, v)
                        DS denom = ds_add(one, dot);
                        if (join_kind == 0 and ds_ge(denom, ds2(vp->c125[0], vp->c125[1]))) {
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
        // ---- end region: closed seam join or open caps ----
        // find first & last non-degenerate edges, their dirs and endpoints
        int firstK = -1; int lastK = -1;
        Pt firstDir, lastDir, startPt, endPt;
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
                endPt = bb;
            }
        }
        // Tangent-aware end dirs: CPU `first` is the first edge's incoming
        // dir and `last` the last edge's outgoing dir — curved spans carry
        // span.direction() values instead of chord dirs.
        if (firstK >= 0) {
            CurvedHit fcd = curvedLookup(work, cbase, ncurved, cidx, uint(firstK));
            if (fcd.found) {
                firstDir.x = ds2(fcd.in.x, 0.0f);
                firstDir.y = ds2(fcd.in.y, 0.0f);
            }
        }
        if (lastK >= 0) {
            CurvedHit lcd = curvedLookup(work, cbase, ncurved, cidx, uint(lastK));
            if (lcd.found) {
                lastDir.x = ds2(lcd.out.x, 0.0f);
                lastDir.y = ds2(lcd.out.y, 0.0f);
            }
        }
        if (closed != 0) {
            // seam join at startPt between lastDir (prev) and firstDir (next)
            if (join_kind == 1) {
                // round join: disc at the seam vertex whenever any
                // non-degenerate edge exists (even a single one).
                if (firstK < 0) {
                    outp = pt2(ds2(0,0), ds2(0,0)); valid = true;
                } else {
                    uint ft = end_slot / 3;
                    uint fcn = end_slot - ft * 3;
                    float alpha = 6.28318530718f / float(steps);
                    float c0 = cos(float(ft) * alpha);
                    float s0 = sin(float(ft) * alpha);
                    float c1, s1;
                    if (ft + 1 == steps) { c1 = 1.0f; s1 = 0.0f; }
                    else { c1 = cos(float(ft + 1) * alpha); s1 = sin(float(ft + 1) * alpha); }
                    DS ox = ds_mul_f32(halfW, c0);
                    DS oy = ds_mul_f32(halfW, s0);
                    DS ox1 = ds_mul_f32(halfW, c1);
                    DS oy1 = ds_mul_f32(halfW, s1);
                    Pt pos;
                    if (fcn == 0) pos = startPt;
                    else if (fcn == 1) { pos.x = ds_add(startPt.x, ox); pos.y = ds_add(startPt.y, oy); }
                    else { pos.x = ds_add(startPt.x, ox1); pos.y = ds_add(startPt.y, oy1); }
                    outp = pos; valid = true;
                }
            } else if (firstK < 0 || lastK < 0 || firstK == lastK) {
                // single non-degenerate edge (or none): CPU emits
                // strokeJoin(startPt,last,first) with last==first dir ->
                // turn ~0 -> nothing; collapse to startPt.
                if (firstK >= 0) outp = startPt; else outp = pt2(ds2(0,0), ds2(0,0));
                valid = true;
            } else {
                DS turn = ds_sub(ds_mul(lastDir.x, firstDir.y), ds_mul(lastDir.y, firstDir.x));
                DS dot = ds_add(ds_mul(lastDir.x, firstDir.x), ds_mul(lastDir.y, firstDir.y));
                DS absTurn = turn.hi < 0.0f ? ds_neg(turn) : turn;
                Pt p = startPt;
                if (ds_lt(absTurn, ds2(vp->c1e9[0], vp->c1e9[1]))) {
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
                    uint t = end_slot / 3;
                    uint cn = end_slot - t * 3;
                    Pt pos;
                    if (t == 0) {
                        if (vp->refine > 0.5f and join_kind == 0) {
                            if (cn == 0) { pos.x = ds_sub(p.x, aox); pos.y = ds_sub(p.y, aoy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else {
                            if (cn == 0) pos = p; else if (cn == 1) pos = u; else pos = v;
                        }
                    } else if (t == 1) {
                        if (vp->refine > 0.5f and join_kind == 0) {
                            if (cn == 0) { pos.x = ds_sub(p.x, box); pos.y = ds_sub(p.y, boy); }
                            else if (cn == 1) pos = u; else pos = v;
                        } else { pos = p; }
                    } else {
                        DS denom = ds_add(one, dot);
                        if (join_kind == 0 and ds_ge(denom, ds2(vp->c125[0], vp->c125[1]))) {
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
        } else {
            // open contour caps; nothing when firstK < 0 (all degenerate)
            if (firstK < 0) {
                outp = pt2(ds2(0,0), ds2(0,0)); valid = true;
            } else if (cap_kind == 1) {
                // two full discs: [0,steps*3) at startPt, rest at endPt
                bool second = end_slot >= steps * 3;
                uint ft = (second ? end_slot - steps * 3 : end_slot) / 3;
                uint fcn = (second ? end_slot - steps * 3 : end_slot) - ft * 3;
                Pt pc = second ? endPt : startPt;
                float alpha = 6.28318530718f / float(steps);
                float c0 = cos(float(ft) * alpha);
                float s0 = sin(float(ft) * alpha);
                float c1, s1;
                if (ft + 1 == steps) { c1 = 1.0f; s1 = 0.0f; }
                else { c1 = cos(float(ft + 1) * alpha); s1 = sin(float(ft + 1) * alpha); }
                DS ox = ds_mul_f32(halfW, c0);
                DS oy = ds_mul_f32(halfW, s0);
                DS ox1 = ds_mul_f32(halfW, c1);
                DS oy1 = ds_mul_f32(halfW, s1);
                Pt pos;
                if (fcn == 0) pos = pc;
                else if (fcn == 1) { pos.x = ds_add(pc.x, ox); pos.y = ds_add(pc.y, oy); }
                else { pos.x = ds_add(pc.x, ox1); pos.y = ds_add(pc.y, oy1); }
                outp = pos; valid = true;
            } else if (cap_kind == 2) {
                // two square caps: strokeQuad(p, p + outward*half, half)
                // [0,6) start cap outward = -firstDir ; [6,12) end = +lastDir
                bool second = end_slot >= 6;
                uint qs = second ? end_slot - 6 : end_slot;
                Pt pc = second ? endPt : startPt;
                Pt od = second ? lastDir : pt2(ds_neg(firstDir.x), ds_neg(firstDir.y));
                // n = half * perp(od) = half*(-od.y, od.x) ; tip = pc + od*half
                DS nx = ds_neg(ds_mul(od.y, halfW));
                DS ny = ds_mul(od.x, halfW);
                DS txx = ds_mul(od.x, halfW);
                DS tyy = ds_mul(od.y, halfW);
                // corners: (p+n, tip+n, tip-n), (p+n, tip-n, p-n)
                Pt tip;
                tip.x = ds_add(pc.x, txx); tip.y = ds_add(pc.y, tyy);
                Pt pos;
                if (qs == 0 || qs == 3) { pos.x = ds_add(pc.x, nx); pos.y = ds_add(pc.y, ny); }
                else if (qs == 1) { pos.x = ds_add(tip.x, nx); pos.y = ds_add(tip.y, ny); }
                else if (qs == 2 || qs == 4) { pos.x = ds_sub(tip.x, nx); pos.y = ds_sub(tip.y, ny); }
                else { pos.x = ds_sub(pc.x, nx); pos.y = ds_sub(pc.y, ny); }
                outp = pos; valid = true;
            } else {
                outp = pt2(ds2(0,0), ds2(0,0)); valid = true;
            }
        }
    }

    if (!valid) { outp = pt2(ds2(0.0f,0.0f), ds2(0.0f,0.0f)); }

    // device transform S (ds) -> grid quantize -> NDC f32
    Pt d = pt_xf(mS[0],mS[1],mS[2],mS[3],mS[4],mS[5], outp);
    DS px = d.x, py = d.y;
    if (vp->grid > 0.5f) {
        // round(px*16)/16 in ds: scale by 16 (exact), round the ds value
        // half-away-from-zero without a premature f32 sum, /16 exact.
        DS sx = ds_mul_f32(px, 16.0f);
        DS sy = ds_mul_f32(py, 16.0f);
        float rx = dsRoundHalfAway(sx);
        float ry = dsRoundHalfAway(sy);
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
