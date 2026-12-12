// oracle/gradprobe — dump every shape's paint gradients + stop colors,
// walked with the same path indexing as depdump so paths line up.
//
// usage: gradprobe <file.riv>
//   GRAD <path> <coreType> kind=<linear|radial|angular> geo=<...>
//   STOP <path> <idx> pos=<f> color=0xAARRGGBB
//   SOLID <path> <coreType> color=0xAARRGGBB
//
// Built against librive.a like depdump (see build-depdump.sh).

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/container_component.hpp"
#include "rive/core.hpp"
#include "rive/file.hpp"
#include "rive/shapes/paint/linear_gradient.hpp"
#include "rive/shapes/paint/radial_gradient.hpp"
#include "rive/shapes/paint/angular_gradient.hpp"
#include "rive/shapes/paint/gradient_stop.hpp"
#include "rive/shapes/paint/solid_color.hpp"
#include "rive/shapes/paint/shape_paint.hpp"
#include "rive/shapes/shape_paint_container.hpp"
#include "record.hpp"

using namespace rive;

static std::vector<unsigned char> readFile(const char* path)
{
  FILE* f = fopen(path, "rb");
  if (!f) { fprintf(stderr, "cannot open %s\n", path); exit(1); }
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  std::vector<unsigned char> buf(n);
  if (fread(buf.data(), 1, n, f) != (size_t)n) { fprintf(stderr, "read failed\n"); exit(1); }
  fclose(f);
  return buf;
}

static void dumpPaint(Component* paint, const std::string& path)
{
  const char* kind = nullptr;
  std::string geo;
  if (paint->is<LinearGradient>())
  {
    kind = "linear";
    auto* g = paint->as<LinearGradient>();
    char b[128];
    snprintf(b, sizeof b, "sx=%.4g sy=%.4g ex=%.4g ey=%.4g", g->startX(), g->startY(), g->endX(), g->endY());
    geo = b;
  }
  else if (paint->is<RadialGradient>())
  {
    kind = "radial";
    auto* g = paint->as<RadialGradient>();
    char b[160];
    snprintf(b, sizeof b, "sx=%.4g sy=%.4g ex=%.4g ey=%.4g", g->startX(), g->startY(), g->endX(), g->endY());
    geo = b;
  }
  else if (paint->is<AngularGradient>())
  {
    kind = "angular";
    auto* g = paint->as<AngularGradient>();
    char b[160];
    snprintf(b, sizeof b, "sx=%.4g sy=%.4g ex=%.4g ey=%.4g", g->startX(), g->startY(), g->endX(), g->endY());
    geo = b;
  }
  else if (paint->is<SolidColor>())
  {
    kind = "solid";
    geo = "";
  }
  else
  {
    kind = "other";
  }

  printf("GRAD %s kind=%s geo=%s\n", path.c_str(), kind, geo.c_str());

  if (paint->is<SolidColor>())
  {
    int c = paint->as<SolidColor>()->colorValue();
    printf("SOLID %s color=0x%08X\n", path.c_str(), (unsigned)c);
    return;
  }
  if (!paint->is<ContainerComponent>()) return;
  const auto& kids = paint->as<ContainerComponent>()->children();
  for (size_t i = 0; i < kids.size(); i++)
  {
    auto* stop = kids[i];
    if (!stop->is<GradientStop>()) continue;
    auto* gs = stop->as<GradientStop>();
    printf("STOP %s.%zu pos=%.6g color=0x%08X\n", path.c_str(), i, gs->position(), (unsigned)gs->colorValue());
  }
}

static void walk(Component* c, const std::string& path)
{
  printf("NODE %s type=%d name=%s kids=%s\n", path.c_str(), (int)c->coreType(), c->name().c_str(), c->is<ContainerComponent>() ? "Y" : "n");
  auto* spc = ShapePaintContainer::from(c);
  if (spc)
  {
    const auto& paints = spc->shapePaints();
    for (size_t i = 0; i < paints.size(); i++)
    {
      Component* p = paints[i]->paint();
      if (p)
      {
        std::string ppath = path.empty() ? std::to_string(i) : path + "." + std::to_string(i);
        // tag with paint index to keep fill vs stroke distinct
        char tag[32];
        snprintf(tag, sizeof tag, "%s#p%zu", ppath.c_str(), i);
        dumpPaint(p, tag);
      }
    }
  }
  if (!c->is<ContainerComponent>()) return;
  const auto& kids = c->as<ContainerComponent>()->children();
  for (size_t i = 0; i < kids.size(); i++)
  {
    walk(kids[i], path.empty() ? std::to_string(i) : path + "." + std::to_string(i));
  }
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: gradprobe <file.riv>\n"); return 2; }
  auto bytes = readFile(argv[1]);
  ImportResult result;
  oracle::RecordingFactory factory;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed\n"); return 1; }

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    auto artboard = file->artboard(ai);
    if (!artboard) continue;
    printf("HOST %zu name=%s w=%g h=%g\n", ai, artboard->name().c_str(), artboard->width(), artboard->height());
    auto inst = artboard->instance();
    walk(inst.get(), "");
  }
  return 0;
}
