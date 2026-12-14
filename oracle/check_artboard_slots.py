"""Compare artboard slot numbers against the vendored Rive C++ release build.

Run from any directory with Python 3.10+, Zig 0.15 and the macOS C++ toolchain.
Zero in the reference is a null placeholder. It constrains position but gives
no evidence of the original type. Report such differences separately.
"""
from collections import Counter
from pathlib import Path
import subprocess
import shlex
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
CPP = ROOT / "rive-cpp"


def rows(exe, *args):
    output = subprocess.check_output([exe, *args], text=True, timeout=15)
    return [list(map(int, line.split())) for line in output.splitlines()]


def compare(ref, actual):
    if len(ref) != len(actual):
        return "artboard count"
    nulls = False
    for board, (left, right) in enumerate(zip(ref, actual)):
        if len(left) != len(right):
            return f"board {board} lengths {len(left)} vs {len(right)}"
        for slot, (x, y) in enumerate(zip(left, right)):
            if x and x != y:
                return f"board {board} slot {slot} type {x} vs {y}"
            nulls |= x != y
    return "null differences" if nulls else "exact"


def check(work):
    core = (ROOT / "rive/rive_core.zig").read_text()
    live = (ROOT / "rive/index.kz").read_text()
    for fn in ("claimsArtboardSlot", "reservesNullSlot"):
        marker = "fn " + fn + "("
        body = core[core.index(marker):].split("\n}", 1)[0] + "\n}"
        if body not in live:
            raise SystemExit(f"live and compile-time {fn} differ")
    (work / "rive_core.zig").write_text(core.replace("fn claimsArtboardSlot(", "pub fn claimsArtboardSlot("))
    (work / "slots.zig").write_bytes((HERE / "slots.zig").read_bytes())
    zig, cpp = work / "zig-slots", work / "cpp-slots"
    subprocess.run(["zig", "build-exe", "slots.zig", "-O", "ReleaseFast",
                    f"-femit-bin={zig}"], cwd=work, check=True)
    # Factory constructors are in headers. Use the linked build's class layouts.
    release = CPP / "out/release"
    make = (release / "rive.make").read_text().splitlines()
    flags = [arg for line in make if line.startswith(("DEFINES +=", "INCLUDES +="))
             for arg in shlex.split(line.split("+=", 1)[1])]
    subprocess.run(["c++", "-std=c++17", "-fno-rtti", "-fno-exceptions", *flags,
                    "-I../..", HERE / "slots.cpp", CPP / "utils/no_op_factory.cpp",
                    *sorted(release.glob("*.a")), "-framework", "CoreFoundation",
                    "-framework", "CoreText", "-framework", "CoreGraphics",
                    "-framework", "Foundation", "-o", cpp], cwd=release, check=True)
    registry = rows(cpp)
    if not registry or [r for r in registry if any(r[1:])] != rows(zig):
        raise SystemExit("registry mismatch for parentId 0 or 1")
    totals = Counter()
    errors = []
    for path in sorted((CPP / "tests/unit_tests/assets").glob("*.riv")):
        try:
            ref = rows(cpp, path)
        except subprocess.CalledProcessError as exc:
            if path.name != "solar-system.riv" or exc.returncode != 1:
                raise
            print(path.name, "C++ import failed, no reference")
            totals["no reference"] += 1
            continue
        verdict = compare(ref, rows(zig, path))
        if verdict not in ("exact", "null differences"):
            errors.append(f"{path.name} {verdict}")
        totals[verdict] += 1
    print(len(registry), "registry types", dict(totals))
    if not totals["exact"] or errors:
        raise SystemExit("\n".join(errors) or "no exact matches")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(tmp))
