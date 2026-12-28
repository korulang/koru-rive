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
struct Paint { packed_float4 source; };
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
        float4 s=paints[l.paint].source;
        if(s.a==0) continue;
        if(!all(m==uint2(~0u))) break;
        base=s+base*(1-s.a);
    }
    if(k<end) {
        float4 sum=0;
        for(uint sample=0;sample<64;++sample) {
            float4 dst=base;
            for(uint j=k;j<end;++j) {
                Layer l=layers[j];
                uint2 m=intersectMask(bits,clips,l,p);
                if(!(m[sample>>5]&(1u<<(sample&31)))) continue;
                float4 s=paints[l.paint].source;
                dst=s+dst*(1-s.a);
            }
            sum+=dst/64.0f;
        }
        base=sum;
    }
    if(base.a>0) base.rgb/=base.a;
    else base=0;
    out[y*info.x+x]=uchar4(channel(base.r),channel(base.g),channel(base.b),channel(base.a));
}
