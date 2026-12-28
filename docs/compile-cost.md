# Compiling a tiles scene

```sh
python3 bench/compile_cost.py /tmp/echo-first
python3 bench/compile_cost.py /tmp/ball-first --ball-first
```

Measured on macOS with koruc, Zig 0.15.2, ReleaseFast, tiles,
bench-gate.kz, unbound autoplay. Echo uses Main_Artboard at 1024 × 884.
Ball uses Artboard at 500 × 500. Each run starts with a new local build
directory. OS and global Zig caches remain warm. The total measures
the parent process from launching koruc to exit, excluding workspace
setup, browser capture, and playback.

| Build order | To decode | Decode | Through tile lowering | Emit Zig | Native finish | Total seconds |
|---|---:|---:|---:|---:|---:|---:|
| Echo first | 32.284 | .0093 | 1.181 | 6.899 | 31.399 | 71.773 |
| Ball next | 5.981 | .00036 | .004 | .772 | 3.276 | 10.034 |
| Echo again | 4.220 | .0096 | 1.229 | 6.808 | 24.774 | 37.040 |
| Ball again | 5.933 | .00036 | .004 | .779 | 3.112 | 9.828 |
| Ball first, separate directory | 29.304 | .00022 | .008 | .778 | 13.746 | 43.836 |

The script copies spike3 into the build directory and adds two log
markers around core.decode. Columns are adjacent wall intervals from
line receipt, so submillisecond figures are approximate. The first
interval includes frontend generation (1.57 s for Echo, 1.49 s for
Ball), compiling or looking up the Koru compiler backend, and running
it up to decode. Lowering includes graph work, verb generation and SVG.
Emission ends at the generated output_emitted.zig message. Native finish
includes Zig build, shader and Objective-C steps, linking and driver exit.
No isolated LLVM or link measurement is implied.

The first four rows ran sequentially before starting the module builds.
The separate Ball run overlapped the start of module work. Subsequent
repeats in that second workspace overlapped renderer edits and other
builds and are excluded. These are individual observations.

Echo emits about 6.45 MB of Zig and Ball 0.54 MB. Alternating scenes
reuses the compiler backend but still spends tens of seconds on Echo.
The first development-loop targets are reusing the compiler process
and avoiding regeneration and native recompilation of unchanged scenes.
Skipping the final link during module emission only moves that native
work into the host build. It does not remove it.

## Prepared scene builds

The [scene driver](../bench/scene_build.py) is an opt-in preview path.
Use a dedicated build directory on macOS with the same toolchain and
sibling checkouts as [the module example](scene-modules.md). The normal
ReleaseFast build remains the release and reference path.

```sh
asset=rive-cpp/tests/unit_tests/assets/echo_show_demo.riv
python3 -B bench/scene_build.py /tmp/scenes "$asset" Main_Artboard 1024 884 --optimize-backend --prepare
# Edit or replace the asset, then run just this command.
python3 -B bench/scene_build.py /tmp/scenes "$asset" Main_Artboard 1024 884 --optimize-backend
/tmp/scenes/zig-out/bin/output
# With Pillow and NumPy, check the prepared workspace against archived hashes.
python3 -B bench/check_scene_build.py /tmp/scenes
```

### Where the minute went

Another fresh Echo run took 70.05 s versus 71.77 s above. Sampling the
koruc subprocess tree at roughly 0.12 s intervals alongside timestamped
compiler messages gave these consecutive wall intervals. They include
driver overhead. Global caches were left intact.

| Stage | Seconds |
|---|---:|
| Frontend through generated build files | 1.58 |
| Driver and backend cache lookup before zig build | 4.08 |
| Backend build runner startup | 3.34 |
| Zig build-exe for the compiler backend | 17.31 |
| Install, cache handling and launch of the compiled backend | 4.11 |
| Load AST, transform and emit output Zig | 8.59 |
| Output build runner, Metal and ObjC preparation | 5.05 |
| Output Zig build-exe through exit | 25.99 |

Zig compiles and links in the same process. Object-to-executable final
write gaps were 0.45 s for the backend and 0.35 s for the output, an
approximation of the tail only. They cannot isolate all linker work.
The output Metal and ObjC tools ran concurrently within about a second.
The earlier decoder markers put actual Echo decode around 9 ms.

### What changes on an edit

Koru already caches backend binaries. Preparation retains the fixed
bench-gate entry, program.ast.json, compiler_env.json and compiled
transform backend in one workspace. The scene enters through the same
environment parameters as before. Subsequent calls skip koruc and run
the backend directly. The driver checks the tool paths and metadata,
source fingerprints and prepared files. A change requires preparation
again. The most recent scene also has a content receipt covering the
asset, settings and emitted Zig. The check works for an in-place edit
even if file size stays constant. Use only self-contained assets.

| Experiment | Wall seconds | Scope |
|---|---:|---|
| Replay normal backend | 8.44 | AST through emitted Zig, no native build |
| Replay optimized backend | 1.44 | Same boundary |
| Stripped LLVM Debug | 4.66 | Direct edited Zig build-exe |
| ReleaseFast | 22.59 | Direct edited Zig build-exe |
| Prepared edited Echo | 4.30 | Whole command including 1.34 s emission and 2.89 s native finish |
| Restore Echo | 4.20 | Whole command |
| Unchanged Echo | 0.20 | Whole command, cached emission and binary |
| Ball | 0.81 | Whole command in same workspace |

These are individual measurements. The direct Zig trials and the
prepared driver use different caches and build invocations. During
development six alternating edit/restore commands took 4.16–4.25 s.
The final driver also verifies prepared artifacts. The table uses its
same-path [regression run](../bench/check_scene_build.py). Timings end
before execution and pixel capture.

**Preparation is expensive.** The optimized backend alone took 227 s
wall, 177 s user and about 5 GB peak RSS once. Other compiler experiments
and swap pressure overlapped that run. This is additional to preparing
the normal Koru entry. Re-preparing with both backend caches populated
took 10.95 s. Omit --optimize-backend on both calls to use the ordinary
backend and avoid this investment. It costs more per edit. Preparation
also performs an initial emission through koruc --deep-check.

The preview uses stripped Debug with LLVM. Zig's build graph caches
the Objective-C objects, metallibs, build runner and unchanged native
outputs. Changed Zig still compiles as a unit with its Zig runtime.
There is no separate reusable Zig runtime object. Zig 0.15.2 reported
that saving linker state for Mach-O is unimplemented under -fincremental.
The non-LLVM trial was stopped under swap pressure. Neither is enabled.
Preview performance at playback is unmeasured.

All six entry poses matched the archived SW and Metal RGBA hashes.
The Echo edit replaced 33 black color records and changed 231,428 pixels.
Its preview matched a separately compiled ReleaseFast render and
restoration matched the original. These are pixel claims. The optimized
backend printed one Echo coordinate as -53.543705 versus -53.54371 in
two locations. The generated sources and native executables are not
byte-identical across build modes. Other scenes and later poses remain
unverified for preview.

### Rebuild a scene inside a host

```sh
python3 -B bench/embed.py /tmp/pair
python3 -B bench/scene_build.py /tmp/scenes rive-cpp/tests/unit_tests/assets/ball_test.riv Artboard 512 512 --optimize-backend --module ball --destination /tmp/pair --relink
/tmp/pair/zig-out/bin/output
```

This assumes the prepared workspace above. The destination must be
a separate, already built host. Use --machine for machine playback.
Omit --relink to publish only the module. Rebuild through embed.py
when host code, module interfaces, toolchain or build requirements
change. Keep one writer per host. The host preview does not replace
the original pair executable.

With the 31-frame snapshot host, first preview link took 5.53 s.
Changing Ball's blue paint to orange and relinking took 1.10 s,
restoration 1.05 s. The edit changed 83,253 native drawable pixels.
Click's half stayed identical. Original and restored snapshots both
matched the ReleaseFast pair at maxdiff zero. The host reuses the
unchanged Click source and the generated host entry. Zig still sees
both imports during native compilation.

## Echo coordinate audit and preview contract

Replaying the same parsed program, Echo bytes and settings with the
Debug and ReleaseFast **compiler backends** reproduced exactly two
literal differences before compiling the player. Both encode the same
outgoing X handle. This audit used Zig 0.15.2 on arm64 macOS 26.5.1.

The mirrored cubic vertex is slot 186 in the artboard at decoded index
2927. The X property key is at file offset 2880820 (zero-based).
Properties 24, 82 and 83 have binary32 bits 0xc28370d8, 0x3f861346
and 0x41c2eab0. [vertOut](../spike3/index.kz#L7636) computes
`x + cos(rotation) * distance` in f32, matching
[Rive's mirrored vertex formula](../rive-cpp/src/shapes/cubic_mirrored_vertex.cpp#L12).

| Stage | Debug | ReleaseFast |
|---|---|---|
| Darwin math call | cosf and sinf | paired __sincosf_stret |
| Cosine bits | 0x3effe1d8 | 0x3effe1d9 |
| Product bits | 0x4142d3ba | 0x4142d3bb |
| Sum bits | 0xc2562cc2 | 0xc2562cc1 |
| Printed decimal | -53.54371 | -53.543705 |

The first difference comes from combining sine and cosine evaluation.
Disassemble the backend with `xcrun llvm-objdump -d` and resolve the
call stubs with `xcrun llvm-objdump --macho --indirect-symbols`.
Debug's spike3.vertOut calls the two scalar functions. ReleaseFast
inlines this into spike3.fileVert and calls the paired function. Both
use separate fmul and fadd. Calling Darwin cosf and __sincosf directly
with the recorded rotation reproduced the table. Explicit fmaf with
the scalar cosine would give 0xc2562cc1, so comparing only the final
values could falsely suggest contraction.

An independent 72-digit decimal cosine series through degree 66 on
the exact input floats gives 0.49976994225393148826 and an ideal X of
-53.54370645975489600624. The omitted series tail is below 1e-95
before decimal arithmetic rounding. The scalar cosine is 0.5430 ULP
low and the paired cosine 0.4570 ULP high. After separate product and
sum rounding the Debug X is 0.6138 ULP low and the optimized X 0.3862
ULP high. The latter is the nearest binary32. Their distance is exactly
one binary32 ULP here, 2^-18 local units. [Formatting](../spike3/index.kz#L6652)
preserves each f32 on round-trip, but these arrays take f64 literals,
whose distance is about 0.000005 local units. Neither number is a
general bound on other coordinates, transforms or raster differences.

**Why the pixels agree.** In this emission, __clip_pts_108 copies
__feather_107_pts and immediately overwrites all 26 scalars with the
live path. The second literal is the fallback in __compute_vpts_18
when [the live builder](../spike3/index.kz#L16383) returns a count
other than 13. The authored first vertex has zero radius. Three
cubics and the closing cubic give 1 + 9 + 3 points. The last vertex
cannot coincide with the first along the authored tracks (X ranges
from about -20.27 to -17.04 versus approximately zero), so the
degenerate-close shortcut does not apply. The live f64 expressions
are identical. A temporary entry-frame check changed the first
literal to -7777 and replaced the fallback with a panic. It completed
with the archived Echo RGBA hash.

**Contract.** Preview reuses the selected scene inputs and Koru
lowering with a stripped Debug LLVM player. The optional optimized
compiler backend changes math lowering as shown above. The six
archived poses, edited Echo and paired-window checks require exact
pixels, with no numerical tolerance. A new mismatch needs investigation.
These checks establish no blanket source, executable, floating-point,
timing or pixel equivalence across arbitrary poses, assets or platforms.
Use the ordinary ReleaseFast player build for production verification.
Omit --optimize-backend during preparation and replay to retain the
ordinary compiler backend for source comparisons.
