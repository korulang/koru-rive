// probe_paints — ground truth for FLD m_ShapePaints membership and Text runs,
// recursing into mounted artboard instances (NestedArtboard) so list/chart
// content is reached. Same link recipe as oracle/build-dump.sh / probe_yoga.cpp.
// usage: probe_paints <file.riv> [artboard-name]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/drawable.hpp"
#include "rive/file.hpp"
#include "rive/foreground_layout_drawable.hpp"
#include "rive/layout_component.hpp"
#include "rive/nested_artboard.hpp"
#include "rive/shapes/shape.hpp"
#include "rive/shapes/paint/shape_paint.hpp"
#include "rive/shapes/paint/solid_color.hpp"
#include "rive/shapes/paint/linear_gradient.hpp"
#include "rive/shapes/paint/radial_gradient.hpp"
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

static void dumpInstance(ArtboardInstance* inst, const std::string& tag, int depth);

static void dumpObjects(Component* parent, ArtboardInstance* inst,
                        const std::string& tag, int depth)
{
  const size_t objects = inst->count<Component>();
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
  (void)parent; (void)slotOf;

  for (size_t i = 0; i < objects; i++)
  {
    Component* c = inst->objectAt<Component>(i);
    if (!c) continue;
    const int idx = inst->objectIndex(c);
    const int pidx = c->parent() ? inst->objectIndex(static_cast<Core*>(c->parent())) : -1;

    if (c->is<ForegroundLayoutDrawable>())
    {
      auto* fld = c->as<ForegroundLayoutDrawable>();
      printf("%*sFLD idx=%d parent=%d paints=%zu\n", depth * 2, "", idx, pidx, fld->shapePaints().size());
      for (auto* p : fld->shapePaints())
      {
        const int pi = inst->objectIndex(static_cast<Core*>(p));
        const int pparent = p->parent() ? inst->objectIndex(static_cast<Core*>(p->parent())) : -1;
        printf("%*s  paint slot=%d type=%u paintParent=%d\n", depth * 2, "", pi, (unsigned)p->coreType(), pparent);
      }
    }
    else if (c->is<LayoutComponent>())
    {
      auto* lc = c->as<LayoutComponent>();
      printf("%*sLAYOUT idx=%d parent=%d paints=%zu\n", depth * 2, "", idx, pidx, lc->shapePaints().size());
      for (auto* p : lc->shapePaints())
      {
        const int pi = inst->objectIndex(static_cast<Core*>(p));
        printf("%*s  paint slot=%d type=%u\n", depth * 2, "", pi, (unsigned)p->coreType());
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
      printf("%*sTEXT idx=%d parent=%d runs=%d nonempty=%d\n", depth * 2, "", idx, pidx, nRuns, nNonEmpty);
    }
    else if (c->is<NestedArtboard>() && depth < 8)
    {
      auto* na = c->as<NestedArtboard>();
      ArtboardInstance* nested = na->artboardInstance(0);
      if (nested)
      {
        std::string nname = "?";
        if (Artboard* src = na->sourceArtboard()) nname = src->name();
        const std::string ntag = tag + ">" + nname;
        printf("%*sNEST idx=%d -> %s objects=%zu\n", depth * 2, "", idx, nname.c_str(), nested->count<Component>());
        dumpInstance(nested, ntag, depth + 1);
      }
    }
  }
}

static void dumpInstance(ArtboardInstance* inst, const std::string& tag, int depth)
{
  const size_t objects = inst->count<Component>();
  printf("%*sARTBOARD objects=%zu tag=%s drawables=%zu\n", depth * 2, "", objects, tag.c_str(), inst->drawables().size());
  // True draw list: every Drawable plus injected LayoutComponent proxies.
  // For each proxy print the owner layout and its paints' shouldDraw/pickPath
  // verdicts — the exact count of drawPaths the reference records per layout.
  for (auto* d : inst->drawables())
  {
    if (d->isProxy())
    {
      auto* pd = d->as<DrawableProxy>()->proxyDrawing();
      auto* lc = static_cast<LayoutComponent*>(pd); // layout proxies wrap LayoutComponent
      const int lidx = inst->objectIndex(static_cast<Core*>(lc));
      int ok = 0, tot = 0;
      for (auto* p : lc->shapePaints())
      {
        tot++;
        ShapePaintPath* pp = nullptr;
        const bool sd = p->shouldDraw();
        if (sd) pp = p->pickPath(lc);
        if (sd && pp != nullptr) ok++;
        const int pi = inst->objectIndex(static_cast<Core*>(p));
        const auto* mut = p->paint();
        const int mi = mut ? inst->objectIndex(static_cast<Core*>(const_cast<Component*>(mut))) : -1;
        const char* mk = "none";
        if (mut)
        {
          if (mut->is<SolidColor>()) mk = "solid";
          else if (mut->is<LinearGradient>()) mk = "linear";
          else if (mut->is<RadialGradient>()) mk = "radial";
        }
        printf("%*s  paint slot=%d type=%u mut=%s(%d) sd=%d path=%d\n", depth * 2, "", pi, (unsigned)p->coreType(), mk, mi, (int)sd, pp != nullptr);
      }
      // Ancestor chain type keys — names what blocks our 409-only descent.
      std::string chain;
      for (Component* a = lc->parent(); a != nullptr; a = a->parent())
      {
        char buf[16];
        snprintf(buf, sizeof buf, "%u>" , (unsigned)a->coreType());
        chain += buf;
        if (a->is<Artboard>()) break;
      }
      printf("%*sLAYOUTPROXY idx=%d paints=%d draw=%d chain=%s\n", depth * 2, "", lidx, tot, ok, chain.c_str());
    }
  }
  dumpObjects(nullptr, inst, tag, depth);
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
    dumpInstance(inst.get(), name, 0);
  }
  return 0;
}
