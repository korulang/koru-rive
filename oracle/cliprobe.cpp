// oracle/cliprobe — map golden clipPath ops to the drawables that emit them.
//
// Draws an artboard's static pose through the recording renderer with a
// DrawVisitor that tags every drawable boundary into the same op stream.
// clipPath markers then sit between VISIT lines naming the drawable that
// owns them — ref's true clip-source census, no guessing.
//
// usage: cliprobe <file.riv> [artboard-index]

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/core.hpp"
#include "rive/drawable.hpp"
#include "rive/shapes/clipping_shape.hpp"
#include "rive/file.hpp"
#include "rive/renderer.hpp"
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

struct VisitCtx { oracle::RecordingRenderer* rr; Artboard* inst; };
static void visit(void* ctx, Drawable* d, Renderer* r)
{
  auto* vc = static_cast<VisitCtx*>(ctx);
  auto* rr = vc->rr;
  // storage index in inst->drawables() — maps emission order back to
  // m_Drawables position so the two orders can be compared directly
  int sidx = -1;
  size_t k = 0;
  for (auto* sd : vc->inst->drawables()) { if (sd == d) { sidx = (int)k; break; } k++; }
  const char* mark = d->isClipStart() ? "CLIP-START" :
                     d->isClipEnd() ? "CLIP-END" :
                     d->isMaskStart() ? "MASK-START" :
                     d->isMaskEnd() ? "MASK-END" : "DRAW";
  char buf[200];
  snprintf(buf, sizeof(buf), "VISIT %s tk=%u sidx=%d hidden=%d\n", mark, d->coreType(),
           sidx, (int)d->isHidden());
  rr->out += buf;
  d->draw(r);
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: cliprobe <file.riv> [artboard-index]\n"); return 2; }
  size_t want = argc > 2 ? (size_t)atoi(argv[2]) : 0;
  oracle::RecordingFactory factory;
  auto bytes = readFile(argv[1]);
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed result=%d\n", (int)result); return 1; }

  Artboard* ab = file->artboard(want);
  if (!ab) { fprintf(stderr, "no artboard %zu\n", want); return 1; }
  // instance + advance so sortDrawOrder runs on the clone; the draw chain
  // lives on the instance, not the deferred source body
  auto inst = ab->instance();
  inst->advance(0.0f);
  // drawDrawableRange walks PREV from m_FirstDrawable — dump that chain
  {
    size_t e = 0;
    for (auto* d = inst->firstDrawable(); d != nullptr; d = d->prevDrawable()) {
      int sidx = -1; size_t k = 0;
      for (auto* sd : inst->drawables()) { if (sd == d) { sidx = (int)k; break; } k++; }
      AABB b; d->paintedWorldBounds(&b);
      printf("E %03zu sidx=%d tk=%u hidden=%d bb=%.0f,%.0f,%.0f,%.0f\n",
             e++, sidx, d->coreType(), (int)d->isHidden(),
             b.minX, b.minY, b.maxX, b.maxY);
      if (e > 90) break;
    }
  }
  {
    oracle::RecordingRenderer rr;
    VisitCtx vc{ &rr, inst.get() };
    inst->drawInternal(&rr, visit, &vc);
    fputs(rr.out.c_str(), stdout);
  }
  printf("ARTBOARD %s drawables=%zu\n", inst->name().c_str(), inst->drawables().size());
  // children order: does the .riv encode sibling order separately from
  // object index? print coreType sequence for direct children of the AB
  {
    size_t ci = 0;
    for (auto* c : inst->children()) {
      printf("C %02zu tk=%u name=%s\n", ci++, c->coreType(), c->name().c_str());
    }
  }
  // incoming edges: which components list each big drawable in
  // dependents()? find the artboard-sized rect and print its dependents
  for (auto* d : inst->drawables()) {
    AABB b; d->paintedWorldBounds(&b);
    if (b.maxX - b.minX > 3000) {
      printf("DEP drawable tk=%u go=%u bb=%.0f,%.0f,%.0f,%.0f ndeps=%zu\n",
             d->coreType(), (unsigned)d->graphOrder(), b.minX, b.minY, b.maxX, b.maxY,
             d->dependents().size());
      size_t k = 0;
      for (auto* dep : d->dependents()) {
        printf("  dep %02zu tk=%u name=%s go=%u\n", k++, dep->coreType(),
               dep->name().c_str(), (unsigned)dep->graphOrder());
        if (k > 20) break;
      }
    }
  }
  size_t di = 0;
  for (auto* d : inst->drawables()) {
    const char* mark = d->isClipStart() ? "CLIP-START" :
                       d->isClipEnd() ? "CLIP-END" :
                       d->isMaskStart() ? "MASK-START" :
                       d->isMaskEnd() ? "MASK-END" : "DRAW";
    AABB b;
    d->paintedWorldBounds(&b);
    printf("D %04zu %s tk=%u name=%s hidden=%d go=%u bb=%.0f,%.0f,%.0f,%.0f\n", di++, mark, d->coreType(),
           d->name().c_str(), (int)d->isHidden(), (unsigned)d->graphOrder(), b.minX, b.minY, b.maxX, b.maxY);
  }
  return 0;
}
