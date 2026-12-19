// oracle/bench — gated per-frame benchmark for rive-cpp.
//
// Axis (named precisely): File::import decode (one-time, reported
// separately) + per frame: Scene::advanceAndApply(dt) — the host's
// per-frame entry point, which runs the artboard's advance/update
// passes — then ArtboardInstance::draw() emitting the command stream
// into a Renderer. The factory is oracle::RecordingFactory, so every
// RenderPath/RenderPaint carries real recorded geometry (path-verb
// emission is command generation, not raster). No tessellation, no
// GPU: renderer callbacks are counted, not rasterized.
//
// usage: bench <file.riv> [verify|bench] [frames] [dt] [warmup] [variant]
//   verify — print per-frame command counts + content hash (the
//            discrimination proofs: state must change frame to frame)
//   bench  — warmup untimed frames, then `frames` timed frames;
//            reports per-frame advance/draw/total us + mean/median
//   frames — frame count (default 60)
//   dt     — seconds per advance (default 1/30, the 30fps workload)
//   warmup — untimed lead-in frames (default 10)
//   variant— renderer axis (default "count"):
//              count  — BenchRenderer: callbacks counted, geometry stats
//                       only (the original callback-only number)
//              mat    — MatRenderer: every emitted command stored as a
//                       flat MatOp record per frame (path verbs inline,
//                       paint on the terminal draw op) — the op-list a
//                       real backend's command buffer looks like, same
//                       shape as our OpRec stream
//              interp — InterpRenderer: mat + per-draw paint/shader/CTM
//                       state resolution with a persistent direct-mapped
//                       dedup cache (approximates backend state binding;
//                       no tessellation, no GPU upload)
//
// Artboard: the file's default artboard instance — the player entry —
// printed at startup so the Koru-side ab index cross-checks by name.
// Scene: ArtboardInstance::defaultScene() (default SM, else first SM,
// else first animation). View model: bound the way
// tests/bench/artboard_frame_bench.cpp does —
// createDefaultViewModelInstance + bindViewModelInstance on both the
// artboard and the scene. Set BENCH_NO_VM for fixtures whose browser
// and compiled player both leave the default view model unbound.

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <type_traits>
#include <vector>

#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/scene.hpp"
#include "record.hpp"

using namespace rive;
using clk = std::chrono::steady_clock;

static std::vector<uint8_t> readFile(const char* path)
{
  FILE* fp = fopen(path, "rb");
  if (!fp)
  {
    fprintf(stderr, "cannot open %s\n", path);
    exit(2);
  }
  fseek(fp, 0, SEEK_END);
  long n = ftell(fp);
  fseek(fp, 0, SEEK_SET);
  std::vector<uint8_t> bytes((size_t)n);
  if (fread(bytes.data(), 1, (size_t)n, fp) != (size_t)n)
  {
    fprintf(stderr, "short read %s\n", path);
    exit(2);
  }
  fclose(fp);
  return bytes;
}

// Counting renderer: every callback counted, geometry stats accumulated
// from the RecordingPath/RecordingPaint recs, and an FNV-1a hash over
// the command payload so verify mode can prove frame-to-frame change.
class BenchRenderer : public NoOpRenderer
{
public:
  // per-frame counters (reset by beginFrame)
  uint64_t saves = 0, restores = 0, transforms = 0;
  uint64_t drawPaths = 0, clipPaths = 0;
  uint64_t drawImages = 0, drawMeshCount = 0, drawMeshInstCount = 0;
  uint64_t modulates = 0, modulateColors = 0;
  uint64_t verbs = 0, points = 0;
  uint64_t hash = 1469598103934665603ull;

  void beginFrame() { *this = BenchRenderer(); }

  void hmix(uint64_t v)
  {
    hash ^= v;
    hash *= 1099511628211ull;
  }
  void hmixf(float f)
  {
    uint32_t u;
    memcpy(&u, &f, 4);
    hmix(u);
  }

  void save() override { saves++; hmix(0x5A1); }
  void restore() override { restores++; hmix(0x5A2); }
  void transform(const Mat2D& m) override
  {
    transforms++;
    for (int i = 0; i < 6; i++)
      hmixf(m[i]);
  }
  void modulateOpacity(float o) override { modulates++; hmixf(o); }
  void modulateColor(ColorInt c, bool replace) override
  {
    modulateColors++;
    hmix((uint64_t)c);
    hmix(replace ? 1 : 0);
  }
  void clipPath(RenderPath* path) override
  {
    clipPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    hmix(rp->rec.verbs.size());
    hmix(rp->rec.pts.size());
    if (!rp->rec.pts.empty())
    {
      hmixf(rp->rec.pts.front());
      hmixf(rp->rec.pts.back());
    }
  }
  void drawPath(RenderPath* path, RenderPaint* paint) override
  {
    drawPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    auto* pp = static_cast<oracle::RecordingPaint*>(paint);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    hmix(rp->rec.fillRule);
    hmix(pp->rec.style);
    hmix(pp->rec.color);
    hmixf(pp->rec.thickness);
    hmix(pp->rec.join);
    hmix(pp->rec.cap);
    hmix(pp->rec.blendMode);
    hmix(rp->rec.verbs.size());
    hmix(rp->rec.pts.size());
    if (!rp->rec.pts.empty())
    {
      hmixf(rp->rec.pts.front());
      hmixf(rp->rec.pts[rp->rec.pts.size() > 1 ? 1 : 0]);
      hmixf(rp->rec.pts[rp->rec.pts.size() - 2]);
      hmixf(rp->rec.pts.back());
    }
  }
  void drawImage(const RenderImage*, ImageSampler, BlendMode bm, float opacity) override
  {
    drawImages++;
    hmix((uint64_t)(uint32_t)bm);
    hmixf(opacity);
  }
  void drawImageMesh(
      const RenderImage*,
      ImageSampler,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      uint32_t,
      uint32_t,
      BlendMode,
      float) override
  {
    drawMeshCount++;
  }
  void drawImageMeshInstanced(
      const RenderImage*,
      ImageSampler,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      uint32_t,
      uint32_t,
      rcp<ImageMeshInstances>) override
  {
    drawMeshInstCount++;
  }

  // Emitted command items this frame: renderer callbacks + recorded path
  // verbs — the same unit our OpRec stream counts (ops=607/frame on
  // component_list_follow_path Main). For this fixture that is
  // saves+restores+transforms+drawPaths+clipPaths+mods+verbs ≈ 652.
  uint64_t frameOps() const
  {
    return saves + restores + transforms + drawPaths + clipPaths +
           drawImages + drawMeshCount + drawMeshInstCount + modulates +
           modulateColors + verbs;
  }
  void hashFrame() {} // hash is maintained inline already
};

// ---------------------------------------------------------------------------
// Materialized op-list renderer (variant "mat").
//
// Every command the runtime emits is stored as a flat MatOp record in a
// per-frame growable array — the same shape our OpRec stream has
// (rive/index.kz): path geometry as per-verb ops with inline coords,
// paint on the terminal draw op, transform/state ops carrying their
// payload. Kind numbers mirror OpRec where the concept exists; extras
// are documented. RecordingPath/RecordingPaint already hold the real
// recorded geometry/paint — this variant copies it into the op list
// (deep copy per frame: the runtime rewinds and reuses those objects).
//
// Path tessellation/flattening: NOT included — RecordingFactory stores
// curve verbs (move/line/quad/cubic/close), never flattened polygons,
// matching our OpRec stream which also carries cubics to the consumer.
// ---------------------------------------------------------------------------

enum MatKind : int32_t
{
  K_MOVE = 1,   // OpRec 1
  K_LINE = 2,   // OpRec 2
  K_QUAD = 3,   // OpRec 3 (rive conic approximates as quad — same fidelity
                // as RecordingRenderer, which also drops conic weight)
  K_CUBIC = 4,  // OpRec 4
  K_CLOSE = 5,  // OpRec 5
  K_MAT = 6,    // OpRec 6 pushmat slot — transform(); a..g carry Mat2D
  K_RESTORE = 7,// OpRec 7 popmat slot — restore() pops FULL renderer state
                // (mat + clip + opacity), broader than popmat
  K_DRAW = 8,   // OpRec 8 — drawPath terminal; paint fields + eo=fillRule
  K_CLIP = 9,   // OpRec 9 clippush — clipPath terminal (after verb ops)
  K_IMAGE = 11, // OpRec 11 — drawImage; style=blend, x1=opacity
  K_SAVE = 12,  // save() — no OpRec equivalent (our stream uses mat pairs)
  K_MODOP = 13, // modulateOpacity — x1=opacity
  K_MODCOL = 14,// modulateColor — color + eo=replace flag
  K_MESH = 15,  // drawImageMesh
  K_MESHINST = 16, // drawImageMeshInstanced
  K_OTHER = 17, // verb outside {move,line,quad,cubic,close} — slot=raw verb
};

// OpRec-shaped flat record (ours uses f64 coords; rive emits f32 —
// stored as f32, the precision the runtime actually produced).
struct MatOp
{
  int32_t kind;
  float x1, y1, x2, y2, x3, y3;
  int32_t style;
  uint32_t color;
  float thick;
  int32_t join, cap, eo;
  float a, b, c, d, e, g;
  int32_t blend;
  int32_t slot;
};

class MatRenderer : public NoOpRenderer
{
public:
  // The materialized command list — capacity retained across frames
  // (a real backend reuses its command buffer; clear() keeps capacity).
  std::vector<MatOp> ops;

  // Same counters as BenchRenderer so verify/bench reporting is uniform.
  uint64_t saves = 0, restores = 0, transforms = 0;
  uint64_t drawPaths = 0, clipPaths = 0;
  uint64_t drawImages = 0, drawMeshCount = 0, drawMeshInstCount = 0;
  uint64_t modulates = 0, modulateColors = 0;
  uint64_t verbs = 0, points = 0;

  virtual void beginFrame()
  {
    ops.clear();
    saves = restores = transforms = drawPaths = clipPaths = 0;
    drawImages = drawMeshCount = drawMeshInstCount = 0;
    modulates = modulateColors = verbs = points = 0;
  }

  uint64_t frameOps() const { return (uint64_t)ops.size(); }

  // Content hash over the stored op list — verify-mode only (kept out of
  // the timed path; bench hashes the last frame post-hoc).
  uint64_t hash = 1469598103934665603ull;
  void hashFrame()
  {
    hash = 1469598103934665603ull;
    auto hmix = [&](uint64_t v) { hash ^= v; hash *= 1099511628211ull; };
    auto hmixf = [&](float f) {
      uint32_t u;
      memcpy(&u, &f, 4);
      hmix(u);
    };
    for (const MatOp& o : ops)
    {
      hmix((uint64_t)(uint32_t)o.kind);
      hmixf(o.x1); hmixf(o.y1); hmixf(o.x2); hmixf(o.y2);
      hmixf(o.x3); hmixf(o.y3);
      hmix((uint64_t)(uint32_t)o.style);
      hmix((uint64_t)o.color);
      hmixf(o.thick);
      hmix((uint64_t)(uint32_t)o.join);
      hmix((uint64_t)(uint32_t)o.cap);
      hmix((uint64_t)(uint32_t)o.eo);
      hmixf(o.a); hmixf(o.b); hmixf(o.c); hmixf(o.d); hmixf(o.e); hmixf(o.g);
      hmix((uint64_t)(uint32_t)o.blend);
      hmix((uint64_t)(uint32_t)o.slot);
    }
  }

  void save() override
  {
    saves++;
    MatOp o{};
    o.kind = K_SAVE;
    ops.push_back(o);
  }
  void restore() override
  {
    restores++;
    MatOp o{};
    o.kind = K_RESTORE;
    ops.push_back(o);
  }
  void transform(const Mat2D& m) override
  {
    transforms++;
    MatOp o{};
    o.kind = K_MAT;
    o.a = m[0]; o.b = m[1]; o.c = m[2];
    o.d = m[3]; o.e = m[4]; o.g = m[5];
    ops.push_back(o);
  }
  void modulateOpacity(float opacity) override
  {
    modulates++;
    MatOp o{};
    o.kind = K_MODOP;
    o.x1 = opacity;
    ops.push_back(o);
  }
  void modulateColor(ColorInt c, bool replace) override
  {
    modulateColors++;
    MatOp o{};
    o.kind = K_MODCOL;
    o.color = (uint32_t)c;
    o.eo = replace ? 1 : 0;
    ops.push_back(o);
  }
  void clipPath(RenderPath* path) override
  {
    clipPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    emitPathOps(rp);
    MatOp o{};
    o.kind = K_CLIP;
    o.eo = rp->rec.fillRule;
    ops.push_back(o);
  }
  void drawPath(RenderPath* path, RenderPaint* paint) override
  {
    drawPaths++;
    auto* rp = static_cast<oracle::RecordingPath*>(path);
    auto* pp = static_cast<oracle::RecordingPaint*>(paint);
    verbs += rp->rec.verbs.size();
    points += rp->rec.pts.size() / 2;
    emitPathOps(rp);
    MatOp o{};
    o.kind = K_DRAW;
    o.style = pp->rec.style;
    o.color = pp->rec.color;
    o.thick = pp->rec.thickness;
    o.join = pp->rec.join;
    o.cap = pp->rec.cap;
    o.blend = pp->rec.blendMode;
    o.eo = rp->rec.fillRule;
    o.slot = pp->rec.hasShader ? 1 : 0;
    ops.push_back(o);
  }
  void drawImage(const RenderImage*, ImageSampler, BlendMode bm, float opacity) override
  {
    drawImages++;
    MatOp o{};
    o.kind = K_IMAGE;
    o.style = (int32_t)bm;
    o.x1 = opacity;
    ops.push_back(o);
  }
  void drawImageMesh(
      const RenderImage*,
      ImageSampler,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      uint32_t,
      uint32_t,
      BlendMode,
      float) override
  {
    drawMeshCount++;
    MatOp o{};
    o.kind = K_MESH;
    ops.push_back(o);
  }
  void drawImageMeshInstanced(
      const RenderImage*,
      ImageSampler,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      rcp<RenderBuffer>,
      uint32_t,
      uint32_t,
      rcp<ImageMeshInstances>) override
  {
    drawMeshInstCount++;
    MatOp o{};
    o.kind = K_MESHINST;
    ops.push_back(o);
  }

protected:
  // PathVerb (Skia numbering, per record.hpp): move=0 line=1 quad=2
  // conic=3 cubic=4 close=5. Points-per-verb is explicit — the runtime's
  // path_verb_to_point_count table asserts <6 and would read OOB on the
  // addPath marker (100) RecordingPath can emit.
  static int verbPointCount(int v)
  {
    switch (v)
    {
      case 0:
      case 1:
        return 1;
      case 2:
      case 3:
        return 2;
      case 4:
        return 3;
      default:
        return 0;
    }
  }
  static int verbKind(int v)
  {
    switch (v)
    {
      case 0: return K_MOVE;
      case 1: return K_LINE;
      case 2:
      case 3: return K_QUAD;
      case 4: return K_CUBIC;
      case 5: return K_CLOSE;
      default: return K_OTHER;
    }
  }

  // Expand a recorded path into per-verb ops — coords inline, same layout
  // as OpRec (cubic carries 3 points in x1..y3).
  void emitPathOps(const oracle::RecordingPath* rp)
  {
    size_t p = 0;
    const size_t np = rp->rec.pts.size();
    for (int v : rp->rec.verbs)
    {
      MatOp o{};
      o.kind = verbKind(v);
      o.slot = (o.kind == K_OTHER) ? v : -1;
      int npts = verbPointCount(v);
      for (int i = 0; i < npts && p + 1 < np; i++)
      {
        float x = rp->rec.pts[p];
        float y = rp->rec.pts[p + 1];
        p += 2;
        if (i == 0) { o.x1 = x; o.y1 = y; }
        else if (i == 1) { o.x2 = x; o.y2 = y; }
        else { o.x3 = x; o.y3 = y; }
      }
      ops.push_back(o);
    }
  }
};

// ---------------------------------------------------------------------------
// Interpreting renderer (variant "interp").
//
// mat + the per-draw state resolution a real backend performs before it
// can bind a draw: maintain the renderer-state stack (CTM, modulated
// opacity/color — RiveRenderer's m_renderStateStack shape), fold paint +
// shader transform + CTM + modulation into a 64-bit state key, and probe a
// persistent direct-mapped dedup cache (what a backend's pipeline-state
// cache does — repeated states hit, new states "bind"). Device-space
// stroke width is resolved for stroke draws (what stroke expansion or a
// GPU stroke needs). Axis name: "mat + paint/shader/CTM state-key
// resolution + direct-mapped dedup per drawPath (CPU only; no
// tessellation, no GPU upload, no raster)".
// ---------------------------------------------------------------------------

class InterpRenderer : public MatRenderer
{
public:
  struct RenderState
  {
    Mat2D m;
    float opacity;
    uint32_t modColor;
    bool hasModColor;
  };

  RenderState stack[64];
  int depth = 0;

  // Direct-mapped state dedup — persists across frames like a backend's
  // pipeline cache; 0 = empty slot.
  static constexpr size_t CACHE_SIZE = 4096;
  std::vector<uint64_t> cache;
  uint64_t stateBinds = 0, stateHits = 0, devStrokes = 0;

  InterpRenderer() { cache.assign(CACHE_SIZE, 0); }

  void beginFrame() override
  {
    MatRenderer::beginFrame();
    depth = 0;
    stack[0] = RenderState{Mat2D(), 1.0f, 0, false};
    stateBinds = stateHits = devStrokes = 0;
  }

  void save() override
  {
    if (depth < 63)
    {
      stack[depth + 1] = stack[depth];
      depth++;
    }
    MatRenderer::save();
  }
  void restore() override
  {
    if (depth > 0)
    {
      depth--;
    }
    MatRenderer::restore();
  }
  void transform(const Mat2D& m) override
  {
    stack[depth].m = stack[depth].m * m;
    MatRenderer::transform(m);
  }
  void modulateOpacity(float o) override
  {
    stack[depth].opacity *= o;
    MatRenderer::modulateOpacity(o);
  }
  void modulateColor(ColorInt c, bool replace) override
  {
    if (replace)
    {
      stack[depth].modColor = (uint32_t)c;
      stack[depth].hasModColor = true;
    }
    else if (stack[depth].hasModColor)
    {
      // multiply-modulate approximation (backend folds into paint state)
      uint32_t a = (stack[depth].modColor >> 24) & 0xFF;
      uint32_t b = (uint32_t)c >> 24;
      stack[depth].modColor =
          ((((a * b) / 255) << 24) | (stack[depth].modColor & 0x00FFFFFF));
    }
    else
    {
      stack[depth].modColor = (uint32_t)c;
      stack[depth].hasModColor = true;
    }
    MatRenderer::modulateColor(c, replace);
  }

  void drawPath(RenderPath* path, RenderPaint* paint) override
  {
    MatRenderer::drawPath(path, paint);
    resolveDraw(static_cast<oracle::RecordingPaint*>(paint));
  }

  static uint64_t mix64(uint64_t h, uint64_t v)
  {
    h ^= v + 0x9E3779B97F4A7C15ull + (h << 6) + (h >> 2);
    return h;
  }
  static uint64_t mixf(uint64_t h, float f)
  {
    uint32_t u;
    memcpy(&u, &f, 4);
    return mix64(h, u);
  }

  void resolveDraw(const oracle::RecordingPaint* pp)
  {
    const RenderState& s = stack[depth];
    // Device-space stroke width: |det|^0.5 scale — what stroke expansion
    // or a GPU stroke path needs before it can emit geometry.
    float devThick = pp->rec.thickness;
    if (pp->rec.style == 0) // RenderPaintStyle::stroke
    {
      float det = s.m[0] * s.m[3] - s.m[1] * s.m[2];
      devThick *= sqrtf(fabsf(det));
      devStrokes++;
    }
    // Effective paint color under state modulation (alpha multiply).
    uint32_t effColor = pp->rec.color;
    if (s.hasModColor || s.opacity != 1.0f)
    {
      uint32_t a = (effColor >> 24) & 0xFF;
      uint32_t ma = s.hasModColor ? ((s.modColor >> 24) & 0xFF) : 255;
      uint32_t oa = (uint32_t)(s.opacity * 255.0f);
      uint32_t na = (a * ma * oa) / (255 * 255);
      effColor = (effColor & 0x00FFFFFF) | (na << 24);
    }
    // State key: resolved paint + shader presence/transform + CTM +
    // effective color — the tuple a backend's pipeline cache keys on.
    uint64_t key = 0xCBF29CE484222325ull;
    key = mix64(key, (uint64_t)(uint32_t)pp->rec.style);
    key = mix64(key, effColor);
    key = mixf(key, devThick);
    key = mix64(key, (uint64_t)(uint32_t)pp->rec.join);
    key = mix64(key, (uint64_t)(uint32_t)pp->rec.cap);
    key = mix64(key, (uint64_t)(uint32_t)pp->rec.blendMode);
    key = mix64(key, pp->rec.hasShader ? 1 : 0);
    for (int i = 0; i < 6; i++)
    {
      key = mixf(key, pp->rec.m[i]); // shaderTransform
    }
    for (int i = 0; i < 6; i++)
    {
      key = mixf(key, s.m[i]); // CTM
    }
    key |= 1; // slot 0 is the empty marker
    size_t slot = (size_t)(key & (CACHE_SIZE - 1));
    if (cache[slot] == key)
    {
      stateHits++;
    }
    else
    {
      cache[slot] = key;
      stateBinds++;
    }
  }
};

int main(int argc, char** argv)
{
  if (argc < 2)
  {
    fprintf(stderr, "usage: bench <file.riv> [verify|bench] [frames] [dt] [warmup] [variant]\n");
    return 2;
  }
  const char* mode = argc > 2 ? argv[2] : "bench";
  int frames = argc > 3 ? atoi(argv[3]) : 60;
  float dt = argc > 4 ? (float)atof(argv[4]) : (1.0f / 30.0f);
  int warmup = argc > 5 ? atoi(argv[5]) : 10;
  const char* variant = argc > 6 ? argv[6] : "count";
  bool verify = strcmp(mode, "verify") == 0;
  if (!verify && strcmp(mode, "bench") != 0)
  {
    fprintf(stderr, "unknown mode %s\n", mode);
    return 2;
  }
  if (strcmp(variant, "count") != 0 && strcmp(variant, "mat") != 0 &&
      strcmp(variant, "interp") != 0)
  {
    fprintf(stderr, "unknown variant %s (count|mat|interp)\n", variant);
    return 2;
  }

  oracle::RecordingFactory factory;
  auto bytes = readFile(argv[1]);

  auto tImport0 = clk::now();
  ImportResult result;
  auto file = File::import(bytes, &factory, &result, nullptr);
  auto tImport1 = clk::now();
  if (result != ImportResult::success || !file)
  {
    fprintf(stderr, "import failed result=%d\n", (int)result);
    return 1;
  }
  double importMs =
      std::chrono::duration<double, std::milli>(tImport1 - tImport0).count();

  // Player entry: the default artboard instance.
  auto inst = file->artboardDefault();
  if (inst == nullptr && file->artboardCount() > 0)
  {
    inst = file->artboardAt(0);
  }
  if (inst == nullptr)
  {
    fprintf(stderr, "no artboard\n");
    return 1;
  }
  printf("artboard name=%s w=%.1f h=%.1f artboards=%zu\n",
         inst->name().c_str(),
         inst->width(),
         inst->height(),
         file->artboardCount());

  // Scene: defaultScene() picks default SM, else first SM, else first
  // animation — the player precedence.
  auto scene = inst->defaultScene();
  printf("scene=%s stateMachines=%zu animations=%zu\n",
         scene != nullptr ? scene->name().c_str() : "(none)",
         inst->stateMachineCount(),
         inst->animationCount());

  // Player-style VM binding (artboard_frame_bench.cpp instantiate()).
  auto vm = getenv("BENCH_NO_VM") ? nullptr :
      file->createDefaultViewModelInstance(inst.get());
  if (vm != nullptr)
  {
    inst->bindViewModelInstance(vm);
    if (scene != nullptr)
    {
      scene->bindViewModelInstance(vm);
    }
    printf("viewmodel bound=%d\n", vm->viewModel() != nullptr ? 1 : 0);
  }
  else
  {
    printf("viewmodel bound=none\n");
  }

  // Renderer dispatch — all three variants expose the same counter
  // fields + frameOps()/hashFrame() so the verify/bench reporting below
  // is uniform across axes.
  auto runWith = [&](auto& renderer) -> int {
    auto doFrame = [&](bool timeIt, double* advNs, double* drawNs) {
      renderer.beginFrame();
      auto a0 = clk::now();
      bool keepGoing = false;
      if (scene != nullptr)
      {
        keepGoing = scene->advanceAndApply(dt);
      }
      else
      {
        keepGoing = inst->advance(dt);
      }
      (void)keepGoing;
      auto a1 = clk::now();
      inst->draw(&renderer);
      auto a2 = clk::now();
      if (timeIt)
      {
        *advNs = std::chrono::duration<double, std::nano>(a1 - a0).count();
        *drawNs = std::chrono::duration<double, std::nano>(a2 - a1).count();
      }
    };

    if (verify)
    {
      for (int f = 0; f < frames; f++)
      {
        double an = 0, dn = 0;
        doFrame(false, &an, &dn);
        renderer.hashFrame(); // op-content hash for mat/interp; no-op for count
        printf(
            "f%02d ops=%llu save=%llu restore=%llu xform=%llu draw=%llu clip=%llu img=%llu mesh=%llu meshInst=%llu mod=%llu modc=%llu verbs=%llu pts=%llu hash=%016llx\n",
            f,
            (unsigned long long)renderer.frameOps(),
            (unsigned long long)renderer.saves,
            (unsigned long long)renderer.restores,
            (unsigned long long)renderer.transforms,
            (unsigned long long)renderer.drawPaths,
            (unsigned long long)renderer.clipPaths,
            (unsigned long long)renderer.drawImages,
            (unsigned long long)renderer.drawMeshCount,
            (unsigned long long)renderer.drawMeshInstCount,
            (unsigned long long)renderer.modulates,
            (unsigned long long)renderer.modulateColors,
            (unsigned long long)renderer.verbs,
            (unsigned long long)renderer.points,
            (unsigned long long)renderer.hash);
      }
      printf("import_ms=%.3f\n", importMs);
      return 0;
    }

    // bench: warmup untimed, then timed frames.
    for (int i = 0; i < warmup; i++)
    {
      double an = 0, dn = 0;
      doFrame(false, &an, &dn);
    }

    std::vector<double> advNs, drawNs, totNs;
    advNs.reserve(frames);
    drawNs.reserve(frames);
    totNs.reserve(frames);
    uint64_t lastHash = 0;
    for (int f = 0; f < frames; f++)
    {
      double an = 0, dn = 0;
      auto t0 = clk::now();
      doFrame(true, &an, &dn);
      auto t1 = clk::now();
      renderer.hashFrame(); // outside all timers — verify artifact only
      double tot = std::chrono::duration<double, std::nano>(t1 - t0).count();
      advNs.push_back(an);
      drawNs.push_back(dn);
      totNs.push_back(tot);
      lastHash = renderer.hash;
      if (getenv("BENCH_VERBOSE"))
      {
        printf(
            "f%02d adv=%.3fus draw=%.3fus tot=%.3fus ops=%llu drawPaths=%llu verbs=%llu pts=%llu hash=%016llx\n",
            f,
            an / 1000.0,
            dn / 1000.0,
            tot / 1000.0,
            (unsigned long long)renderer.frameOps(),
            (unsigned long long)renderer.drawPaths,
            (unsigned long long)renderer.verbs,
            (unsigned long long)renderer.points,
            (unsigned long long)renderer.hash);
      }
    }

    auto stats = [](std::vector<double>& v) {
      std::vector<double> s = v;
      std::sort(s.begin(), s.end());
      double sum = 0;
      for (double x : s)
        sum += x;
      double mean = sum / s.size();
      double median = s[s.size() / 2];
      double p95 = s[(size_t)(s.size() * 0.95)];
      printf(
          "n=%zu mean=%.3fus median=%.3fus p95=%.3fus min=%.3fus max=%.3fus\n",
          s.size(),
          mean / 1000.0,
          median / 1000.0,
          p95 / 1000.0,
          s.front() / 1000.0,
          s.back() / 1000.0);
    };

    printf("variant=%s axis=advanceAndApply+draw (cmd-gen; no raster) dt=%.5f warmup=%d\n",
           variant,
           dt,
           warmup);
    printf("advance:  ");
    stats(advNs);
    printf("draw:     ");
    stats(drawNs);
    printf("total:    ");
    stats(totNs);
    printf("last_frame hash=%016llx ops=%llu drawPaths=%llu verbs=%llu pts=%llu\n",
           (unsigned long long)lastHash,
           (unsigned long long)renderer.frameOps(),
           (unsigned long long)renderer.drawPaths,
           (unsigned long long)renderer.verbs,
           (unsigned long long)renderer.points);
    if constexpr (std::is_same<std::decay_t<decltype(renderer)>, InterpRenderer>::value)
    {
      auto& ir = static_cast<InterpRenderer&>(renderer);
      printf("interp: binds=%llu hits=%llu devStrokes=%llu cacheSize=%zu\n",
             (unsigned long long)ir.stateBinds,
             (unsigned long long)ir.stateHits,
             (unsigned long long)ir.devStrokes,
             ir.cache.size());
    }
    printf("import_ms=%.3f\n", importMs);
    return 0;
  };

  if (strcmp(variant, "mat") == 0)
  {
    MatRenderer renderer;
    return runWith(renderer);
  }
  if (strcmp(variant, "interp") == 0)
  {
    InterpRenderer renderer;
    return runWith(renderer);
  }
  BenchRenderer renderer;
  return runWith(renderer);
}
