#include <metal_stdlib>
using namespace metal;

// Each job owns one immutable 16x16 membership mask. Edges are oriented
// towards increasing y. Include crossings left of the tile in winding.
struct Edge { int ax,ay,bx,by,delta; };
struct Job { uint x,y,start,count,odd; };
kernel void membership(device const Edge *edges [[buffer(0)]],
                       device const Job *jobs [[buffer(1)]],
                       device uint2 *bits [[buffer(2)]],
                       uint i [[thread_position_in_grid]]) {
    Job job = jobs[i >> 8];
    int x = int(job.x + (i & 15)) * 4096 + 256;
    int y = int(job.y + ((i >> 4) & 15)) * 4096 + 256;
    uint2 mask = 0;
    for (int row=0; row<8; ++row, y+=512) {
        int w[8] = {};
        for (uint k=job.start; k<job.start+job.count; ++k) {
            Edge e = edges[k];
            if (y<e.ay || y>=e.by) continue;
            long dy = e.by-e.ay;
            long d = long(x-e.ax)*dy - long(y-e.ay)*(e.bx-e.ax);
            for(int col=0; col<8; ++col, d+=512*dy)
                if(d>=0) w[col]+=e.delta;
        }
        uint b=0;
        for(int col=0; col<8; ++col)
            if(job.odd ? (w[col]&1)!=0 : w[col]!=0) b |= 1u<<col;
        mask[row>>2] |= b<<((row&3)*8);
    }
    bits[i]=mask;
}

struct Layer { uint shape, first, count, paint; };
struct Paint {
    packed_float4 rgba,straight;
    float inv[6];
    packed_float4 axis;
    int kind;
    uint mode;
    float amount,opacity;
    uint offset,count,width,height;
};
static_assert(sizeof(Paint)==104,"paint ABI");
inline float4 fetch(Paint p, device const uchar *data, uint2 pos) {
    uint k=p.offset+(pos.y*p.width+pos.x)*p.count;
    float a=p.count==4 ? data[k+3]/255.0f : 1;
    return float4(float3(data[k],data[k+1],data[k+2])*(a/255.0f),a);
}
inline float4 shade(Paint p,float2 xy,device const float *stops,device const uchar *data) {
    if(p.kind<0) return float4(p.straight);
    float2 q=float2(p.inv[0],p.inv[1])*xy.x+float2(p.inv[2],p.inv[3])*xy.y+float2(p.inv[4],p.inv[5]);
    if(p.kind==3) {
        uint2 dim=uint2(p.width,p.height);
        float2 z=clamp(q*float2(dim)-0.5f,0.0f,float2(dim-1));
        uint2 a=uint2(z), b=min(a+1,dim-1);
        float2 t=fract(z);
        float4 v=mix(mix(fetch(p,data,a),fetch(p,data,uint2(b.x,a.y)),t.x),
                     mix(fetch(p,data,uint2(a.x,b.y)),fetch(p,data,b),t.x),t.y);
        return v.a==0 ? float4(0) : float4(v.rgb/v.a,v.a*p.opacity);
    }
    if(!p.count) return 0;
    float4 axis=p.axis;
    float2 d=axis.zw-axis.xy, v=q-axis.xy;
    float l=dot(d,d);
    float t=p.kind==0 ? (l>1e-12f ? saturate(dot(v,d)/l) : 0) :
            p.kind==1 ? (l>1e-18f ? saturate(sqrt(dot(v,v)/l)) : 0) :
            fract(atan2(q.y,q.x)/6.28318530718f);
    uint j=p.offset, n=p.count;
    while(n>1 && stops[j+9]<t){j+=5;--n;}
    float4 c=float4(stops[j],stops[j+1],stops[j+2],stops[j+3]);
    if(n>1 && stops[j+9]>stops[j+4]) {
        float u=saturate((t-stops[j+4])/(stops[j+9]-stops[j+4]));
        float4 next=float4(stops[j+5],stops[j+6],stops[j+7],stops[j+8]);
        c+=(next-c)*u;
    }
    c.a*=p.opacity;
    return c;
}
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
inline float4 compose(Paint p,float4 c,float4 dst) {
    if(c.a==0) return dst;
    if(p.mode==3 || p.mode==12) {
        float4 src=p.kind<0 ? float4(p.rgba) : float4(c.rgb*c.a,c.a);
        if(p.mode==12 && p.amount>0) src.a=0;
        return src+dst*(1-src.a);
    }
    return blendCompose(BlendParams{p.mode,p.amount,0},c.rgb,c.a,dst);
}

inline uint2 intersectMask(device const uint2 *bits, device const uint *clips,
                            Layer layer, uint p) {
    uint2 m = bits[layer.shape*256+p];
    for(uint j=0;j<layer.count;++j) {
        uint id = clips[layer.first+j];
        uint2 c = bits[(id&0x7fffffffu)*256+p];
        m &= (id>>31) ? ~c : c;
    }
    return m;
}
// Scale the exact binary32 value by 255, including the rounding residual
// when the rounded product lands exactly on a half.
inline uchar channel(float v) {
    v = saturate(v);
    float b = v*255.0f;
    if (fract(b)==0.5f) {
        float err=fma(v,255.0f,-b);
        if(err!=0) return uchar(floor(b)+(err>0 ? 1 : 0));
    }
    return uchar(rint(b));
}
kernel void ordered(device const uint2 *bits [[buffer(0)]],
                    device const uint *clips [[buffer(1)]],
                    device const Layer *layers [[buffer(2)]],
                    device const Paint *paints [[buffer(3)]],
                    device const uint *offsets [[buffer(4)]],
                    device uchar4 *out [[buffer(5)]],
                    device const float *stops [[buffer(7)]],
                    device const uchar *data [[buffer(8)]],
                    constant uint4 &info [[buffer(6)]],
                    uint i [[thread_position_in_grid]]) {
    uint tile = info.z+(i>>8), p=i&255;
    uint x=(tile%info.y)*16+(p&15), y=(tile/info.y)*16+(p>>4);
    if(x>=info.x || y>=info.w) return;
    uint k=offsets[i>>8], end=offsets[(i>>8)+1];
    float4 base=0;
    for(; k<end; ++k) {
        Layer l=layers[k];
        uint2 m=intersectMask(bits,clips,l,p);
        if(!any(m!=0u)) continue;
        float4 s=shade(paints[l.paint],float2(x,y)+0.5f,stops,data);
        if(s.a==0) continue;
        if(!all(m==uint2(~0u))) break;
        base=compose(paints[l.paint],s,base);
    }
    if(k<end) {
        float4 sum=0;
        for(uint sample=0;sample<64;++sample) {
            float4 dst=base;
            for(uint j=k;j<end;++j) {
                Layer l=layers[j];
                uint2 m=intersectMask(bits,clips,l,p);
                if(!(m[sample>>5]&(1u<<(sample&31)))) continue;
                float4 s=shade(paints[l.paint],float2(x,y)+0.5f,stops,data);
                dst=compose(paints[l.paint],s,dst);
            }
            sum+=dst/64.0f;
        }
        base=sum;
    }
    if(base.a>0) base.rgb/=base.a;
    else base=0;
    out[y*info.x+x]=uchar4(channel(base.r),channel(base.g),channel(base.b),channel(base.a));
}
