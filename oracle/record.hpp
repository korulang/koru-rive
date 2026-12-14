// oracle — recording Rive renderer.
//
// A Factory+Renderer pair that captures the exact command stream rive-native
// emits for a .riv file: every save/restore/transform, every path verb and
// point, every paint parameter, every clip and image draw. The output is the
// golden contract a Koru-side player must reproduce.
//
// Design: we do NOT read values back through getters (RenderPaint is
// write-only from the runtime's side). Instead the factory hands out OUR
// RenderPath/RenderPaint implementations which record their own
// configuration as the runtime sets it. The renderer then dumps the
// recorded state at each drawPath/clipPath.

#pragma once

#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>

#include "rive/command_path.hpp"
#include "rive/factory.hpp"
#include "rive/math/raw_path.hpp"
#include "rive/renderer.hpp"
#include "utils/no_op_factory.hpp"
#include "utils/no_op_renderer.hpp"

namespace oracle
{

struct PathRec
{
  // verb ints + flattened point list, in emission order.
  // PathVerb values are printed numerically; decode table lives in dump.cpp.
  std::vector<int> verbs;
  std::vector<float> pts; // x,y pairs
  int fillRule = 0;
};

struct PaintRec
{
  int style = -1; // 0=stroke 1=fill (RenderPaintStyle), -1 unset
  uint32_t color = 0;
  float thickness = 0;
  int join = -1;
  int cap = -1;
  int blendMode = -1;
  bool hasShader = false;
  std::string shaderKind; // lite-rtti type name when available
  float m[6] = {1, 0, 0, 1, 0, 0}; // shaderTransform
  bool strokePositionSet = false;
  int strokePosition = -1;
  float feather = -1;
  float additiveness = -1;
};

class RecordingPath : public rive::RenderPath
{
public:
  PathRec rec;

  void rewind() override { rec.verbs.clear(); rec.pts.clear(); }
  void fillRule(rive::FillRule value) override { rec.fillRule = (int)value; }

  // PathVerb values match Skia: move=0 line=1 quad=2 cubic=4 close=5.
  void moveTo(float x, float y) override
  {
    rec.verbs.push_back(0);
    rec.pts.push_back(x);
    rec.pts.push_back(y);
  }
  void lineTo(float x, float y) override
  {
    rec.verbs.push_back(1);
    rec.pts.push_back(x);
    rec.pts.push_back(y);
  }
  void cubicTo(float ox, float oy, float ix, float iy, float x, float y) override
  {
    rec.verbs.push_back(4); // PathVerb::cubic
    rec.pts.push_back(ox);
    rec.pts.push_back(oy);
    rec.pts.push_back(ix);
    rec.pts.push_back(iy);
    rec.pts.push_back(x);
    rec.pts.push_back(y);
  }
  void close() override { rec.verbs.push_back(5); } // PathVerb::close

  void addPath(rive::CommandPath* path, const rive::Mat2D& transform) override
  {
    // Nested path merge — record as a marker; geometry flattening is a v2 concern.
    rec.verbs.push_back(100);
    auto* rp = path ? path->renderPath() : nullptr;
    // All RenderPaths come from RecordingFactory — static_cast is sound here
    // (the runtime is built without RTTI; dynamic_cast/typeid are unavailable).
    auto* ours = static_cast<RecordingPath*>(rp);
    if (ours)
    {
      for (size_t i = 0; i < ours->rec.verbs.size(); i++)
      {
        rec.verbs.push_back(ours->rec.verbs[i]);
      }
      for (float f : ours->rec.pts)
      {
        rec.pts.push_back(f);
      }
    }
  }

  rive::RenderPath* renderPath() override { return this; }
  const rive::RenderPath* renderPath() const override { return this; }

  void addRenderPath(const rive::RenderPath* path, const rive::Mat2D&) override
  {
    addPath(const_cast<rive::RenderPath*>(path), rive::Mat2D());
  }
  void addRenderPathBackwards(const rive::RenderPath*, const rive::Mat2D&) override {}
  void addRawPath(const rive::RawPath& raw) override
  {
    // RawPath exposes verbs()+points() spans — copy straight through.
    rewind();
    auto verbs = raw.verbs();
    auto points = raw.points();
    for (auto v : verbs)
    {
      rec.verbs.push_back((int)v);
    }
    // RawPath::points stores Vec2D pairs. Historical dumps treated the
    // count as a float count and omitted the last pair. Preserve archived
    // comparisons unless the caller requests a complete recording.
    const bool full = std::getenv("RIVE_RECORD_FULL_POINTS") != nullptr;
    const size_t count = points.size() - (!full && points.size() > 0 ? 1 : 0);
    for (size_t i = 0; i < count; ++i)
    {
      rec.pts.push_back(points[i].x);
      rec.pts.push_back(points[i].y);
    }
  }
};

class RecordingPaint : public rive::RenderPaint
{
public:
  PaintRec rec;

  void style(rive::RenderPaintStyle value) override { rec.style = (int)value; }
  void color(rive::ColorInt value) override { rec.color = (uint32_t)value; }
  void thickness(float value) override { rec.thickness = value; }
  void join(rive::StrokeJoin value) override { rec.join = (int)value; }
  void cap(rive::StrokeCap value) override { rec.cap = (int)value; }
  void blendMode(rive::BlendMode value) override { rec.blendMode = (int)value; }
  void shader(rive::rcp<rive::RenderShader> s) override
  {
    rec.hasShader = (s.get() != nullptr);
    rec.shaderKind = rec.hasShader ? "shader" : "";
  }
  void shaderTransform(const rive::Mat2D& t) override
  {
    for (int i = 0; i < 6; i++)
    {
      rec.m[i] = t[i];
    }
  }
  void invalidateStroke() override {}
  void strokePosition(rive::StrokePosition value) override
  {
    rec.strokePositionSet = true;
    rec.strokePosition = (int)value;
  }
  void feather(float value) override { rec.feather = value; }
  void additiveness(float value) override { rec.additiveness = value; }
};

// Storing RenderBuffer: NoOpFactory::makeRenderBuffer returns nullptr, which
// leaves Mesh::draw's vertex/index buffers empty — the golden stream is blind
// to mesh geometry. This buffer keeps the bytes so drawImageMesh can record
// real vertex positions and triangle indices.
class HeapRenderBuffer : public rive::RenderBuffer
{
public:
  HeapRenderBuffer(rive::RenderBufferType t, rive::RenderBufferFlags f, size_t n)
      : rive::RenderBuffer(t, f, n), data(new uint8_t[n]())
  {
  }
  ~HeapRenderBuffer() override { delete[] data; }

protected:
  void* onMap() override { return data; }
  void onUnmap() override {}

public:
  // Read path that bypasses RenderBuffer::map(): mesh buffers are created with
  // mappedOnceAtInitialization and map() asserts on a second call. The bytes
  // persist after unmap(), so the stored array is always current.
  const uint8_t* bytes() const { return data; }

private:
  uint8_t* data;
};

// Non-null image stub: NoOpFactory::decodeImage returns nullptr, which culls
// every image-dependent draw (sprites AND image-filled meshes) before it can
// reach the renderer. Width/height stay 0 — geometry recording does not need
// texel data, only a live RenderImage for the draw call to survive.
class StubRenderImage : public rive::RenderImage
{
};

class RecordingFactory : public rive::NoOpFactory
{
public:
  rive::rcp<rive::RenderImage> decodeImage(rive::Span<const uint8_t>) override
  {
    return rive::rcp<StubRenderImage>(new StubRenderImage());
  }
  rive::rcp<rive::RenderBuffer> makeRenderBuffer(
      rive::RenderBufferType type,
      rive::RenderBufferFlags flags,
      size_t sizeInBytes) override
  {
    return rive::rcp<HeapRenderBuffer>(new HeapRenderBuffer(type, flags, sizeInBytes));
  }
  rive::rcp<rive::RenderPath> makeRenderPath(rive::RawPath& raw, rive::FillRule rule) override
  {
    auto p = rive::rcp<RecordingPath>(new RecordingPath());
    p->fillRule(rule);
    p->addRawPath(raw);
    return p;
  }
  rive::rcp<rive::RenderPath> makeEmptyRenderPath() override
  {
    return rive::rcp<RecordingPath>(new RecordingPath());
  }
  rive::rcp<rive::RenderPaint> makeRenderPaint() override
  {
    return rive::rcp<RecordingPaint>(new RecordingPaint());
  }
};

class RecordingRenderer : public rive::NoOpRenderer
{
public:
  std::string out;
  int depth = 0;

  void line(const std::string& s)
  {
    out += std::string(depth * 2, ' ');
    out += s;
    out += '\n';
  }

  void save() override
  {
    line("save");
    depth++;
  }
  void restore() override
  {
    depth--;
    line("restore");
  }
  void transform(const rive::Mat2D& m) override
  {
    char buf[160];
    snprintf(
        buf,
        sizeof(buf),
        "transform %.4f %.4f %.4f %.4f %.4f %.4f",
        m[0],
        m[1],
        m[2],
        m[3],
        m[4],
        m[5]);
    line(buf);
  }
  void clipPath(rive::RenderPath* path) override
  {
    auto* rp = static_cast<RecordingPath*>(path);
    char buf[64];
    snprintf(buf, sizeof(buf), "clipPath verbs=%zu pts=%zu", rp->rec.verbs.size(), rp->rec.pts.size() / 2);
    line(buf);
    // geometry on following indented lines (same convention as drawPath) —
    // clip-source identification needs the actual clip outline.
    size_t p = 0;
    for (int v : rp->rec.verbs)
    {
      int np = (int)rive::path_verb_to_point_count((rive::PathVerb)v);
      std::string s = "V " + std::to_string(v);
      for (int i = 0; i < np && p + 1 < rp->rec.pts.size(); i++)
      {
        char nb[64];
        snprintf(nb, sizeof(nb), " %.4f %.4f", rp->rec.pts[p], rp->rec.pts[p + 1]);
        s += nb;
        p += 2;
      }
      line(s);
    }
  }
  void drawPath(rive::RenderPath* path, rive::RenderPaint* paint) override
  {
    auto* rp = static_cast<RecordingPath*>(path);
    auto* pp = static_cast<RecordingPaint*>(paint);
    char buf[320];
    // d=<RenderPath*> is a stable per-drawable token: each Shape owns a
    // distinct RenderPath allocated in creation(≈file) order, so the pointer
    // disambiguates drawables that are identical by (CTM,colour,style) — the
    // draw-order permutation needs exactly this identity in the stream.
    snprintf(
        buf,
        sizeof(buf),
        "drawPath d=%p style=%d color=%08x thick=%.3f join=%d cap=%d blend=%d shader=%d(%s) fillRule=%d verbs=%zu pts=%zu",
        (const void*)path,
        pp->rec.style,
        pp->rec.color,
        pp->rec.thickness,
        pp->rec.join,
        pp->rec.cap,
        pp->rec.blendMode,
        (int)pp->rec.hasShader,
        pp->rec.shaderKind.c_str(),
        rp->rec.fillRule,
        rp->rec.verbs.size(),
        rp->rec.pts.size() / 2);
    line(buf);
    // geometry on following indented lines: V <verb> x y [x y x y]
    size_t p = 0;
    for (int v : rp->rec.verbs)
    {
      // floats per verb via the runtime's own table — hardcoding missed
      // verbs outside {0,1,2,4,5} (conic etc.) and desynced the stream
      int np = (int)rive::path_verb_to_point_count((rive::PathVerb)v);
      std::string s = "V " + std::to_string(v);
      for (int i = 0; i < np && p + 1 < rp->rec.pts.size(); i++)
      {
        char nb[64];
        snprintf(nb, sizeof(nb), " %.4f %.4f", rp->rec.pts[p], rp->rec.pts[p + 1]);
        s += nb;
        p += 2;
      }
      line(s);
    }
  }
  void drawImage(const rive::RenderImage* img, rive::ImageSampler, rive::BlendMode bm, float opacity) override
  {
    char buf[160];
    snprintf(
        buf,
        sizeof(buf),
        "drawImage img=%p %dx%d blend=%d opacity=%.3f",
        (const void*)img,
        img ? img->width() : 0,
        img ? img->height() : 0,
        (int)bm,
        opacity);
    line(buf);
  }
  // Mesh::draw routes here (never drawPath): skinned verts arrive in world
  // space, unskinned in bind pose under the preceding transform() op.
  void drawImageMesh(
      const rive::RenderImage* img,
      rive::ImageSampler,
      rive::rcp<rive::RenderBuffer> vertices_f32,
      rive::rcp<rive::RenderBuffer> uvCoords_f32,
      rive::rcp<rive::RenderBuffer> indices_u16,
      uint32_t vertexCount,
      uint32_t indexCount,
      rive::BlendMode bm,
      float opacity) override
  {
    char buf[224];
    snprintf(
        buf,
        sizeof(buf),
        "drawImageMesh img=%p verts=%u idx=%u blend=%d opacity=%.3f uvbuf=%p",
        (const void*)img,
        vertexCount,
        indexCount,
        (int)bm,
        opacity,
        (const void*)uvCoords_f32.get());
    line(buf);
    const HeapRenderBuffer* vb = static_cast<const HeapRenderBuffer*>(vertices_f32.get());
    if (vb != nullptr)
    {
      const float* v = reinterpret_cast<const float*>(vb->bytes());
      for (uint32_t i = 0; i < vertexCount; i++)
      {
        char nb[96];
        snprintf(nb, sizeof(nb), "MV %.4f %.4f", v[i * 2], v[i * 2 + 1]);
        line(nb);
      }
    }
    const HeapRenderBuffer* ub = static_cast<const HeapRenderBuffer*>(uvCoords_f32.get());
    if (ub != nullptr)
    {
      const float* u = reinterpret_cast<const float*>(ub->bytes());
      for (uint32_t i = 0; i < vertexCount; i++)
      {
        char nb[96];
        snprintf(nb, sizeof(nb), "UV %.6f %.6f", u[i * 2], u[i * 2 + 1]);
        line(nb);
      }
    }
    const HeapRenderBuffer* ib = static_cast<const HeapRenderBuffer*>(indices_u16.get());
    if (ib != nullptr)
    {
      const uint16_t* ix = reinterpret_cast<const uint16_t*>(ib->bytes());
      std::string s = "MI";
      for (uint32_t i = 0; i < indexCount; i++)
      {
        char nb[16];
        snprintf(nb, sizeof(nb), " %u", (unsigned)ix[i]);
        s += nb;
      }
      line(s);
    }
  }
  void modulateOpacity(float o) override
  {
    char buf[64];
    snprintf(buf, sizeof(buf), "modulateOpacity %.4f", o);
    line(buf);
  }
};

} // namespace oracle
