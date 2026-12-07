// oracle/depdump — dependency-order ground truth from instrumented rive-cpp.
//
// usage: depdump <file.riv> [frames] [dt] [--check]
//   Emits per sampled frame, per artboard instance (path = host child
//   indices, e.g. 0.2.1):
//     NODE <path> <defIdx> local=<6f> world=<6f> renderOpacity=<f> childOpacity=<f>
//     CONSTRAINT <path> <defIdx> kind=<type> order=<i>
//     VALUE <path> <defIdx> key=<propKey> value=<f|u|s> writer=<class>
//     HOSTOPACITY <path> <f>
//   --check adds self-consistency verdicts: world == parent.world * local.
//
// SM arm: when the artboard carries a state machine (stateMachineCount()>0 —
// including the auto-generated one Artboard::initialize adds to empty
// artboards), each advance step runs the reference pair
//     sm->advanceAndApply(dt); inst->advance(dt);
// in that order — the same sequence oracle/dump uses per frame and the one
// rive-cpp's own state_machine_test.cpp and command_server's
// advanceStateMachine command use. advanceAndApply internally runs the
// artboard's advanceInternal(Animate|AdvanceNested|NewFrame)+updatePass;
// inst->advance then runs the plain IsRoot pass. Without it the dump is
// blind to every SM-driven value (state animations, nested SMs).
// stateMachineAt() mints a fresh StateMachineInstance per call, so it is
// created once per artboard instance and kept across the whole replay —
// the machine's state must persist between advances.
//
// librive.a is built without RTTI: type dispatch uses Core::is<T>() (coreType).

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/constraints/constraint.hpp"
#include "rive/container_component.hpp"
#include "rive/core.hpp"
#include "rive/file.hpp"
#include "rive/math/mat2d.hpp"
#include "rive/node.hpp"
#include "rive/scene.hpp"
#include "rive/transform_component.hpp"
#include "rive/world_transform_component.hpp"
#include "rive/animation/state_machine_instance.hpp"
#include "record.hpp"

using namespace rive;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp) { fprintf(stderr, "cannot open %s\n", path); exit(2); }
  fseek(fp, 0, SEEK_END); long n = ftell(fp); fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n) { fprintf(stderr, "short read\n"); exit(2); }
  fclose(fp); return bytes;
}

static void matMul(const Mat2D& a, const Mat2D& b, Mat2D& out)
{
  out[0] = a[0] * b[0] + a[2] * b[1];
  out[1] = a[1] * b[0] + a[3] * b[1];
  out[2] = a[0] * b[2] + a[2] * b[3];
  out[3] = a[1] * b[2] + a[3] * b[3];
  out[4] = a[0] * b[4] + a[2] * b[5] + a[4];
  out[5] = a[1] * b[4] + a[3] * b[5] + a[5];
}

struct Ctx {
  bool check;
  int fails;
  float opAccum;
  Mat2D parentWorld;
  bool hasParent;
};

static void emitNode(Component* c, const std::string& path, Ctx& ctx)
{
  if (!c->is<WorldTransformComponent>()) return;
  auto* wtc = static_cast<WorldTransformComponent*>(c);
  Mat2D local;
  if (c->is<Node>()) local = static_cast<Node*>(c)->localTransform();
  else local = Mat2D();
  const Mat2D& world = wtc->worldTransform();
  float ro = 1.0f, co = wtc->childOpacity();
  if (c->is<TransformComponent>()) ro = static_cast<TransformComponent*>(c)->renderOpacity();

  printf("NODE %s %u local=", path.c_str(), (unsigned)c->coreType());
  for (int i = 0; i < 6; i++) printf("%.6g ", local[i]);
  printf("world=");
  for (int i = 0; i < 6; i++) printf("%.6g ", world[i]);
  printf("renderOpacity=%.6g childOpacity=%.6g\n", ro, co);

  auto emitVal = [&](int key, float v) {
    printf("VALUE %s %u key=%d value=%.6g writer=t%u\n", path.c_str(),
           (unsigned)c->coreType(), key, v, (unsigned)c->coreType());
  };
  if (c->is<Node>()) {
    emitVal(13, local[4]);
    emitVal(14, local[5]);
    emitVal(15, std::atan2(local[1], local[0]));
    emitVal(16, std::hypot(local[0], local[1]));
    emitVal(17, std::hypot(local[2], local[3]));
  }
  emitVal(40, ro);
  emitVal(34, co);

  bool ikWritesWorld = false;
  if (c->is<TransformComponent>()) {
    const auto& cs = static_cast<TransformComponent*>(c)->constraints();
    for (size_t i = 0; i < cs.size(); i++) {
      printf("CONSTRAINT %s %u kind=%u order=%zu\n", path.c_str(),
             (unsigned)c->coreType(), (unsigned)cs[i]->coreType(), i);
      // IKConstraint(81) solves world-space bone transforms directly —
      // localTransform stays at its keyed value, so world != parent*local
      // is the constraint's correct output, not a consistency violation.
      if (cs[i]->coreType() == 81) ikWritesWorld = true;
    }
  }

  // Bone(40)/RootBone(41) worlds are solver/animation outputs — the IK pass
  // rewrites the whole chain's worldTransform without touching localTransform,
  // so composition does not hold for them even unconstrained-by-list nodes.
  const bool isBone = c->coreType() == 40 || c->coreType() == 41;
  if (ctx.check && ctx.hasParent && !ikWritesWorld && !isBone) {
    Mat2D expect; matMul(ctx.parentWorld, local, expect);
    float worst = 0;
    for (int i = 0; i < 6; i++) worst = std::max(worst, std::fabs(expect[i] - world[i]));
    if (worst > 1e-3f) {
      ctx.fails++;
      printf("CHECK FAIL world-mismatch path=%s worst=%.6g expect_t=%.4g,%.4g got_t=%.4g,%.4g\n",
             path.c_str(), worst, expect[4], expect[5], world[4], world[5]);
    }
  }
}

static void walk(Component* c, const std::string& path, Ctx& ctx)
{
  emitNode(c, path, ctx);
  if (!c->is<ContainerComponent>()) return;
  const auto& kids = c->as<ContainerComponent>()->children();
  Mat2D savedWorld = ctx.parentWorld;
  bool savedHas = ctx.hasParent;
  float savedOp = ctx.opAccum;
  if (c->is<WorldTransformComponent>()) {
    auto* wtc = static_cast<WorldTransformComponent*>(c);
    ctx.parentWorld = wtc->worldTransform();
    ctx.hasParent = true;
    ctx.opAccum *= wtc->childOpacity();
    if (c->is<TransformComponent>()) ctx.opAccum *= static_cast<TransformComponent*>(c)->renderOpacity();
  }
  for (size_t i = 0; i < kids.size(); i++) {
    walk(kids[i], path.empty() ? std::to_string(i) : path + "." + std::to_string(i), ctx);
  }
  ctx.parentWorld = savedWorld; ctx.hasParent = savedHas; ctx.opAccum = savedOp;
}

int main(int argc, char** argv)
{
  if (argc < 2) { fprintf(stderr, "usage: depdump <file.riv> [frames] [dt] [--check]\n"); return 2; }
  int frames = 5;
  float dt = 1.0f / 30.0f;
  bool check = false;
  int argi = 2;
  if (argi < argc && argv[argi][0] != '-') { frames = atoi(argv[argi++]); }
  if (argi < argc && argv[argi][0] != '-') { dt = (float)atof(argv[argi++]); }
  for (; argi < argc; argi++) if (std::strcmp(argv[argi], "--check") == 0) check = true;

  auto bytes = readFile(argv[1]);
  ImportResult result;
  oracle::RecordingFactory factory;
  auto file = File::import(bytes, &factory, &result, nullptr);
  if (result != ImportResult::success || !file) { fprintf(stderr, "import failed\n"); return 1; }

  Ctx ctx{ .check = check, .fails = 0, .opAccum = 1.0f, .hasParent = false };
  ctx.parentWorld = Mat2D();

  for (size_t ai = 0; ai < file->artboardCount(); ai++)
  {
    auto artboard = file->artboard(ai);
    if (!artboard) continue;
    printf("HOST %zu name=%s\n", ai, artboard->name().c_str());
    for (size_t ani = 0; ani < artboard->animationCount(); ani++)
      printf("ANIM %zu %zu %s\n", ai, ani, artboard->animationNameAt(ani).c_str());
    for (int f = 0; f <= frames; f++)
    {
      auto inst = artboard->instance();
      std::unique_ptr<StateMachineInstance> sm;
      if (inst->stateMachineCount() > 0)
      {
        sm = inst->stateMachineAt(0);
      }
      for (int s = 0; s < f; s++)
      {
        if (sm != nullptr)
        {
          sm->advanceAndApply(dt);
        }
        inst->advance(dt);
      }
      printf("FRAME %d\n", f);
      // SM state per layer — additive rive-cpp accessors (ab31250).
      // Visibility is opacity: renderOpacity/childOpacity on NODE lines
      // are the visibility signal; there is no separate runtime flag.
      if (sm != nullptr)
      {
        for (size_t li = 0; li < sm->layerCount(); li++)
        {
          printf("SMSTATE f=%d layer=%zu state=%s anim=%s\n", f, li,
                 sm->currentStateName(li).c_str(),
                 sm->currentLayerAnimationName(li).c_str());
        }
      }
      ctx.fails = 0;
      walk(static_cast<Component*>(inst.get()), "", ctx);
      if (check) printf("CHECK frame=%d fails=%d\n", f, ctx.fails);
    }
  }
  return 0;
}
