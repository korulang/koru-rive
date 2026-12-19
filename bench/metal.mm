#import <Metal/Metal.h>
#include "rive/renderer/metal/render_context_metal_impl.h"
#include "rive/renderer/rive_renderer.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/scene.hpp"
#include <chrono>
#include <fstream>

using namespace rive::gpu;
using Clock = std::chrono::steady_clock;

int main(int argc, char** argv) {
  if (argc < 3) return 1;
  @autoreleasepool {
    auto device = MTLCreateSystemDefaultDevice();
    auto queue = [device newCommandQueue];
    RenderContextMetalImpl::ContextOptions options;
    options.shaderCompilationMode = ShaderCompilationMode::alwaysSynchronous;
    auto ctx = RenderContextMetalImpl::MakeContext(device, options);
    auto impl = ctx->static_impl_cast<RenderContextMetalImpl>();
    impl->setCommandQueue(queue);
    std::ifstream input(argv[1], std::ios::binary);
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>(input), {});
    auto file = rive::File::import(bytes, ctx.get());
    if (!file) return 2;
    auto board = file->artboardDefault();
    // defaultScene also selects animation 0 when no state machine exists.
    auto scene = board->defaultScene();
    uint32_t w = board->width(), h = board->height();
    auto target = impl->makeRenderTarget(MTLPixelFormatBGRA8Unorm, w, h);
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                  width:w height:h mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModeShared;
    auto texture = [device newTextureWithDescriptor:desc];
    target->setTargetTexture(texture);
    fprintf(stderr, "%s %ux%u %s\n", device.name.UTF8String, w,h,scene?"scene":"pose");
    int count = atoi(argv[2]);
    for (int i=0; i<count; ++i) @autoreleasepool {
      auto start = Clock::now();
      float dt = (i == 0 && !board->stateMachineCount()) ? 0.f : 1.f/30;
      if (scene) scene->advanceAndApply(dt);
      else board->advance(dt);
      ctx->beginFrame({.renderTargetWidth=w, .renderTargetHeight=h,
                       .loadAction=LoadAction::clear, .clearColor=0});
      rive::RiveRenderer renderer(ctx.get());
      board->draw(&renderer);
      auto cb = [queue commandBuffer];
      ctx->flush({.renderTarget=target.get(), .externalCommandBuffer=(__bridge void*)cb});
      [cb commit];
      [cb waitUntilCompleted];
      auto elapsed = std::chrono::duration<double, std::micro>(Clock::now()-start);
      if (cb.status != MTLCommandBufferStatusCompleted) { NSLog(@"%@",cb.error); return 3; }
      printf("total_us=%.3f\n", elapsed.count());
      if (argc > 3) {
        std::vector<uint8_t> data(w*h*4);
        [texture getBytes:data.data() bytesPerRow:w*4 fromRegion:MTLRegionMake2D(0,0,w,h) mipmapLevel:0];
        std::ofstream(std::string(argv[3])+std::to_string(i)+".bgra", std::ios::binary)
          .write((char*)data.data(), data.size());
      }
    }
  }
}
