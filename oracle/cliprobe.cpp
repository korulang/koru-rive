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

static void visit(void* ctx, Drawable* d, Renderer*)
{
  auto* rr = static_cast<oracle::RecordingRenderer*>(ctx);
  char buf[96];
  snprintf(buf, sizeof(buf), "VISIT tk=%u %s\n", d->coreType(),
           d->is<ClippingShape>() ? "(ClippingShape)" : "");
  rr->out += buf;
  fprintf(stderr, "VISIT-FIRED tk=%u\n", d->coreType());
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
  printf("ARTBOARD %s\n", ab->name().c_str());
  oracle::RecordingRenderer renderer;
  ab->advance(0.0f);
  ab->drawInternal(&renderer, visit, &renderer);
  printf("%s", renderer.out.c_str());
  return 0;
}
