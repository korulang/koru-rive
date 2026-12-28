#import <Metal/Metal.h>
#import <simd/simd.h>

extern id<MTLBuffer> tileResolve(unsigned *w, unsigned *h);
static id<MTLCommandBuffer> reader;
static double viewportWidth, viewportHeight;
void tileViewport(double *width, double *height) {
    *width=viewportWidth;
    *height=viewportHeight;
}
static id<MTLRenderPipelineState> pipeline;

// Canvas and tiles have separate queues. Finish the previous drawable's
// read before letting ordered() overwrite even one tile of the resolve.
void waitTileReader(void) {
    if (!reader) return;
    [reader waitUntilCompleted];
    if (reader.error) { NSLog(@"%@",reader.error); abort(); }
    reader=nil;
}

void presentTiles(id<MTLRenderCommandEncoder> enc, id<MTLCommandBuffer> cmd,
                  id<MTLRenderPipelineState> restore, float width, float height, const void *bytes, size_t length) {
    unsigned w,h;
    id<MTLBuffer> pixels=tileResolve(&w,&h);
    id<MTLDevice> device=enc.device;
    if (!pixels || pixels.device!=device) abort();
    if (!pipeline) {
        NSError *error=nil;
        dispatch_data_t data=dispatch_data_create(bytes,length,NULL,DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        id<MTLLibrary> lib=[device newLibraryWithData:data error:&error];
        if (!lib) { NSLog(@"%@",error); abort(); }
        MTLRenderPipelineDescriptor *desc=[MTLRenderPipelineDescriptor new];
        desc.vertexFunction=[lib newFunctionWithName:@"sceneVertex"];
        desc.fragmentFunction=[lib newFunctionWithName:@"scenePixel"];
        MTLRenderPipelineColorAttachmentDescriptor *a=desc.colorAttachments[0];
        a.pixelFormat=MTLPixelFormatBGRA8Unorm;
        a.blendingEnabled=YES;
        a.sourceRGBBlendFactor=MTLBlendFactorSourceAlpha;
        a.sourceAlphaBlendFactor=MTLBlendFactorOne;
        a.destinationRGBBlendFactor=a.destinationAlphaBlendFactor=MTLBlendFactorOneMinusSourceAlpha;
        pipeline=[device newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!pipeline) { NSLog(@"%@",error); abort(); }
    }
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:NO];
    d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> scene=[pixels newTextureWithDescriptor:d offset:0 bytesPerRow:w*4];
    if (!scene) abort();
    viewportWidth=width;
    viewportHeight=height;
    float scale=fminf(width/w,height/h);
    vector_float4 rect={scale*w/width,scale*h/height,0,0}, crop={0,0,1,1}, tint={1,1,1,1};
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:&rect length:sizeof(rect) atIndex:0];
    [enc setVertexBytes:&crop length:sizeof(crop) atIndex:1];
    [enc setFragmentTexture:scene atIndex:0];
    [enc setFragmentBytes:&tint length:sizeof(tint) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc setRenderPipelineState:restore];
    reader=cmd;
}
