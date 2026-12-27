#include <metal_stdlib>
using namespace metal;
struct VTx { float2 pos; float2 uv; };
struct VOut { float4 pos [[position]]; float2 uv; };
vertex VOut mtlVertT(uint vid [[vertex_id]], constant VTx* v [[buffer(0)]]) {
    VTx t = v[vid];
    VOut o; o.pos = float4(t.pos, 0.0, 1.0); o.uv = t.uv; return o;
}
static inline float clipCoverage(texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return t.read(uint2(uv)).a;
}
static inline float4 imageColor(float4 t, float opacity) {
    float a = t.a * opacity;
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return float4(rgb, a);
}

// Match rive::gpu::MIP_MAP_LOD_BIAS. Single-level sources stay at level zero.
fragment float4 mtlFragT(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]]) {
    return imageColor(tx.sample(smp, in.uv, bias(-0.5f)), *imgOp * clipCoverage(clipTex, in.pos.xy));
}

// The rasterized quad covers whole pixels. Evaluate the original rectangle's
// overlap separately so coincident edges composite as two independent layers.
fragment float4 mtlFragCanvas(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]],
                              texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]],
                              constant float& opacity [[buffer(0)]], constant float4& rect [[buffer(1)]]) {
    float2 p = in.pos.xy;
    float2 lo = max(p - 0.5, min(rect.xy, rect.zw));
    float2 hi = min(p + 0.5, max(rect.xy, rect.zw));
    float2 overlap = saturate(hi - lo);
    float2 uv = (p - rect.xy) / (rect.zw - rect.xy);
    // Rive's rectangular coverage uses the limiting edge at a corner.
    // Multiplying the two ramps attenuates the same corner twice.
    float coverage = min(overlap.x, overlap.y);
    return imageColor(tx.sample(smp, uv), opacity * coverage * clipCoverage(clipTex, p));
}

// Blend helpers duplicated from MTL_SHADER (separate library; same W3C
// compositing-1 math — see the comment block there).
struct BlendParams { uint mode; float amt; };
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
        float ae = aS * (1.0 - bp.amt);
        return float4(cs * aS + dst.rgb * (1.0 - ae), ae + dst.a * (1.0 - ae));
    }
    float aB = dst.a;
    float3 cb = aB > 0.000001 ? dst.rgb / aB : float3(0.0);
    float3 b = blendB(bp.mode, cb, cs);
    float3 co = aS * (1.0 - aB) * cs + aS * aB * b + (1.0 - aS) * aB * cb;
    return float4(co, aS + aB * (1.0 - aS));
}
fragment float4 mtlFragTBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], constant BlendParams* bp [[buffer(1)]], float4 dst [[color(0)]]) {
    float4 t = tx.sample(smp, in.uv, bias(-0.5f));
    float a = t.a * (*imgOp) * clipCoverage(clipTex, in.pos.xy);
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return blendCompose(*bp, rgb, a, dst);
}

// Tile-deferred clip channels on attachments 1+2 — same product as path.metal.
static inline float tileChannels(constant uint& td, float4 cov1, float4 cov2) {
    if (td & 0x80000000u) {
        if (td & 0x40000000u) return 1.0;
        if (td & 0x20000000u) return 0.0;
        uint id = (uint(cov1.g * 255.0 + 0.5) << 8) | uint(cov1.b * 255.0 + 0.5);
        return id == (td & 0x7fffffffu) ? cov1.r : 0.0;
    }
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
fragment float4 mtlTileFragT(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant uint& td [[buffer(7)]]) {
    return imageColor(tx.sample(smp, in.uv, bias(-0.5f)), *imgOp * tileCoverage(td, cov, cov2, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragCanvas(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]],
                              texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]],
                              constant float& opacity [[buffer(0)]], constant float4& rect [[buffer(1)]],
                              float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant uint& td [[buffer(7)]]) {
    float2 p = in.pos.xy;
    float2 lo = max(p - 0.5, min(rect.xy, rect.zw));
    float2 hi = min(p + 0.5, max(rect.xy, rect.zw));
    float2 overlap = saturate(hi - lo);
    float2 uv = (p - rect.xy) / (rect.zw - rect.xy);
    float coverage = min(overlap.x, overlap.y);
    return imageColor(tx.sample(smp, uv), opacity * coverage * tileCoverage(td, cov, cov2, clipTex, p));
}
fragment float4 mtlTileFragTBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], constant BlendParams* bp [[buffer(1)]], float4 cov [[color(1)]], float4 cov2 [[color(2)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float4 t = tx.sample(smp, in.uv, bias(-0.5f));
    float a = t.a * (*imgOp) * tileCoverage(td, cov, cov2, clipTex, in.pos.xy);
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return blendCompose(*bp, rgb, a, dst);
}

// Attachment-1-only variants: pass has no second coverage attachment, so
// these skip the cov2 fetch. td<=4 keeps the product identical.
static inline float tileChannels1(constant uint& td, float4 cov1) {
    if (td & 0x80000000u) {
        if (td & 0x40000000u) return 1.0;
        if (td & 0x20000000u) return 0.0;
        uint id = (uint(cov1.g * 255.0 + 0.5) << 8) | uint(cov1.b * 255.0 + 0.5);
        return id == (td & 0x7fffffffu) ? cov1.r : 0.0;
    }
    float c = cov1.x;
    if (td > 1) c *= cov1.y;
    if (td > 2) c *= cov1.z;
    if (td > 3) c *= cov1.w;
    return c;
}
static inline float tileCoverage1(constant uint& td, float4 cov1, texture2d<float> clipTex, float2 p) {
    return tileChannels1(td, cov1) * clipCoverage(clipTex, p);
}
fragment float4 mtlTileFragT1(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    return imageColor(tx.sample(smp, in.uv, bias(-0.5f)), *imgOp * tileCoverage1(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragCanvas1(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]],
                              texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]],
                              constant float& opacity [[buffer(0)]], constant float4& rect [[buffer(1)]],
                              float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    float2 p = in.pos.xy;
    float2 lo = max(p - 0.5, min(rect.xy, rect.zw));
    float2 hi = min(p + 0.5, max(rect.xy, rect.zw));
    float2 overlap = saturate(hi - lo);
    float2 uv = (p - rect.xy) / (rect.zw - rect.xy);
    float coverage = min(overlap.x, overlap.y);
    return imageColor(tx.sample(smp, uv), opacity * coverage * tileCoverage1(td, cov, clipTex, p));
}
fragment float4 mtlTileFragTBlend1(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], constant BlendParams* bp [[buffer(1)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float4 t = tx.sample(smp, in.uv, bias(-0.5f));
    float a = t.a * (*imgOp) * tileCoverage1(td, cov, clipTex, in.pos.xy);
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return blendCompose(*bp, rgb, a, dst);
}

// R8 bit-packed channels (MSAA1 only): all eight levels are bits in one
// attachment's .r; the product is a mask test over the live bits.
// Clip-buffer token mode (td bit31 set, low bits = clipID): RGBA8
// pack(cov, idHi, idLo, 1), coverage valid only under the matching clipID.
static inline float tilePacked(constant uint& td, float4 cov) {
    if (td & 0x80000000u) {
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
fragment float4 mtlTileFragTR8(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    return imageColor(tx.sample(smp, in.uv, bias(-0.5f)), *imgOp * tilePackedCoverage(td, cov, clipTex, in.pos.xy));
}
fragment float4 mtlTileFragCanvasR8(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]],
                              texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]],
                              constant float& opacity [[buffer(0)]], constant float4& rect [[buffer(1)]],
                              float4 cov [[color(1)]], constant uint& td [[buffer(7)]]) {
    float2 p = in.pos.xy;
    float2 lo = max(p - 0.5, min(rect.xy, rect.zw));
    float2 hi = min(p + 0.5, max(rect.xy, rect.zw));
    float2 overlap = saturate(hi - lo);
    float2 uv = (p - rect.xy) / (rect.zw - rect.xy);
    float coverage = min(overlap.x, overlap.y);
    return imageColor(tx.sample(smp, uv), opacity * coverage * tilePackedCoverage(td, cov, clipTex, p));
}
fragment float4 mtlTileFragTBlendR8(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], constant BlendParams* bp [[buffer(1)]], float4 cov [[color(1)]], constant uint& td [[buffer(7)]], float4 dst [[color(0)]]) {
    float4 t = tx.sample(smp, in.uv, bias(-0.5f));
    float a = t.a * (*imgOp) * tilePackedCoverage(td, cov, clipTex, in.pos.xy);
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return blendCompose(*bp, rgb, a, dst);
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
fragment float4 regionalFragT(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    return imageColor(tx.sample(smp, in.uv, bias(-0.5f)), *imgOp * replayClip(clipTex, in.pos.xy, tiles).a);
}
fragment float4 regionalFragCanvas(VOut in [[stage_in]], texture2d<float> tx [[texture(0)]],
                              texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]],
                              constant float& opacity [[buffer(0)]], constant float4& rect [[buffer(1)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    float2 p = in.pos.xy;
    float2 lo = max(p - 0.5, min(rect.xy, rect.zw));
    float2 hi = min(p + 0.5, max(rect.xy, rect.zw));
    float2 overlap = saturate(hi - lo);
    float2 uv = (p - rect.xy) / (rect.zw - rect.xy);
    // Rive's rectangular coverage uses the limiting edge at a corner.
    // Multiplying the two ramps attenuates the same corner twice.
    float coverage = min(overlap.x, overlap.y);
    return imageColor(tx.sample(smp, uv), opacity * coverage * replayClip(clipTex, p, tiles).a);
}
fragment float4 regionalFragTBlend(VOut in [[stage_in]], uint sid [[sample_id]], texture2d<float> tx [[texture(0)]], texture2d<float> clipTex [[texture(1)]], sampler smp [[sampler(0)]], constant float* imgOp [[buffer(0)]], constant BlendParams* bp [[buffer(1)]], float4 dst [[color(0)]], device const uint* tiles [[buffer(4)]]) {
    if (!activeTile(tiles, in.pos.xy)) return float4(0.0);
    float4 t = tx.sample(smp, in.uv, bias(-0.5f));
    float a = t.a * (*imgOp) * replayClip(clipTex, in.pos.xy, tiles).a;
    float3 rgb = t.a > 0.0001 ? t.rgb / t.a : float3(0.0);
    return blendCompose(*bp, rgb, a, dst);
}
