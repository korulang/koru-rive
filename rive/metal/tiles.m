#import <Metal/Metal.h>

// Synchronous verification path. Keep device objects alive across frames.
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
void renderTiles(Span library, const Span *data, const unsigned *info,
                 void *output, void *masks) {
    @autoreleasepool {
        if (!queue) {
            device = MTLCreateSystemDefaultDevice();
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
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        size_t jobs=data[1].len/20, tiles=data[5].len/4-1;
        id<MTLBuffer> bits=[device newBufferWithLength:MAX(16,jobs*2048) options:0];
        id<MTLBuffer> rgba=[device newBufferWithLength:info[0]*info[3]*4 options:0];
        if (!bits || !rgba || !cb) abort();
        if (jobs) {
            id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
            [enc setBuffer:upload(data[0]) offset:0 atIndex:0];
            [enc setBuffer:upload(data[1]) offset:0 atIndex:1];
            [enc setBuffer:bits offset:0 atIndex:2];
            dispatch(enc,coverage,jobs*256);
        }
        id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
        [enc setBuffer:bits offset:0 atIndex:0];
        for(int i=1;i<=4;i++) [enc setBuffer:upload(data[i+1]) offset:0 atIndex:i];
        [enc setBuffer:rgba offset:0 atIndex:5];
        [enc setBuffer:upload(data[6]) offset:0 atIndex:7];
        [enc setBuffer:upload(data[7]) offset:0 atIndex:8];
        [enc setBytes:info length:16 atIndex:6];
        dispatch(enc,composite,tiles*256);
        [cb commit];
        [cb waitUntilCompleted];
        if(cb.status!=MTLCommandBufferStatusCompleted) { NSLog(@"%@",cb.error); abort(); }
        if(masks && jobs) memcpy(masks,bits.contents,jobs*2048);
        for(size_t i=info[2];i<info[2]+tiles;i++) {
            size_t x=i%info[1]*16, y=i/info[1]*16;
            for(size_t row=y;row<MIN(y+16,info[3]);row++) {
                size_t off=(row*info[0]+x)*4;
                memcpy((char*)output+off,(char*)rgba.contents+off,MIN(16,info[0]-x)*4);
            }
        }
    }
}
