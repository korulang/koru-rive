// oracle/gradump — ref draw stream with resolved gradient stops.
//
// Same advance+draw pass as dump.cpp (artboard->instance, sm->advanceAndApply,
// inst->advance, inst->draw) but the factory captures every gradient shader's
// resolved (colors[], stops[]) at makeLinearGradient/makeRadialGradient time.
// GradPaint copies the params into itself at shader() time (no pointer map —
// shaders are refcounted and freed between draws, so pointer keys dangle).
//
// usage: gradump <file.riv> [frames] [dt] [artboard-index]

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "rive/animation/state_machine_instance.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/renderer.hpp"
#include "record.hpp"

using namespace rive;

static const uint64_t GRAD_MAGIC = 0x6b726f67deadbeefULL;

struct GradParams
{
  uint64_t magic = 0;
  std::string kind;
  std::vector<uint32_t> colors;
  std::vector<float> stops;
};

struct GradShader : public RenderShader
{
  GradParams p;
};

class GradPaint : public oracle::RecordingPaint
{
public:
  GradParams grad; // copied at shader() time; magic==0 means no gradient
  void shader(rcp<RenderShader> s) override
  {
    oracle::RecordingPaint::shader(s);
    grad = GradParams();
    if (s.get())
    {
      auto* gs = static_cast<GradShader*>(s.get());
      if (gs->p.magic == GRAD_MAGIC) grad = gs->p;
    }
  }
};

static GradShader* makeGrad(const char* kind, const ColorInt colors[], const float stops[], size_t count)
{
  auto* g = new GradShader();
  g->p.magic = GRAD_MAGIC;
  g->p.kind = kind;
  g->p.stops.assign(stops, stops + count);
  for (size_t i = 0; i < count; i++) g->p.colors.push_back((uint32_t)colors[i]);
  return g;
}

class GradFactory : public oracle::RecordingFactory
{
public:
  rcp<RenderShader> makeLinearGradient(
      float sx, float sy, float ex, float ey,
      const ColorInt colors[], const float stops[], size_t count) override
  {
    char kb[96];
    snprintf(kb, sizeof(kb), "linear %.4f %.4f %.4f %.4f", sx, sy, ex, ey);
    return rcp<RenderShader>(makeGrad(kb, colors, stops, count));
  }
  rcp<RenderShader> makeRadialGradient(
      float cx, float cy, float radius,
      const ColorInt colors[], const float stops[], size_t count) override
  {
    char kb[96];
    snprintf(kb, sizeof(kb), "radial %.4f %.4f %.4f", cx, cy, radius);
    return rcp<RenderShader>(makeGrad(kb, colors, stops, count));
  }
  rcp<RenderShader> makeAngularGradient(
      const ColorInt colors[], const float stops[], size_t count) override
  {
    return rcp<RenderShader>(makeGrad("angular", colors, stops, count));
  }
  rcp<RenderPaint> makeRenderPaint() override
  {
    return rcp<GradPaint>(new GradPaint());
  }
};

class GradRenderer : public oracle::RecordingRenderer
{
public:
  void drawPath(RenderPath* path, RenderPaint* paint) override
  {
    oracle::RecordingRenderer::drawPath(path, paint);
    auto* gp = static_cast<GradPaint*>(paint);
    if (gp->grad.magic == GRAD_MAGIC)
    {
      std::string s = std::string(depth * 2, ' ') + "GRAD " + gp->grad.kind;
      for (size_t i = 0; i < gp->grad.colors.size(); i++)
      {
        char cb[64];
        snprintf(cb, sizeof(cb), " [%.4f #%08x]", gp->grad.stops[i], gp->grad.colors[i]);
        s += cb;
      }
      out += s + "\n";
    }
  }
};

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  fseek(fp, 0, SEEK_END);
  long n = ftell(fp);
  fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n) { fprintf(stderr, "short read\n"); exit(2); }
  fclose(fp);
  return bytes;
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: gradump <file.riv> [frames] [dt] [ab]\n"); return 2; }
  int frames = argc > 2 ? atoi(argv[2]) : 3;
  float dt = argc > 3 ? (float)atof(argv[3]) : (1.0f / 30.0f);
  int onlyAb = argc > 4 ? atoi(argv[4]) : -1;

  GradFactory factory;
  auto bytes = readFile(argv[1]);
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed %d\n", (int)result); return 1; }

  GradRenderer renderer;
  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    if (onlyAb >= 0 && (int)ai != onlyAb) continue;
    auto artboard = file->artboard(ai);
    if (!artboard) continue;
    renderer.out += "ARTBOARD " + std::to_string(ai) + " name=" + artboard->name().c_str() + "\n";
    auto probe = artboard->instance();
    size_t smCount = probe->stateMachineCount();
    for (size_t si = 0; si < smCount; si++)
    {
      auto inst = artboard->instance();
      auto sm = inst->stateMachineAt(si);
      if (!sm) continue;
      renderer.out += "--- sm" + std::to_string(si) + " ---\n";
      for (int f = 0; f < frames; f++)
      {
        sm->advanceAndApply(dt);
        inst->advance(dt);
        char mark[64];
        snprintf(mark, sizeof(mark), "--- frame %d t=%.4f ---\n", f, (f + 1) * dt);
        renderer.out += mark;
        inst->draw(&renderer);
      }
    }
  }
  printf("%s", renderer.out.c_str());
  return 0;
}
