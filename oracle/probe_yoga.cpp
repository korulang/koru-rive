// probe_yoga — print the layout rive-cpp's own Yoga solve actually produces.
//
// WHAT THIS IS
//   A ground-truth oracle for layout placement, NOT rive/index.kz's opinion of
//   it. It loads a .riv with the real rive runtime, advances the artboard to its
//   static pose, and prints every LayoutComponent's computed box and world
//   transform plus every TransformConstraint's computed target transform. Use it
//   whenever you are about to believe a number about layout placement.
//
// OUTPUT FORMAT
//   ARTBOARD <n> name=<name> objects=<count>
//   LC idx=<i> type=LayoutComponent(409) parent=<i> box=(l,t,w,h) pad=(l,t,r,b)
//      world=(tx,ty) worldM=[a b c d tx ty]
//   TC idx=<i> type=TransformConstraint(83) parent=<i> targetId=<id> target=<i>
//      tgtXform=(tx,ty) tgtBounds=(l,t,w,h) origin=(ox,oy) strength=<s> space=(src,dst)
//
//   `box` is LayoutComponent::layoutX()/layoutY()/layoutWidth()/layoutHeight():
//   where the layout engine placed the box, in the parent's transform frame.
//   `worldM` is worldTransform(): the composed matrix (scale included).
//   `tgtXform` is TransformConstraint::targetTransform():
//       target->worldTransform() * translate(bounds.left + w*originX,
//                                           bounds.top  + h*originY)
//   with bounds = target->constraintBounds(), which for a LayoutComponent is
//   localBounds() = (0, 0, computedWidth, computedHeight).
//
//   idx / target / targetId are rive runtime object indices. In a runtime build
//   `Id` is documented as the index of the referenced object in the containing
//   artboard's `m_Objects` (rive/core/id.hpp), so `targetId` IS the target's
//   index; the probe looks the target up in that same table. Those indices are
//   the file's per-artboard object slot — the `slot=` field printed by
//   `kr/rive:inspect` — NOT the decoder's array index `obj[N]`. Example: slot
//   326 is decoder obj[2419] in data_viz_demo.riv. Match by slot, or by box.
//
//   NOTE: this probe does not call Artboard::resolve(). In the prebuilt
//   rive-cpp/out/debug/librive.a it returns null for every id, including
//   resolve(0), while the non-virtual idOf()/objectIndex() agree with each
//   other (observed 2026-11-20; likely an archive/header skew). Since the
//   runtime Id is the m_Objects index anyway, indexing by targetId is
//   equivalent and uses only template code.
//
// WHAT WAS VERIFIED WITH IT (2026-11-20, rive/index.kz @ 1d85ad1; rive-cpp
// submodule unchanged since. The numbers below were produced by an earlier
// inline build of this same probe; re-running this file reproduces them.)
//
//   data_viz_demo.riv, artboard "Circles" (runtime idx 7, decoder obj 2066, 594x120):
//     LC 322 (decoder 2415) box=(0, 0, 594, 120)
//     LC 324 (decoder 2417) box=(0, 0, 594, 120)
//     LC 325 (decoder 2418) box=(0, 0, 594, 113.1582) pad=(100, 0, 100, 0)
//     LC 326 (decoder 2419) box=(100, 0, 56.2857, 113.1582) world=(100, 0)
//     LC 341 (decoder 2434) box=(0, 113.1582, 594, 6.8418) pad=(100, 0, 100, 2)
//     W idx=349 (decoder 2442) world=(156.2857, 113.1582)   <- the six white labels (-w)
//     W idx=2 (decoder 2068)  world=(156.2857, 56.5791)    <- the constrained circle (-w;
//        equals this TC's tgtXform at strength 1)
//     TC idx=5 targetId=326 target=326 tgtXform=(156.2857, 56.5791)
//        tgtBounds=(0, 0, 56.2857, 113.1582) origin=(1.000, 0.500) strength=1.000
//   => the TransformConstraint offset is (w*originX, h*originY) with the
//      COMPUTED size (56.2857, 56.5791), not the stored 25x110; the target world
//      is (100, 0), not (131.29, 58.16); and the y=113.158 draws are text, not
//      circles. See oracle/HANDOFF.md and the v2 brief.
//
//   data_viz_demo.riv, artboard "LineBars" (runtime idx 4, decoder obj 1166, 260x190):
//     LC 203 (decoder 1383) box=(0, 0, 260, 171.5269) pad=(10, 10, 10, 10)
//     LC 204 (decoder 1384) box=(10, 10, 40, 151.5269)
//     LC 205 (decoder 1385) box=(0, 45.4581, 40, 106.0688)
//     LC 241 (decoder 1430) box=(0, 171.5269, 260, 18.4731)
//     W idx=92 (decoder 1262) world=(30, 55.4581)         <- the data-point circle (-w)
//   => the brief's "(10,172) vs (30,54), constant +20/-118" paired our circle
//      with the reference's bottom-row TEXT label; the real delta is (0.25, 1.36).
//
// WHAT THIS PROBE DID *NOT* PRODUCE
//   The "ours" numbers in the second opinion (layoutSizeOf(2419)=394x120,
//   layoutOffsetOf(2419)=(100,0), layoutSizeOf(2434)=3.25x4.8409,
//   layoutOffsetOf(2434)=(0,120), LineBars 1383/1384/1385/1430 values) came from
//   a TEMPORARY INSTRUMENTED COPY of rive/index.kz in /tmp (debug prints added in
//   layoutSizeOf/layoutOffsetOf), not from this probe and not from the repo
//   decoder. They are reproducible from the repo only by re-adding those prints;
//   the committed tree has no such instrumentation. The reference-side values
//   above ARE reproducible from this file.
//
// BUILD + RUN
//   The link is oracle/build-dump.sh with dump.cpp swapped for this file
//   (librive.a lacks no_op_factory.o and renderer.o, and is built without RTTI):
//
//   c++ -std=c++17 -O0 -fno-rtti \
//     -I rive-cpp/include -I rive-cpp -I rive-cpp/renderer/include \
//     -I rive-cpp/dependencies/rive-app_yoga_rive_yoga_b40b7659aa14/yoga \
//     -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1/src \
//     -I rive-cpp/dependencies/rive-app_harfbuzz_rive_13.1.1 \
//     -I rive-cpp/dependencies/Tehreer_SheenBidi_v2.6/Headers \
//     oracle/probe_yoga.cpp \
//     rive-cpp/utils/no_op_factory.cpp rive-cpp/src/renderer.cpp \
//     rive-cpp/out/debug/librive.a rive-cpp/out/debug/librive_yoga.a \
//     rive-cpp/out/debug/librive_harfbuzz.a rive-cpp/out/debug/librive_sheenbidi.a \
//     rive-cpp/out/debug/libminiaudio.a rive-cpp/out/debug/libluau_vm.a \
//     -framework CoreFoundation -framework CoreText \
//     -framework CoreGraphics -framework Foundation \
//     -o /tmp/probe_yoga
//
//   /tmp/probe_yoga rive-cpp/tests/unit_tests/assets/data_viz_demo.riv          # all artboards
//   /tmp/probe_yoga rive-cpp/tests/unit_tests/assets/data_viz_demo.riv Circles  # by name
//   /tmp/probe_yoga rive-cpp/tests/unit_tests/assets/data_viz_demo.riv 7        # by index
//
//   Add -w to also print every other TransformComponent's world transform one
//   line each (`W idx=.. type=.. parent=.. world=(tx,ty) worldM=[..]`); that is
//   how the Text/Shape worlds quoted below are reproduced.
//   /tmp/probe_yoga -w rive-cpp/tests/unit_tests/assets/data_viz_demo.riv Circles
//
//   Whatever this prints for a box is what rive draws. If kr/rive disagrees, the
//   decoder is wrong; if this disagrees with the reference dumper's transforms,
//   the probe (or the fixture) changed, not the decoder.

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/constraints/transform_constraint.hpp"
#include "rive/file.hpp"
#include "rive/layout_component.hpp"
#include "rive/transform_component.hpp"
#include "utils/no_op_factory.hpp"

using namespace rive;

static const char* typeName(uint16_t t)
{
  switch (t)
  {
    case 1:
      return "Artboard";
    case 2:
      return "Node";
    case 3:
      return "Shape";
    case 4:
      return "Ellipse";
    case 41:
      return "RootBone";
    case 83:
      return "TransformConstraint";
    case 134:
      return "Text";
    case 409:
      return "LayoutComponent";
    case 513:
      return "ForegroundLayoutDrawable";
    case 559:
      return "ArtboardComponentList";
    default:
      return "other";
  }
}

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp)
  {
    fprintf(stderr, "cannot open %s\n", path);
    exit(2);
  }
  fseek(fp, 0, SEEK_END);
  const long n = ftell(fp);
  fseek(fp, 0, SEEK_SET);
  if (n < 0)
  {
    fprintf(stderr, "cannot stat %s\n", path);
    exit(2);
  }
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n)
  {
    fprintf(stderr, "short read %s\n", path);
    exit(2);
  }
  fclose(fp);
  return bytes;
}

int main(int argc, char** argv)
{
  if (argc < 2)
  {
    fprintf(stderr,
            "usage: probe_yoga [-w] <file.riv> [artboard-index|artboard-name]\n");
    return 2;
  }
  // Strip an optional -w (print every TransformComponent's world) anywhere.
  bool wantWorlds = false;
  std::vector<char*> args;
  for (int i = 1; i < argc; i++)
  {
    if (strcmp(argv[i], "-w") == 0)
    {
      wantWorlds = true;
    }
    else
    {
      args.push_back(argv[i]);
    }
  }
  if (args.empty())
  {
    fprintf(stderr,
            "usage: probe_yoga [-w] <file.riv> [artboard-index|artboard-name]\n");
    return 2;
  }
  const char* path = args[0];
  int wantIndex = -1;
  std::string wantName;
  if (args.size() > 1)
  {
    char* end = nullptr;
    const long v = strtol(args[1], &end, 10);
    if (end != args[1] && end != nullptr && *end == '\0')
    {
      wantIndex = (int)v;
    }
    else
    {
      wantName = args[1];
    }
  }

  auto bytes = readFile(path);
  NoOpFactory factory;
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file)
  {
    fprintf(stderr, "import failed result=%d\n", (int)result);
    return 1;
  }

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    if (wantIndex >= 0 && (int)ai != wantIndex)
    {
      continue;
    }
    auto* source = file->artboard(ai);
    if (source == nullptr)
    {
      continue;
    }
    const std::string name = source->name();
    if (!wantName.empty() && name != wantName)
    {
      continue;
    }
    // A fresh instance per artboard: advance(0) settles the static pose and
    // runs the Yoga solve, exactly as the recorder's first block does.
    auto inst = source->instance();
    if (!inst)
    {
      continue;
    }
    inst->advance(0.0f);

    const size_t objects = inst->count<Component>();
    printf("ARTBOARD %zu name=%s objects=%zu\n", ai, name.c_str(), objects);

    // Index every component by its runtime slot (m_Objects position), so a
    // TransformConstraint's targetId can be looked up without resolve().
    std::map<int, Component*> byIndex;
    for (size_t i = 0; i < objects; i++)
    {
      Component* c = inst->objectAt<Component>(i);
      if (c != nullptr)
      {
        byIndex[inst->objectIndex(c)] = c;
      }
    }

    for (size_t i = 0; i < objects; i++)
    {
      Component* c = inst->objectAt<Component>(i);
      if (c == nullptr)
      {
        continue;
      }
      // Slot index (m_Objects position), not the enumeration ordinal.
      const int idx = inst->objectIndex(c);
      const int parentIdx =
          c->parent() ? inst->objectIndex(static_cast<Core*>(c->parent())) : -1;
      const uint16_t type = c->coreType();

      if (c->is<LayoutComponent>())
      {
        auto* lc = c->as<LayoutComponent>();
        const Mat2D& w = lc->worldTransform();
        printf("LC idx=%d type=%s(%u) parent=%d "
               "box=(%.4f,%.4f,%.4f,%.4f) pad=(%.4f,%.4f,%.4f,%.4f) "
               "world=(%.4f,%.4f) worldM=[%.4f %.4f %.4f %.4f %.4f %.4f]\n",
               idx,
               typeName(type),
               type,
               parentIdx,
               lc->layoutX(),
               lc->layoutY(),
               lc->layoutWidth(),
               lc->layoutHeight(),
               lc->paddingLeft(),
               lc->paddingTop(),
               lc->paddingRight(),
               lc->paddingBottom(),
               w[4],
               w[5],
               w[0],
               w[1],
               w[2],
               w[3],
               w[4],
               w[5]);
      }

      if (c->is<TransformConstraint>())
      {
        auto* tc = c->as<TransformConstraint>();
        // In a runtime build Id is the m_Objects index of the target.
        const int targetIdx = (int)tc->targetId();
        const Mat2D tt = tc->targetTransform();
        auto targetIt = byIndex.find(targetIdx);
        Component* target =
            targetIt == byIndex.end() ? nullptr : targetIt->second;
        printf("TC idx=%d type=%s(%u) parent=%d targetId=%u target=%d "
               "tgtXform=(%.4f,%.4f) ",
               idx,
               typeName(type),
               type,
               parentIdx,
               (unsigned)tc->targetId(),
               targetIdx,
               tt[4],
               tt[5]);
        if (target != nullptr && target->is<TransformComponent>())
        {
          const AABB b =
              target->as<TransformComponent>()->constraintBounds();
          printf("tgtBounds=(%.4f,%.4f,%.4f,%.4f) ",
                 b.left(),
                 b.top(),
                 b.width(),
                 b.height());
        }
        else
        {
          printf("tgtBounds=(unresolved) ");
        }
        printf("origin=(%.3f,%.3f) strength=%.3f space=(%d,%d)\n",
               (double)tc->originX(),
               (double)tc->originY(),
               (double)tc->strength(),
               (int)tc->sourceSpace(),
               (int)tc->destSpace());
      }

      if (wantWorlds && !c->is<LayoutComponent>() && c->is<TransformComponent>())
      {
        const Mat2D& w = c->as<TransformComponent>()->worldTransform();
        printf("W idx=%d type=%s(%u) parent=%d world=(%.4f,%.4f) "
               "worldM=[%.4f %.4f %.4f %.4f %.4f %.4f]\n",
               idx,
               typeName(type),
               type,
               parentIdx,
               w[4],
               w[5],
               w[0],
               w[1],
               w[2],
               w[3],
               w[4],
               w[5]);
      }
    }
  }
  return 0;
}
