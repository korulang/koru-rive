// probe_anim — why does bench settle after f01? Compare advance patterns.
//   A: scene->advanceAndApply(dt) + default VM bound to inst+scene (bench.cpp)
//   B: sm->advanceAndApply(dt) + inst->advance(dt), no VM (dump.cpp)
//   C: sm->advanceAndApply(dt) only + test-style VM bound to SM
// Prints per-frame drawPaths/verbs/hash for each mode.
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/scene.hpp"
#include "rive/animation/state_machine_instance.hpp"
#include "record.hpp"

using namespace rive;
using clk = std::chrono::steady_clock;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  fseek(fp, 0, SEEK_END);
  long n = ftell(fp);
  fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n) { exit(2); }
  fclose(fp);
  return bytes;
}

class HashRenderer : public NoOpRenderer
{
public:
  uint64_t saves = 0, restores = 0, transforms = 0;
  uint64_t drawPaths = 0, clipPaths = 0, verbs = 0, points = 0;
  uint64_t hash = 1469598103934665603ull;
  void beginFrame() { *this = HashRenderer(); }
  void hmix(uint64_t v) { hash ^= v; hash *= 1099511628211ull; }
  void hmixf(float f) { uint32_t u; memcpy(&u, &f, 4); hmix(u); }
  void save() override { saves++; hmix(0x5A1); }
  void restore() override { restores++; hmix(0x5A2); }
  void transform(const Mat2D& m) override { transforms++; for (int i = 0; i < 6; i++) hmixf(m[i]); }
  void clipPath(RenderPath* path) override
  {
    clipPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    hmix(rp->rec.verbs.size()); hmix(rp->rec.pts.size());
    if (!rp->rec.pts.empty()) { hmixf(rp->rec.pts.front()); hmixf(rp->rec.pts.back()); }
  }
  void drawPath(RenderPath* path, RenderPaint* paint) override
  {
    drawPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    auto* pp = static_cast<oracle::RecordingPaint*>(paint);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    hmix(rp->rec.fillRule); hmix(pp->rec.style); hmix(pp->rec.color);
    hmixf(pp->rec.thickness); hmix(pp->rec.join); hmix(pp->rec.cap); hmix(pp->rec.blendMode);
    hmix(rp->rec.verbs.size()); hmix(rp->rec.pts.size());
    if (!rp->rec.pts.empty())
    {
      hmixf(rp->rec.pts.front());
      hmixf(rp->rec.pts[rp->rec.pts.size() > 1 ? 1 : 0]);
      hmixf(rp->rec.pts[rp->rec.pts.size() - 2]);
      hmixf(rp->rec.pts.back());
    }
  }
};

static void runMode(const char* tag, const char* path, char mode, int frames, float dt)
{
  oracle::RecordingFactory factory;
  auto bytes = readFile(path);
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed\n"); return; }
  auto inst = file->artboardDefault();
  if (!inst && file->artboardCount() > 0) inst = file->artboardAt(0);
  HashRenderer renderer;
  std::unique_ptr<Scene> scene;
  std::unique_ptr<StateMachineInstance> smi;
  rcp<ViewModelInstance> vm;
  if (mode == 'A')
  {
    scene = inst->defaultScene();
    vm = file->createDefaultViewModelInstance(inst.get());
    if (vm) { inst->bindViewModelInstance(vm); if (scene) scene->bindViewModelInstance(vm); }
  }
  else if (mode == 'B')
  {
    smi = inst->stateMachineAt(0);
  }
  else
  {
    smi = inst->stateMachineAt(0);
    int vmid = inst->viewModelId();
    vm = vmid == -1 ? file->createViewModelInstance(inst.get())
                    : file->createViewModelInstance(vmid, 0);
    if (vm && smi) smi->bindViewModelInstance(vm);
  }
  printf("== mode %c (%s) scene=%s sm=%p vm=%d\n", mode, tag,
         scene ? scene->name().c_str() : "-", (void*)smi.get(), vm ? 1 : 0);
  for (int f = 0; f < frames; f++)
  {
    renderer.beginFrame();
    bool kg = false;
    if (mode == 'A') kg = scene ? scene->advanceAndApply(dt) : inst->advance(dt);
    else if (mode == 'B') { kg = smi ? smi->advanceAndApply(dt) : false; inst->advance(dt); }
    else kg = smi ? smi->advanceAndApply(dt) : false;
    inst->draw(&renderer);
    if (f < 8 || f % 10 == 9 || f == frames - 1)
      printf("f%02d kg=%d draw=%llu clip=%llu verbs=%llu pts=%llu xform=%llu hash=%016llx\n",
             f, (int)kg, (unsigned long long)renderer.drawPaths,
             (unsigned long long)renderer.clipPaths, (unsigned long long)renderer.verbs,
             (unsigned long long)renderer.points, (unsigned long long)renderer.transforms,
             (unsigned long long)renderer.hash);
  }
}

int main(int argc, char** argv)
{
  const char* path = argc > 1 ? argv[1]
      : "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets/component_list_follow_path.riv";
  int frames = argc > 2 ? atoi(argv[2]) : 40;
  float dt = argc > 3 ? (float)atof(argv[3]) : (1.0f / 30.0f);
  runMode("bench-pattern", path, 'A', frames, dt);
  runMode("dump-pattern", path, 'B', frames, dt);
  runMode("test-pattern", path, 'C', frames, dt);
  return 0;
}
