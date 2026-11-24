// probe_paints — ground truth for FLD m_ShapePaints membership and Text runs.
// Same link recipe as oracle/build-dump.sh / probe_yoga.cpp.
// usage: probe_paints <file.riv> [artboard-name]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#define private public
#include "rive/shapes/shape.hpp"
#include "rive/shapes/paint/shape_paint.hpp"
#undef private

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/file.hpp"
#include "rive/foreground_layout_drawable.hpp"
#include "rive/layout_component.hpp"
#include "rive/shapes/shape_paint_container.hpp"
#include "rive/text/text.hpp"
#include "rive/text/text_value_run.hpp"
#include "utils/no_op_factory.hpp"

using namespace rive;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  fseek(fp, 0, SEEK_END); const long n = ftell(fp); fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n) { fprintf(stderr, "short read\n"); exit(2); }
  fclose(fp); return bytes;
}

static const char* tn(Component* c)
{
  if (c->is<ForegroundLayoutDrawable>()) return "FLD";
  if (c->is<LayoutComponent>()) return "LAYOUT";
  if (c->is<Text>()) return "TEXT";
  if (c->is<TextValueRun>()) return "TVRUN";
  if (c->is<Artboard>()) return "ARTBOARD";
  return "other";
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: probe_paints <file.riv> [artboard-name]\n"); return 2; }
  const char* path = argv[1];
  std::string wantName = argc > 2 ? argv[2] : "";
  auto bytes = readFile(path);
  NoOpFactory factory; ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed %d\n", (int)result); return 1; }

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    auto* source = file->artboard(ai);
    if (!source) continue;
    const std::string name = source->name();
    if (!wantName.empty() && name != wantName) continue;
    auto inst = source->instance();
    if (!inst) continue;
    inst->advance(0.0f);
    const size_t objects = inst->count<Component>();
    printf("ARTBOARD %zu name=%s objects=%zu\n", ai, name.c_str(), objects);

    std::map<int, Component*> byIndex;
    for (size_t i = 0; i < objects; i++)
    {
      Component* c = inst->objectAt<Component>(i);
      if (c) byIndex[inst->objectIndex(c)] = c;
    }
    auto slotOf = [&](Component* c) -> int {
      auto it = byIndex.find(inst->objectIndex(static_cast<Core*>(c)));
      return it == byIndex.end() ? -1 : it->first;
    };

    for (size_t i = 0; i < objects; i++)
    {
      Component* c = inst->objectAt<Component>(i);
      if (!c) continue;
      const int idx = inst->objectIndex(c);
      const int pidx = c->parent() ? slotOf(c->parent()) : -1;

      if (c->is<ForegroundLayoutDrawable>())
      {
        auto* fld = c->as<ForegroundLayoutDrawable>();
        printf("FLD idx=%d parent=%d paints=%zu\n", idx, pidx, fld->shapePaints().size());
        for (auto* p : fld->shapePaints())
        {
          const int pi = slotOf(static_cast<Component*>(p));
          const int pparent = p->parent() ? slotOf(static_cast<Component*>(p->parent())) : -1;
          printf("  paint slot=%d type=%u paintParent=%d\n", pi, (unsigned)p->coreType(), pparent);
        }
      }
      else if (c->is<LayoutComponent>())
      {
        auto* lc = c->as<LayoutComponent>();
        printf("LAYOUT idx=%d parent=%d paints=%zu\n", idx, pidx, lc->shapePaints().size());
        for (auto* p : lc->shapePaints())
        {
          const int pi = slotOf(static_cast<Component*>(p));
          printf("  paint slot=%d type=%u\n", pi, (unsigned)p->coreType());
        }
      }
      else if (c->is<Text>())
      {
        auto* t = c->as<Text>();
        int nRuns = 0, nNonEmpty = 0;
        for (auto* ch : t->children())
        {
          if (ch->is<TextValueRun>())
          {
            nRuns++;
            auto* vr = ch->as<TextValueRun>();
            if (!vr->text().empty()) nNonEmpty++;
          }
        }
        printf("TEXT idx=%d parent=%d runs=%d nonempty=%d\n",
               idx, pidx, nRuns, nNonEmpty);
      }
    }
  }
  return 0;
}
