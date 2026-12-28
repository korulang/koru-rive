#import <Metal/Metal.h>
#import <simd/simd.h>
#import <AppKit/AppKit.h>

extern id<MTLBuffer> tileResolve(unsigned *w, unsigned *h);
static id<MTLCommandBuffer> reader;
// The event pump may resize or move the content under a stationary
// pointer without sending mouseMoved:. Query the current view in points.
static __weak NSWindow *window;
void tileViewport(double *width, double *height, double *x, double *y) {
    NSWindow *win=window;
    NSView *view=win.contentView;
    NSPoint p=[view convertPoint:win.mouseLocationOutsideOfEventStream fromView:nil];
    *width=view.bounds.size.width;
    *height=view.bounds.size.height;
    *x=p.x;
    *y=*height-p.y;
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

void drawTileRect(id<MTLRenderCommandEncoder> enc, id<MTLRenderPipelineState> restore,
                  float width, float height, float x, float y, float rw, float rh,
                  const void *bytes, size_t length) {
    if (width<=0 || height<=0 || rw<=0 || rh<=0) return;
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
    float scale=fminf(rw/w,rh/h);
    vector_float4 rect={scale*w/width,scale*h/height,(2*x+rw)/width-1,1-(2*y+rh)/height}, crop={0,0,1,1}, tint={1,1,1,1};
    [enc setRenderPipelineState:pipeline];
    [enc setVertexBytes:&rect length:sizeof(rect) atIndex:0];
    [enc setVertexBytes:&crop length:sizeof(crop) atIndex:1];
    [enc setFragmentTexture:scene atIndex:0];
    [enc setFragmentBytes:&tint length:sizeof(tint) atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [enc setRenderPipelineState:restore];
}

void presentTiles(id<MTLRenderCommandEncoder> enc, id<MTLCommandBuffer> cmd,
                  id<MTLRenderPipelineState> restore, NSWindow *win, float width, float height, const void *bytes, size_t length) {
    window=win;
    drawTileRect(enc,restore,width,height,0,0,width,height,bytes,length);
    reader=cmd;
}
