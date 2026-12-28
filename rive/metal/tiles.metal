#include <metal_stdlib>
using namespace metal;

// Each job owns one immutable 16x16 membership mask. Edges are oriented
// towards increasing y. Include crossings left of the tile in winding.
struct Edge { int ax,ay,bx,by,delta; };
struct Job { uint x,y,start,count,odd,target; };
kernel void membership(device const Edge *edges [[buffer(0)]],
                       device const Job *jobs [[buffer(1)]],
                       device uint2 *bits [[buffer(2)]],
                       uint i [[thread_position_in_grid]]) {
    Job job = jobs[i >> 8];
    uint dest = job.target*256 + (i & 255);
    int x = int(job.x + (i & 15)) * 4096 + 256;
    int y = int(job.y + ((i >> 4) & 15)) * 4096 + 256;
    // A crossing to the left of every sample contributes a constant
    // only if it spans all eight rows. Partial y spans (including
    // horizontal contour boundaries) still require the exact test.
    int winding = 0;
    bool uniformPixel = true;
    for (uint k=job.start; k<job.start+job.count; ++k) {
        Edge e=edges[k];
        if (e.by<=y || e.ay>y+3584 || min(e.ax,e.bx)>x+3584) continue;
        if (e.ay<=y && e.by>y+3584 && max(e.ax,e.bx)<=x) {
            winding+=e.delta;
        } else {
            uniformPixel=false;
            break;
        }
    }
    if (uniformPixel) {
        bool inside=job.odd ? (winding&1)!=0 : winding!=0;
        bits[dest]=uint2(inside ? ~0u : 0u);
        return;
    }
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
    bits[dest]=mask;
}

struct Layer { uint shape, first, count, paint; };
struct Paint {
    packed_float4 rgba,straight;
    float inv[6];
    packed_uint4 atlas;
    int kind;
    uint mode;
    float amount,opacity;
    uint offset,count,width,height;
};
static_assert(sizeof(Paint)==104,"paint ABI");
inline float4 fetch(Paint p, device const uchar *data, uint2 pos) {
    uint k=p.offset+(pos.y*p.width+pos.x)*p.count;
    float a=p.count==4 ? data[k+3]/255.0f : 1;
    if(a==1) {
        float3 bytes=float3(data[k],data[k+1],data[k+2]);
        float3 c=bytes/255.0f;
        return float4(c+fma(-c,float3(255),bytes)/255.0f,1);
    }
    return float4(float3(data[k],data[k+1],data[k+2])*(a/255.0f),a);
}
// Two-float arithmetic. Keep the residual of each coordinate and color
// operation until SW would narrow to a binary32 blend operand.
typedef float2 Pair;
inline Pair splitAdd(Pair a,Pair b) {
    float s=a.x+b.x, v=s-a.x;
    float r=((a.x-(s-v))+(b.x-v))+(a.y+b.y);
    float z=s+r;
    return Pair(z,r-(z-s));
}
inline Pair product(Pair a,Pair b) {
    float m=a.x*b.x;
    float r=fma(a.x,b.x,-m)+(a.x*b.y+a.y*b.x);
    float z=m+r;
    return Pair(z,r-(z-m));
}
inline Pair quotient(Pair a,Pair b) {
    float q=a.x/b.x;
    Pair r=splitAdd(a,-product(b,Pair(q,0)));
    return splitAdd(Pair(q,0),Pair(r.x/b.x,0));
}
inline Pair unit(Pair v) {
    if(v.x<0 || (v.x==0 && v.y<0)) return Pair(0);
    if(v.x>1 || (v.x==1 && v.y>0)) return Pair(1,0);
    return v;
}
inline Pair localCoord(device const Pair *a,float2 xy) {
    return splitAdd(splitAdd(product(a[0],Pair(xy.x,0)),product(a[2],Pair(xy.y,0))),a[4]);
}
inline float4 gradientColor(Paint p,float2 xy,device const Pair *a) {
    if(!p.count) return 0;
    Pair x=localCoord(a,xy),y=localCoord(a+1,xy);
    Pair dx=splitAdd(a[8],-a[6]),dy=splitAdd(a[9],-a[7]);
    Pair vx=splitAdd(x,-a[6]),vy=splitAdd(y,-a[7]);
    Pair len=splitAdd(product(dx,dx),product(dy,dy));
    Pair t=0;
    if(p.kind==0 && len.x>1e-12f)
        t=unit(quotient(splitAdd(product(vx,dx),product(vy,dy)),len));
    if(p.kind==1 && len.x>1e-18f) {
        Pair r=quotient(splitAdd(product(vx,vx),product(vy,vy)),len);
        float h=sqrt(r.x);
        if(h>0) t=unit(splitAdd(Pair(h,0),Pair(splitAdd(r,-product(Pair(h,0),Pair(h,0))).x/(2*h),0)));
    }
    if(p.kind==2) t=Pair(fract(atan2(y.x,x.x)/6.28318530718f),0);
    device const Pair *s=a+11;
    uint n=p.count;
    while(n>1 && splitAdd(s[9],-t).x<0){s+=5;--n;}
    Pair u=0;
    bool lerp=n>1 && splitAdd(s[9],-s[4]).x>0;
    if(lerp) u=unit(quotient(splitAdd(t,-s[4]),splitAdd(s[9],-s[4])));
    Pair c[4];
    for(int i=0;i<4;i++) c[i]=lerp ? splitAdd(s[i],product(splitAdd(s[i+5],-s[i]),u)) : s[i];
    c[3]=product(c[3],a[10]);
    if(p.mode==3 || p.mode==12)
        for(int i=0;i<3;i++) c[i]=product(c[i],c[3]);
    return float4(c[0].x,c[1].x,c[2].x,c[3].x);
}
inline float4 shade(Paint p,float2 xy,device const Pair *stops,device const uchar *data,device float4 *atlas) {
    if(p.kind<0) return float4(p.straight);
    float2 q=float2(p.inv[0],p.inv[1])*xy.x+float2(p.inv[2],p.inv[3])*xy.y+float2(p.inv[4],p.inv[5]);
    if(p.kind==3) {
        uint2 dim=uint2(p.width,p.height);
        float2 z=clamp(q-0.5f,0.0f,float2(dim-1));
        uint2 a=uint2(z), b=min(a+1,dim-1);
        float2 t=fract(z);
        float4 v=mix(mix(fetch(p,data,a),fetch(p,data,uint2(b.x,a.y)),t.x),
                     mix(fetch(p,data,uint2(a.x,b.y)),fetch(p,data,b),t.x),t.y);
        return v.a==0 ? float4(0) : float4(v.rgb/v.a,v.a*p.opacity);
    }
    // Only this pixel's thread accesses its entry, including on replay.
    // Ordered command buffers publish fills to subsequent frames.
    if(p.height) {
        uint4 r=p.atlas;
        uint2 d=uint2(xy)-r.xy;
        if(d.x<r.z && d.y<p.height) {
            uint index=r.w+d.y*r.z+d.x;
            float4 c=atlas[index];
            if(c.a!=0) return c;
            c=gradientColor(p,xy,stops+p.offset);
            atlas[index]=c;
            return c;
        }
    }
    return gradientColor(p,xy,stops+p.offset);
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
        float4 src=p.kind<0 ? float4(p.rgba) : (p.kind==3 ? float4(c.rgb*c.a,c.a) : c);
        if(p.mode==12 && p.amount>0) src.a=0;
        return src+dst*(1-src.a);
    }
    // Screen over an opaque destination has straight RGB already.
    // Keep blendB's arithmetic order and the original alpha sum.
    if(p.mode==14 && dst.a==1) {
        float3 b=dst.rgb+c.rgb-dst.rgb*c.rgb;
        return float4(c.a*b+(1-c.a)*dst.rgb,c.a+(1-c.a));
    }
    return blendCompose(BlendParams{p.mode,p.amount,0},c.rgb,c.a,dst);
}

inline uint2 intersectMask(device const uint2 *bits, device const uint *clips,
                            Layer layer, uint p, device const Pair *stops, uint pixel,
                            thread float &opacity) {
    constexpr uint soft = 1u<<30;
    uint2 m = ~uint2(0);
    if (layer.shape & soft) opacity *= stops[(layer.shape ^ soft)+pixel].x;
    else m = bits[layer.shape*256+p];
    for(uint j=0;j<layer.count;++j) {
        uint id = clips[layer.first+j];
        if (id & soft) { opacity *= stops[(id ^ soft)+pixel].x; continue; }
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
                    device const Pair *stops [[buffer(7)]],
                    device const uchar *data [[buffer(8)]],
                    device float4 *atlas [[buffer(9)]],
                    device float4 *prefix [[buffer(10)]],
                    constant uint &frozen [[buffer(11)]],
                    constant uint4 &info [[buffer(6)]],
                    uint i [[thread_position_in_grid]]) {
    uint tile = info.z+(i>>8), p=i&255;
    uint x=(tile%info.y)*16+(p&15), y=(tile/info.y)*16+(p>>4);
    if(x>=info.x || y>=info.w) return;
    uint k=offsets[i>>8], end=offsets[(i>>8)+1]&0x7fffffffu;
    if(k&0x80000000u) return; // previous output is still exact
    float4 base=0;
    uint pixel=y*info.x+x;
    uint split=k;
    if(frozen) {
        while(split<end && layers[split].paint<frozen) ++split;
        if(split>k && prefix[pixel].a!=0) {
            base=prefix[pixel];
            k=split;
        }
    }
    if(k<end) {
        // Keep lanes with different first partial layers in one loop.
        // A paint has one source per pixel regardless of subpixel coverage.
        // Fork the accumulated color only when a clipped layer splits a group.
        uint2 remaining=~uint2(0u);
        float4 sum=0;
        uint sample=0;
        while(sample<64) {
            uint2 group[4]={remaining};
            uint n=1;
            float4 dst[4]={base,base,base,base};
            for(uint j=k;j<end;++j) {
                // Only an unsplit pixel has one exact unrounded destination.
                if(j==split && split>k && n==1 && sample==0) prefix[pixel]=dst[0];
                Layer l=layers[j];
                float opacity=1;
                uint2 m=intersectMask(bits,clips,l,p,stops,pixel,opacity);
                if(!any(m!=0u)) continue;
                Paint paint=paints[l.paint];
                float4 s=shade(paint,float2(x,y)+0.5f,stops,data,atlas);
                if(opacity!=1) {
                    if(paint.kind<0) paint.rgba=float4(paint.rgba)*opacity;
                    if(paint.kind>=0 && paint.kind!=3 && (paint.mode==3 || paint.mode==12)) s*=opacity;
                    else s.a*=opacity;
                }
                if(s.a==0) continue;
                if(n==1 && all(m==~uint2(0))){
                    dst[0]=compose(paint,s,dst[0]);
                    continue;
                }
                uint old=n;
                for(uint t=0;t<old;++t) {
                    uint2 yes=group[t]&m, no=group[t]&~m;
                    if(!any(yes!=0u)) continue;
                    if(any(no!=0u)){
                        if(n<4){
                            dst[n]=dst[t];
                            group[n++]=no;
                        } else {
                            // Retain the earliest sample. The other subset retries below.
                            uint word=group[t].x ? 0 : 1;
                            uint first=group[t][word]&(-group[t][word]);
                            if(no[word]&first){
                                group[t]=no;
                                continue;
                            }
                        }
                        group[t]=yes;
                    }
                    dst[t]=compose(paint,s,dst[t]);
                }
            }
            // Uniform pixels bypass the rounding of 64 repeated additions.
            if(sample==0 && n==1){sum=dst[0];break;}
            // A complete partition permits fixed indexing in sample order.
            // Inactive groups are zero. Never reassociate the additions.
            if(sample==0 && all((group[0]|group[1]|group[2]|group[3])==~uint2(0))){
                for(uint w=0;w<2;w++){
                    for(uint b=0;b<32;b++){
                        uint bit=1u<<b;
                        float4 c=(group[0][w]&bit) ? dst[0] :
                                 (group[1][w]&bit) ? dst[1] :
                                 (group[2][w]&bit) ? dst[2] : dst[3];
                        sum+=c/64.0f;
                    }
                }
                break;
            }
            // Overflow keeps the earliest sample. Reduce the contiguous
            // prefix and replay all layers for the remaining bits only.
            while(sample<64){
                uint word=sample>>5, bit=1u<<(sample&31);
                uint t=0;
                while(t<n && !(group[t][word]&bit)) ++t;
                if(t==n) break;
                sum+=dst[t]/64.0f;
                remaining[word]&=~bit;
                ++sample;
            }
        }
        base=sum;
    }
    if(base.a>0) base.rgb/=base.a;
    else base=0;
    out[y*info.x+x]=uchar4(channel(base.r),channel(base.g),channel(base.b),channel(base.a));
}
