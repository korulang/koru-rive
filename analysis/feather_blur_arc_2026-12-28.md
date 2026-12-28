# Analytic feather/blur investigation — echo gap attribution

Commission: t18h follow-on analysis (read-only, priced-before-implemented).
Measured on koru-rive @ bbda84e (arc tip, MSAA1+tile default) via
SPIKE3_TESS_STATS + SPIKE3_TESS_TIME on cached perf exes; cpp side read
from rive-cpp/renderer/src @ ab31250.

## Correction to prior claim

Earlier receipt said echo runs "separable multi-pass blur". WRONG.
TESSBLUR over 60 frames: n=204 ops, modes={0,0,0,0,0,204,0,0} — all mode 5
(radius-0 static-inset single passes, fullscreen each:
st_blur_area = FB_W*FB_H*204 exactly). Modes 0/1 (real separable gaussian
H+V) = ZERO. drawOuterFeather leaf time = 0. Echo's ~106 featherPushInner
calls/frame are hard inner feathers (strength<=0) on the fused/tile-channel
path. The glow is gradient fills + layered hard-edge geometry.

## (1) cpp analytic feather — how it works

renderer/src/shaders/draw_path_common.glsl:

- eval_feathered_fill: per-fragment analytic coverage⊗gaussian. Straight
  edges = one lookup into a precomputed gaussian-integral LUT
  (FEATHER(x), common.glsl:38) — the exact integral of the normal
  distribution, mathematically the same result as a true gaussian-blurred
  edge. Corners = 4-sample quadrature exploiting separability; vertex
  stage computes corner topology (spoke normal, theta, y0, cotTheta) and
  cubic joins are pre-chopped at uniform rotation
  (chop_cubic_at_uniform_rotation).
- eval_feathered_stroke: 1 − feather(1−leftCov) − feather(1−rightCov).
- Sigma = feather radius → stddev; effective radii >~16px render into a
  downsampled atlas then upscale ("gaussian→linear→gaussian",
  draw.cpp find_atlas_feather_scale_factor).

Fidelity vs koru multi-pass blur: same visual effect (gaussian-blurred
coverage composite); cpp is exact-integral on edges, 4-tap at corners,
atlas-approx at large radius. Oracle would not catch the difference at
normal radii. Port cost is NOT a shader swap — it needs coverage-value
varyings, corner classification/topology in the vertex stage, join
chopping, and the atlas path: a different rasterization contract.

## (2) Echo anatomy (per frame, 60-frame TESS window)

- featherPushInner: 6372 calls / 60 = ~106/f (mostly radius-0 fused paths)
- blurTexture ops: 204/60 = ~3.4/f, ALL mode-5 fullscreen single passes
- clipPushImpl: 10856/60 = ~181/f
- drawSolidPath: 12508/60 = ~208/f
- command-buffer submits: 1068/60 = ~18/f; renderPass ~11/f
- TESSBREAK (ns totals /60): prep 167us, flatten ~77us, earclip ~15us,
  fillverts ~1.6us, stroke impl+emit ~46us → tessellation ~140us/f = 3.7%
- TESSPH top CPU encode (us/f): drawSolidPath 890, featherPushInner 745,
  clipPushImpl 472, drawStrokePath 157, drawStrokeGradientPath 91,
  path verbs ~160 → ~2.7ms CPU of 3.83ms raster frame
- GPU: drain ~5.1ms/f wall-equivalent, gpu_busy ~17ms/f summed device
  time (overlapping encoders — directional only)

## (3) Priced options

(a) ANALYTIC-FEATHER PORT — ~0% echo-gap recovery: no soft feathers
    execute on echo OR path_effect_feathers (also zero blur ops). Pays only
    on real gaussian-feather content, barely exercised by the suite.
    Cost HIGH. Verdict: mis-targeted.

(b) PASS-STRUCTURE OPTIMIZATION — the real cost is pass/encoder churn:
    ~18 submits + ~11 render passes + mask rasterize/bake per frame.
    b1. Scissor mode-4/5 passes to parent bounds: they run fullscreen
        (905K px each, 3.4/f). blurScissorRect computes pb; mode 2 uses
        it, modes 4/5 bail to fullscreen for "special saturation
        semantics". IF saturation writes are provably contained in parent
        coverage, scissoring cuts ~3M px/f. Needs correctness proof —
        flagged not assumed. Est ~5-10% gap.
    b2. Submit/mask-pass batching: 18 submits/f vs cpp ~1-2; each mask op
        can force its own command buffer (Discovery.submitMask). Est
        ~10-20% gap. Needs ordering/dependency audit.
    b3. clipPushImpl/featherPushInner channel residency: 287 clip/feather
        calls/f of bookkeeping; extend tile-channel residency to more
        depths, remove materialize passes. Est ~5-15%. MED-HIGH cost.
    Combined realistic recovery if pass overhead halves: ~0.4-0.6ms of
    1.88ms gap (20-35%).

(c) SKIP/QUALITY TRADEOFFS — ~0 on echo (no real blurs). For future
    soft-feather content: cpp's atlas trick (downsample >16px) is the
    proven shape. Park.

## Decision table

| option | echo-gap recovery | impl cost | fidelity risk | verdict |
|---|---|---|---|---|
| (a) analytic feather port | ~0% | HIGH | low | wrong target |
| (b1) mode-4/5 scissor-to-parent | ~5-10% | LOW-MED | med (proof needed) | cheap first probe |
| (b2) submit/mask-pass batching | ~10-20% | MED | low | main event |
| (b3) clip channel residency | ~5-15% | MED-HIGH | med | second phase |
| (c) blur quality tradeoffs | ~0% | LOW | oracle-visible | park |

Recommendation: arc (b) — pass/submit structure + mode-4/5 scissoring,
NOT blur math. The blur kernel is already trivial on echo (R=0, one tap).
The 2x gap is ~18 command-buffer submits and ~11 render passes per frame
of mask/clip churn vs cpp's batched command stream.
