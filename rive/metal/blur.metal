// Feather-blur: separable gaussian over a clip-coverage texture. Coverage
// lives in .a (same convention as clipCoverage). dir selects the axis;
// parentTex (optional, clip_full_tex = no-op) is multiplied in on the LAST
// pass so the feathered mask still respects the accumulated clip stack.
#include <metal_stdlib>
using namespace metal;
struct BVOut { float4 pos [[position]]; };
vertex BVOut mtlVertBlur(uint vid [[vertex_id]]) {
    BVOut o;
    float2 p = vid == 1 ? float2(3.0, -1.0) : (vid == 2 ? float2(-1.0, 3.0) : float2(-1.0, -1.0));
    o.pos = float4(p, 0.0, 1.0);
    return o;
}
struct BlurParams { float2 dir; float sigma; float radius; float applyParent; float zeroBorder; float2 origin; };
static inline float bCov(texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return t.read(uint2(uv)).a;
}
fragment float4 mtlBlurFrag(BVOut in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> parentTex [[texture(1)]], texture2d<float> ancestor [[texture(2)]], constant BlurParams* bp [[buffer(0)]]) {
    int2 sz = int2(src.get_width(0), src.get_height(0));
    float2 c = in.pos.xy - bp->origin;
    float sigma = max(bp->sigma, 0.35);
    int R = int(bp->radius + 0.5);
    // A hard inner mask is empty where both silhouettes cover the
    // same samples. Multiplying resolved masks would leak p * (1-p).
    if (R == 0 && bp->applyParent == 3.0 &&
        floor(c.y) >= bp->dir.x && floor(c.y) + 1.0 <= bp->dir.y)
        return float4(0.0);
    float s2 = sigma * sigma;
    float acc = 0.0;
    float wsum = 0.0;
    for (int i = -R; i <= R; i++) {
        float2 o = bp->dir * float(i);
        float2 uv = clamp(c + o, float2(0.0), float2(float(sz.x) - 1.0, float(sz.y) - 1.0));
        int2 px = int2(uv);
        float w = exp(-0.5 * float(i * i) / s2);
        bool outside = any(c + o < 0.0) || any(c + o >= float2(sz));
        if (bp->zeroBorder == 0.0 || !outside) acc += src.read(uint2(px)).a * w;
        wsum += w;
    }
    float cov = wsum > 0.0 ? acc / wsum : 0.0;
    if (bp->applyParent > 1.5) cov = 1.0 - cov;
    // Mode 4 has a matching root fill stencil. Where the translated
    // silhouette is empty, the stencil supplies the entire rim coverage.
    // Retain the mask product wherever the two antialiased edges overlap.
    if (bp->applyParent == 4.0 && cov == 1.0) return float4(1.0);
    // Alpha remains the ordinary clip for every consumer. Only a verified
    // matching stencil may use red instead, with independent clips intact.
    if (bp->applyParent == 5.0 && cov == 1.0)
        return float4(bCov(ancestor, c), 0.0, 0.0, bCov(parentTex, c));
    if (bp->applyParent > 0.5) cov *= bCov(parentTex, c);
    return float4(cov, cov, cov, cov);
}

// Channel-aware variant: with clip levels channel-resident, the resolved
// channel attachments arrive as textures (cov1 = levels 0-3, cov2 = 4-7)
// and their product substitutes for the ancestors wherever parentTex
// contributes — same value tileMaterialize would have baked into a texture.
static inline float4 tileCovTexRead2(texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    return t.read(uint2(uv));
}
static inline float tileChannelsSampled2(constant uint& td, texture2d<float> cov1, texture2d<float> cov2, float2 p) {
    float4 c1 = tileCovTexRead2(cov1, p);
    float4 c2 = tileCovTexRead2(cov2, p);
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
fragment float4 mtlBlurFragCov(BVOut in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> parentTex [[texture(1)]], texture2d<float> ancestor [[texture(2)]], texture2d<float> cov1 [[texture(3)]], texture2d<float> cov2 [[texture(4)]], constant BlurParams* bp [[buffer(0)]], constant uint& td [[buffer(1)]]) {
    int2 sz = int2(src.get_width(0), src.get_height(0));
    float2 c = in.pos.xy - bp->origin;
    float sigma = max(bp->sigma, 0.35);
    int R = int(bp->radius + 0.5);
    // A hard inner mask is empty where both silhouettes cover the
    // same samples. Multiplying resolved masks would leak p * (1-p).
    if (R == 0 && bp->applyParent == 3.0 &&
        floor(c.y) >= bp->dir.x && floor(c.y) + 1.0 <= bp->dir.y)
        return float4(0.0);
    float cp = 0.0;
    if (bp->applyParent > 0.5) cp = tileChannelsSampled2(td, cov1, cov2, c);
    float s2 = sigma * sigma;
    float acc = 0.0;
    float wsum = 0.0;
    for (int i = -R; i <= R; i++) {
        float2 o = bp->dir * float(i);
        float2 uv = clamp(c + o, float2(0.0), float2(float(sz.x) - 1.0, float(sz.y) - 1.0));
        int2 px = int2(uv);
        float w = exp(-0.5 * float(i * i) / s2);
        bool outside = any(c + o < 0.0) || any(c + o >= float2(sz));
        if (bp->zeroBorder == 0.0 || !outside) acc += src.read(uint2(px)).a * w;
        wsum += w;
    }
    float cov = wsum > 0.0 ? acc / wsum : 0.0;
    if (bp->applyParent > 1.5) cov = 1.0 - cov;
    // Mode 4 has a matching root fill stencil. Where the translated
    // silhouette is empty, the stencil supplies the entire rim coverage.
    // Retain the mask product wherever the two antialiased edges overlap.
    if (bp->applyParent == 4.0 && cov == 1.0) return float4(1.0);
    // Alpha remains the ordinary clip for every consumer. Only a verified
    // matching stencil may use red instead, with independent clips intact.
    if (bp->applyParent == 5.0 && cov == 1.0)
        return float4(bCov(ancestor, c), 0.0, 0.0, bCov(parentTex, c) * cp);
    if (bp->applyParent > 0.5) cov *= bCov(parentTex, c) * cp;
    return float4(cov, cov, cov, cov);
}

// R8 bit-packed variant (MSAA1): the eight levels arrive as one packed
// byte texture; the product is a mask test over the live bits.
// Clip-buffer token mode (td bit31 set): the texture is the RGBA8 clip
// buffer and coverage is valid only where the stored clipID matches.
static inline float tilePackedSampled2(constant uint& td, texture2d<float> t, float2 p) {
    int2 sz = int2(t.get_width(0), t.get_height(0));
    int2 uv = int2(clamp(p, float2(0.0), float2(sz) - float2(1.0)));
    float4 c = t.read(uint2(uv));
    if (td & 0x80000000u) {
        uint id = (uint(c.g * 255.0 + 0.5) << 8) | uint(c.b * 255.0 + 0.5);
        return id == (td & 0x7fffffffu) ? c.r : 0.0;
    }
    uint b = uint(c.r * 255.0 + 0.5);
    uint live = (1u << td) - 1u;
    return ((b & live) == live) ? 1.0 : 0.0;
}
fragment float4 mtlBlurFragCovR8(BVOut in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> parentTex [[texture(1)]], texture2d<float> ancestor [[texture(2)]], texture2d<float> cov8 [[texture(3)]], constant BlurParams* bp [[buffer(0)]], constant uint& td [[buffer(1)]]) {
    int2 sz = int2(src.get_width(0), src.get_height(0));
    float2 c = in.pos.xy - bp->origin;
    float sigma = max(bp->sigma, 0.35);
    int R = int(bp->radius + 0.5);
    if (R == 0 && bp->applyParent == 3.0 &&
        floor(c.y) >= bp->dir.x && floor(c.y) + 1.0 <= bp->dir.y)
        return float4(0.0);
    float cp = 0.0;
    if (bp->applyParent > 0.5) cp = tilePackedSampled2(td, cov8, c);
    float s2 = sigma * sigma;
    float acc = 0.0;
    float wsum = 0.0;
    for (int i = -R; i <= R; i++) {
        float2 o = bp->dir * float(i);
        float2 uv = clamp(c + o, float2(0.0), float2(float(sz.x) - 1.0, float(sz.y) - 1.0));
        int2 px = int2(uv);
        float w = exp(-0.5 * float(i * i) / s2);
        bool outside = any(c + o < 0.0) || any(c + o >= float2(sz));
        if (bp->zeroBorder == 0.0 || !outside) acc += src.read(uint2(px)).a * w;
        wsum += w;
    }
    float cov = wsum > 0.0 ? acc / wsum : 0.0;
    if (bp->applyParent > 1.5) cov = 1.0 - cov;
    if (bp->applyParent == 4.0 && cov == 1.0) return float4(1.0);
    if (bp->applyParent == 5.0 && cov == 1.0)
        return float4(bCov(ancestor, c), 0.0, 0.0, bCov(parentTex, c) * cp);
    if (bp->applyParent > 0.5) cov *= bCov(parentTex, c) * cp;
    return float4(cov, cov, cov, cov);
}

// Tile-channel materialize: resolve both clip attachments' eight channels
// into an ordinary coverage texture (the spill path when a consumer needs
// one). td (buffer 0) is the live level count.
fragment float4 mtlMatFrag(BVOut in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> src2 [[texture(1)]], constant uint& td [[buffer(0)]]) {
    int2 sz = int2(src.get_width(0), src.get_height(0));
    int2 uv = int2(clamp(in.pos.xy, float2(0.0), float2(sz) - float2(1.0)));
    float4 v = src.read(uint2(uv));
    float4 v2 = src2.read(uint2(uv));
    float c = 1.0;
    if (td > 0) c *= v.x;
    if (td > 1) c *= v.y;
    if (td > 2) c *= v.z;
    if (td > 3) c *= v.w;
    if (td > 4) c *= v2.x;
    if (td > 5) c *= v2.y;
    if (td > 6) c *= v2.z;
    if (td > 7) c *= v2.w;
    return float4(c, c, c, c);
}

// Packed-byte materialize (MSAA1 R8): one texture carries all eight bits.
fragment float4 mtlMatFragR8(BVOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant uint& td [[buffer(0)]]) {
    int2 sz = int2(src.get_width(0), src.get_height(0));
    int2 uv = int2(clamp(in.pos.xy, float2(0.0), float2(sz) - float2(1.0)));
    float4 c = src.read(uint2(uv));
    float cv;
    if (td & 0x80000000u) {
        uint id = (uint(c.g * 255.0 + 0.5) << 8) | uint(c.b * 255.0 + 0.5);
        cv = id == (td & 0x7fffffffu) ? c.r : 0.0;
    } else {
        uint b = uint(c.r * 255.0 + 0.5);
        uint live = (1u << td) - 1u;
        cv = ((b & live) == live) ? 1.0 : 0.0;
    }
    return float4(cv, cv, cv, cv);
}
