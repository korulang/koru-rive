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
