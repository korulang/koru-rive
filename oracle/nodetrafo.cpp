// oracle/nodetrafo — dump per-node local TRS + worldTransform for every
// TransformComponent in each artboard's component tree (ref ground truth).
//
// usage: nodetrafo <file.riv> [artboard-index] [name-substring-filter]

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/container_component.hpp"
#include "rive/core.hpp"
#include "rive/file.hpp"
#include "rive/node.hpp"
#include "rive/transform_component.hpp"
#include "rive/world_transform_component.hpp"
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

static void walk(Component* c, int depth, const char* filt)
{
  if (c == nullptr) return;
  if (c->is<TransformComponent>()) {
    auto* tc = c->as<TransformComponent>();
    // worldTransform lives on WorldTransformComponent
    Mat2D wt;
    bool haveWt = false;
    if (c->is<WorldTransformComponent>()) {
      wt = c->as<WorldTransformComponent>()->worldTransform();
      haveWt = true;
    }
    const char* nm = c->name().c_str();
    if (filt == nullptr || filt[0] == '\0' || strstr(nm, filt) || true) {
      if (haveWt)
        printf("N d=%d tk=%u nm='%s' x=%.4f y=%.4f r=%.4f sx=%.4f sy=%.4f | wt %.4f %.4f %.4f %.4f %.4f %.4f\n",
               depth, c->coreType(), nm, tc->x(), tc->y(), tc->rotation(),
               tc->scaleX(), tc->scaleY(), wt[0], wt[1], wt[2], wt[3], wt[4], wt[5]);
      else
        printf("N d=%d tk=%u nm='%s' x=%.4f y=%.4f r=%.4f sx=%.4f sy=%.4f | wt -\n",
               depth, c->coreType(), nm, tc->x(), tc->y(), tc->rotation(),
               tc->scaleX(), tc->scaleY());
    }
  }
  if (c->is<ContainerComponent>()) {
    for (auto* ch : c->as<ContainerComponent>()->children()) walk(ch, depth + 1, filt);
  }
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: nodetrafo file.riv [ab-index]\n"); return 2; }
  const char* filt = argc > 3 ? argv[3] : nullptr;
  int wantAb = argc > 2 ? atoi(argv[2]) : -1;
  auto bytes = readFile(argv[1]);
  oracle::RecordingFactory factory;
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed\n"); return 2; }
  for (size_t ai = 0; ai < file->artboardCount(); ai++) {
    if (wantAb >= 0 && (int)ai != wantAb) continue;
    Artboard* ab = file->artboard((uint32_t)ai);
    if (ab == nullptr) continue;
    auto inst = ab->instance();
    if (!inst) continue;
    inst->advance(0.0f);
    inst->advance(0.0f);
    printf("=== AB %zu '%s' ===\n", ai, inst->name().c_str());
    walk(inst.get(), 0, filt);
  }
  return 0;
}
