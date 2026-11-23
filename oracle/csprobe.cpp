// oracle/csprobe — dump ClippingShape clip-contour membership flags.
//
// For every ClippingShape in the artboard: resolve its source node,
// collect is<Shape> descendants (ref's m_Shapes rule), and print each
// shape's paths() with isHidden()/isCollapsed()/pathFlags — the exact
// predicates pathComposer::worldPath applies when building clip
// contours. Answers whether a given path (e.g. hunter_x obj 6266) is
// excluded by collapse state vs hidden vs registration.
//
// usage: csprobe <file.riv> [artboard-index]

#include <cstdio>
#include <cstdlib>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/core.hpp"
#include "rive/file.hpp"
#include "rive/node.hpp"
#include "rive/shapes/clipping_shape.hpp"
#include "rive/shapes/path.hpp"
#include "rive/shapes/shape.hpp"
#include "record.hpp"

using namespace rive;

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

static void dumpShape(Shape* shape)
{
  printf("SHAPE name=%s collapsed=%d paths=%zu\n",
         shape->name().c_str(), (int)shape->isCollapsed(),
         shape->paths().size());
  for (auto* path : shape->paths())
  {
    printf("  PATH name=%s hidden=%d collapsed=%d flags=0x%x pts=%zu verbs=%zu empty=%d\n",
           path->name().c_str(),
           (int)path->isHidden(), (int)path->isCollapsed(),
           path->pathFlags(),
           path->rawPath().points().size(), path->rawPath().verbs().size(),
           (int)path->rawPath().empty());
    if (getenv("CSPROBE_POINTS"))
    {
      auto pts = path->rawPath().points();
      auto vbs = path->rawPath().verbs();
      for (size_t i = 0; i < vbs.size() && i < pts.size(); i++)
        printf("    V%d %.4f %.4f\n", (int)vbs[i], pts[i].x, pts[i].y);
    }
  }
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: csprobe <file.riv> [artboard-index]\n"); return 2; }
  size_t want = argc > 2 ? (size_t)atoi(argv[2]) : 0;
  auto bytes = readFile(argv[1]);
  ImportResult result;
  oracle::RecordingFactory factory;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (!file) { fprintf(stderr, "import failed\n"); return 1; }
  Artboard* ab = file->artboard(want);
  if (!ab) { fprintf(stderr, "no artboard %zu\n", want); return 1; }

  // settle one frame so SM/animation state (collapse sources) applies
  ab->advance(0.0f);

  std::vector<ClippingShape*> clips;
  ab->forAll([&](Component* c) -> bool {
    if (c->is<ClippingShape>()) clips.push_back(c->as<ClippingShape>());
    return true;
  });
  printf("artboard=%s clips=%zu\n", ab->name().c_str(), clips.size());
  for (auto* cs : clips)
  {
    printf("CS name=%s srcId=%u\n", cs->name().c_str(), cs->sourceId());
    Node* src = cs->source();
    if (!src) { printf("  <no source>\n"); continue; }
    src->forAll([&](Component* c) -> bool {
      if (c->is<Shape>()) dumpShape(c->as<Shape>());
      return true;
    });
  }
  return 0;
}
