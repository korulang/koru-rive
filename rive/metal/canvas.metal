#include <metal_stdlib>
using namespace metal;
struct Quad { float4 pos [[position]]; float2 uv; };
vertex Quad sceneVertex(uint id [[vertex_id]], constant float4 &rect [[buffer(0)]], constant float4 &crop [[buffer(1)]]) {
    float2 uv = float2(id & 1, id >> 1);
    return {float4((uv * 2 - 1) * float2(rect.x, -rect.y) + rect.zw, 0, 1), crop.xy + uv * crop.zw};
}
fragment float4 scenePixel(Quad in [[stage_in]], texture2d<float> scene [[texture(0)]], constant float4 &tint [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_zero);
    return scene.sample(s, in.uv) * tint;
}
