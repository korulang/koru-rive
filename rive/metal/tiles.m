#import <Metal/Metal.h>

// One queue and at most three frames outstanding. Command buffers retain
// uploaded copies independently of the host frame arena.
typedef struct { const void *ptr; size_t len; } Span;
static id<MTLDevice> device;
static id<MTLCommandQueue> queue;
static id<MTLComputePipelineState> coverage, composite;

static id<MTLComputePipelineState> pipeline(id<MTLLibrary> lib, NSString *name) {
    NSError *error = nil;
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) abort();
    id p = [device newComputePipelineStateWithFunction:fn error:&error];
    if (!p) { NSLog(@"%@",error); abort(); }
    return p;
}
static id<MTLBuffer> upload(Span span) {
    id b = span.len ? [device newBufferWithBytes:span.ptr length:span.len options:0]
                    : [device newBufferWithLength:16 options:0];
    if (!b) abort();
    return b;
}
static void dispatch(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> pipe, NSUInteger n) {
    [enc setComputePipelineState:pipe];
    [enc dispatchThreads:MTLSizeMake(n,1,1) threadsPerThreadgroup:MTLSizeMake(128,1,1)];
    [enc endEncoding];
}
@interface KoruTileHistory : NSObject {
@public
    id<MTLCommandBuffer> pending[3], frame;
    id<MTLBuffer> paints, stops, texels;
    uint64_t resident;
    unsigned cursor, sceneWidth, sceneHeight;
    id<MTLBuffer> bits, rgba, atlas, prefix;
    id<MTLCommandBuffer> reader;
    unsigned lastPrefix, lastWidth;
    double start;
}
@end
@implementation KoruTileHistory
@end
static KoruTileHistory *standalone;
// The module owns this reference through the entire worker call.
static _Thread_local __unsafe_unretained KoruTileHistory *active;
static KoruTileHistory *current(void) { return active ?: standalone; }
static dispatch_once_t initDevice, initPipeline;
static BOOL profile;
static _Thread_local double coverMs, compositeMs, setupMs, encodeMs, submitMs;
static _Thread_local size_t strips, jobsTotal, edgeLists, payload, kept;
static double nowMs(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW)*1e-6;
}
// Diagnostic only. Split stages to obtain independent GPU timestamps.
static void sample(id<MTLCommandBuffer> cb, double *metric) {
    double t=nowMs();
    [cb commit];
    submitMs+=nowMs()-t;
    [cb waitUntilCompleted];
    if (cb.status!=MTLCommandBufferStatusCompleted) { NSLog(@"%@",cb.error); abort(); }
    *metric += (cb.GPUEndTime-cb.GPUStartTime)*1000;
}
static void retire(unsigned i) {
    id<MTLCommandBuffer> cb = current()->pending[i];
    if (!cb) return;
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@",cb.error); abort(); }
    current()->pending[i] = nil;
}
void drainTiles(void) {
    for (unsigned i=0;i<3;i++) retire(i);
}
void *newTileHistory(void) {
    return (__bridge_retained void *)[KoruTileHistory new];
}
void freeTileHistory(void *handle) {
    CFRelease(handle);
}

// Hold the resolve until the previous canvas pass finishes sampling it.
// Another draw into the same uncommitted pass needs its own resolve.
bool beginTileDraw(void *handle, id<MTLDevice> host, id<MTLCommandBuffer> cmd) {
    if (!host || !cmd || active) abort();
    dispatch_once(&initDevice, ^{ device = host; });
    if (device != host) abort();
    active = (__bridge KoruTileHistory *)handle;
    active->start = nowMs();
    id<MTLCommandBuffer> prior = active->reader;
    bool discard = prior && prior.status < MTLCommandBufferStatusCommitted;
    if (discard) active->rgba = nil;
    else if (prior) {
        [prior waitUntilCompleted];
        if (prior.error) { NSLog(@"%@", prior.error); abort(); }
    }
    active->reader = cmd;
    return discard;
}

void selectTileHistory(void *handle) {
    if (active) abort();
    active = (__bridge KoruTileHistory *)handle;
    active->start = 0;
}

void endTileDraw(void) {
    if (getenv("SPIKE3_INTERVAL"))
        fprintf(stderr, "TILE_INTERVAL %.6f %.6f\n", active->start, nowMs());
    if (active->start && getenv("SPIKE3_DRAW_TIME"))
        fprintf(stderr, "TILE_DRAW ms=%.6f\n", nowMs()-active->start);
    active = nil;
}

void renderTiles(Span library, const Span *data, const unsigned *info, uint64_t version,
                 void *output, void *masks) {
    @autoreleasepool {
        if (!active && !standalone) standalone = [KoruTileHistory new];
        KoruTileHistory *history = active ?: standalone;
        dispatch_once(&initPipeline, ^{
            profile = getenv("SPIKE3_TILE_STATS")!=NULL;
            dispatch_once(&initDevice, ^{ device = MTLCreateSystemDefaultDevice(); });
            queue = [device newCommandQueue];
            if (!queue) abort();
            NSError *error = nil;
            dispatch_data_t bytes = dispatch_data_create(library.ptr,library.len,NULL,DISPATCH_DATA_DESTRUCTOR_DEFAULT);
            id lib = [device newLibraryWithData:bytes error:&error];
            if (!lib) { NSLog(@"%@",error); abort(); }
            coverage = pipeline(lib,@"membership");
            composite = pipeline(lib,@"ordered");
            fprintf(stderr,"Metal device %s\n", device.name.UTF8String);
        });
        size_t jobs=data[1].len/24, tiles=data[5].len/4-1;
        double t=profile ? nowMs() : 0;
        if (!info[2] || masks) {
            retire(history->cursor);
            history->frame = [queue commandBuffer];
        }
        // Raw-mask verification retires each strip. Preserve earlier pixels
        // and the shared inputs across those command-buffer boundaries.
        if (!info[2]) {
            coverMs=compositeMs=setupMs=encodeMs=submitMs=0;
            strips=jobsTotal=edgeLists=payload=kept=0;
            // Tracked writes on one queue preserve unchanged final tiles.
            history->sceneWidth=info[0]; history->sceneHeight=info[3];
            size_t pixels=(size_t)info[0]*info[3]*4;
            if (!history->rgba || history->rgba.length!=pixels)
                history->rgba = [device newBufferWithLength:pixels options:0];
            // New layouts and growth start cold. Older in-flight commands
            // retain their buffers. A zero alpha marks an unfilled pixel.
            size_t need=MAX(1,info[5])*16;
            if (info[6] || !history->atlas || history->atlas.length<need) {
                size_t size=16;
                while(size<need) size*=2;
                history->atlas=[device newBufferWithLength:size options:MTLResourceStorageModeShared];
                if (!history->atlas) abort();
                memset(history->atlas.contents,0,size);
            }
            size_t length=info[7] ? pixels*4 : 16;
            if (!history->prefix || history->lastPrefix!=info[7] || history->lastWidth!=info[0] || history->prefix.length!=length) {
                history->prefix=[device newBufferWithLength:length options:MTLResourceStorageModeShared];
                if (!history->prefix) abort();
                memset(history->prefix.contents,0,length);
                history->lastPrefix=info[7];
                history->lastWidth=info[0];
            }
            history->paints=upload(data[4]);
            history->stops=upload(data[6]);
            // Only a complete, immutable decoded entry has a version.
            // A mixed payload is always copied before the host arena resets.
            if (!version || version!=history->resident) {
                history->texels=upload(data[7]);
                history->resident=version;
                if(profile) payload+=data[7].len;
            }
        }
        id<MTLCommandBuffer> cb=history->frame;
        // The immutable suffix survives strip and frame boundaries. Tracked
        // commands on the same queue publish first-use writes before reads.
        size_t bytes=MAX(jobs,info[4])*2048;
        if (!history->bits || history->bits.length < bytes)
            history->bits=[device newBufferWithLength:MAX(16,bytes) options:MTLResourceStorageModeShared];
        if (!history->bits || !history->rgba || !cb) abort();
        if(profile) {
            setupMs+=nowMs()-t;
            ++strips;
            for(size_t i=0;i<tiles;i++) kept+=((const unsigned*)data[5].ptr)[i]>>31;
            jobsTotal+=jobs;
            for(size_t i=0;i<jobs;i++) edgeLists+=((const unsigned*)data[1].ptr)[6*i+3];
            payload+=data[0].len+data[1].len+data[2].len+data[3].len+data[5].len;
            if(!info[2]) payload+=data[4].len+data[6].len;
            t=nowMs();
        }
        if (jobs) {
            id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
            [enc setBuffer:upload(data[0]) offset:0 atIndex:0];
            [enc setBuffer:upload(data[1]) offset:0 atIndex:1];
            [enc setBuffer:history->bits offset:0 atIndex:2];
            dispatch(enc,coverage,jobs*256);
            if(profile) {
                encodeMs+=nowMs()-t;
                sample(cb,&coverMs);
                t=nowMs();
                cb=history->frame=[queue commandBuffer];
            }
        }
        id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
        [enc setBuffer:history->bits offset:0 atIndex:0];
        for(int i=1;i<=4;i++) [enc setBuffer:(i==3 ? history->paints : upload(data[i+1])) offset:0 atIndex:i];
        [enc setBuffer:history->rgba offset:0 atIndex:5];
        [enc setBuffer:history->stops offset:0 atIndex:7];
        [enc setBuffer:history->texels offset:0 atIndex:8];
        [enc setBuffer:history->atlas offset:0 atIndex:9];
        [enc setBuffer:history->prefix offset:0 atIndex:10];
        [enc setBytes:info+7 length:4 atIndex:11];
        [enc setBytes:info length:16 atIndex:6];
        dispatch(enc,composite,tiles*256);
        if(profile) {
            encodeMs+=nowMs()-t;
            sample(cb,&compositeMs);
            if(info[2]+tiles < info[1]*((info[3]+15)/16)) {
                history->frame=[queue commandBuffer];
                if(!masks) return;
            }
            fprintf(stderr,"TILE_STATS prefix=%u strips=%zu kept=%zu jobs=%zu edges=%zu upload=%zu setup_ms=%.3f encode_ms=%.3f submit_ms=%.3f membership_ms=%.3f ordered_ms=%.3f\n",
                    info[7],strips,kept,jobsTotal,edgeLists,payload,setupMs,encodeMs,submitMs,coverMs,compositeMs);
        }
        // Tracked dependencies order each strip's mask writes and reads.
        if (!masks && info[2]+tiles < info[1]*((info[3]+15)/16)) return;
        if(!profile) [cb commit];
        history->pending[history->cursor]=cb;
        history->frame=nil;
        if (output || masks) {
            retire(history->cursor);
            if(masks && jobs) memcpy(masks,history->bits.contents,jobs*2048);
            if(output && info[2]+tiles == info[1]*((info[3]+15)/16)) memcpy(output,history->rgba.contents,history->rgba.length);
        }
        history->cursor=(history->cursor+1)%3;
    }
}

// Live presentation borrows the persistent straight-alpha resolve after drain.
id<MTLBuffer> tileResolve(unsigned *w, unsigned *h) {
    *w=current()->sceneWidth;
    *h=current()->sceneHeight;
    return (active ?: standalone)->rgba;
}
