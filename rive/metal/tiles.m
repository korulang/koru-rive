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
static id<MTLCommandBuffer> pending[3], frame;
static id<MTLBuffer> bits, rgba, paints, stops, texels, atlas, prefix;
static unsigned cursor;
static unsigned sceneWidth, sceneHeight;
static BOOL profile;
static double coverMs, compositeMs, setupMs, encodeMs, submitMs;
static size_t strips, jobsTotal, edgeLists, payload, kept;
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
    id<MTLCommandBuffer> cb = pending[i];
    if (!cb) return;
    [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@",cb.error); abort(); }
    pending[i] = nil;
}
void drainTiles(void) {
    for (unsigned i=0;i<3;i++) retire(i);
}
// Embedded scenes share the host device and one serial compute queue.
// The canvas command buffer retains the previous texture through display.
void bindTileDevice(id<MTLDevice> host) {
    if (!host || (device && host != device)) abort();
    device = host;
    rgba = nil;
}

void renderTiles(Span library, const Span *data, const unsigned *info, uint64_t version,
                 void *output, void *masks) {
    @autoreleasepool {
        if (!queue) {
            profile = getenv("SPIKE3_TILE_STATS")!=NULL;
            if (!device) device = MTLCreateSystemDefaultDevice();
            queue = [device newCommandQueue];
            if (!queue) abort();
            NSError *error = nil;
            dispatch_data_t bytes = dispatch_data_create(library.ptr,library.len,NULL,DISPATCH_DATA_DESTRUCTOR_DEFAULT);
            id lib = [device newLibraryWithData:bytes error:&error];
            if (!lib) { NSLog(@"%@",error); abort(); }
            coverage = pipeline(lib,@"membership");
            composite = pipeline(lib,@"ordered");
            fprintf(stderr,"Metal device %s\n", device.name.UTF8String);
        }
        size_t jobs=data[1].len/24, tiles=data[5].len/4-1;
        double t=profile ? nowMs() : 0;
        if (!info[2] || masks) {
            retire(cursor);
            frame = [queue commandBuffer];
        }
        // Raw-mask verification retires each strip. Preserve earlier pixels
        // and the shared inputs across those command-buffer boundaries.
        if (!info[2]) {
            coverMs=compositeMs=setupMs=encodeMs=submitMs=0;
            strips=jobsTotal=edgeLists=payload=kept=0;
            // Tracked writes on one queue preserve unchanged final tiles.
            sceneWidth=info[0]; sceneHeight=info[3];
            size_t pixels=(size_t)info[0]*info[3]*4;
            if (!rgba || rgba.length!=pixels)
                rgba = [device newBufferWithLength:pixels options:0];
            // New layouts and growth start cold. Older in-flight commands
            // retain their buffers. A zero alpha marks an unfilled pixel.
            size_t need=MAX(1,info[5])*16;
            if (info[6] || !atlas || atlas.length<need) {
                size_t size=16;
                while(size<need) size*=2;
                atlas=[device newBufferWithLength:size options:MTLResourceStorageModeShared];
                if (!atlas) abort();
                memset(atlas.contents,0,size);
            }
            static unsigned lastPrefix, lastWidth;
            size_t length=info[7] ? pixels*4 : 16;
            if (!prefix || lastPrefix!=info[7] || lastWidth!=info[0] || prefix.length!=length) {
                prefix=[device newBufferWithLength:length options:MTLResourceStorageModeShared];
                if (!prefix) abort();
                memset(prefix.contents,0,length);
                lastPrefix=info[7];
                lastWidth=info[0];
            }
            paints=upload(data[4]);
            stops=upload(data[6]);
            // Only a complete, immutable decoded entry has a version.
            // A mixed payload is always copied before the host arena resets.
            static uint64_t resident;
            if (!version || version!=resident) {
                texels=upload(data[7]);
                resident=version;
                if(profile) payload+=data[7].len;
            }
        }
        id<MTLCommandBuffer> cb=frame;
        // The immutable suffix survives strip and frame boundaries. Tracked
        // commands on the same queue publish first-use writes before reads.
        size_t bytes=MAX(jobs,info[4])*2048;
        if (!bits || bits.length < bytes)
            bits=[device newBufferWithLength:MAX(16,bytes) options:MTLResourceStorageModeShared];
        if (!bits || !rgba || !cb) abort();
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
            [enc setBuffer:bits offset:0 atIndex:2];
            dispatch(enc,coverage,jobs*256);
            if(profile) {
                encodeMs+=nowMs()-t;
                sample(cb,&coverMs);
                t=nowMs();
                cb=frame=[queue commandBuffer];
            }
        }
        id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
        [enc setBuffer:bits offset:0 atIndex:0];
        for(int i=1;i<=4;i++) [enc setBuffer:(i==3 ? paints : upload(data[i+1])) offset:0 atIndex:i];
        [enc setBuffer:rgba offset:0 atIndex:5];
        [enc setBuffer:stops offset:0 atIndex:7];
        [enc setBuffer:texels offset:0 atIndex:8];
        [enc setBuffer:atlas offset:0 atIndex:9];
        [enc setBuffer:prefix offset:0 atIndex:10];
        [enc setBytes:info+7 length:4 atIndex:11];
        [enc setBytes:info length:16 atIndex:6];
        dispatch(enc,composite,tiles*256);
        if(profile) {
            encodeMs+=nowMs()-t;
            sample(cb,&compositeMs);
            if(info[2]+tiles < info[1]*((info[3]+15)/16)) {
                frame=[queue commandBuffer];
                if(!masks) return;
            }
            fprintf(stderr,"TILE_STATS prefix=%u strips=%zu kept=%zu jobs=%zu edges=%zu upload=%zu setup_ms=%.3f encode_ms=%.3f submit_ms=%.3f membership_ms=%.3f ordered_ms=%.3f\n",
                    info[7],strips,kept,jobsTotal,edgeLists,payload,setupMs,encodeMs,submitMs,coverMs,compositeMs);
        }
        // Tracked dependencies order each strip's mask writes and reads.
        if (!masks && info[2]+tiles < info[1]*((info[3]+15)/16)) return;
        if(!profile) [cb commit];
        pending[cursor]=cb;
        frame=nil;
        if (output || masks) {
            retire(cursor);
            if(masks && jobs) memcpy(masks,bits.contents,jobs*2048);
            if(output && info[2]+tiles == info[1]*((info[3]+15)/16)) memcpy(output,rgba.contents,rgba.length);
        }
        cursor=(cursor+1)%3;
    }
}

// Live presentation borrows the persistent straight-alpha resolve after drain.
id<MTLBuffer> tileResolve(unsigned *w, unsigned *h) {
    *w=sceneWidth;
    *h=sceneHeight;
    return rgba;
}
