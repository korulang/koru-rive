"""Compare artboard slot types, component names, parents and nested targets against the vendored Rive C++ release build.

Run from any directory with Python 3.10+, Zig 0.15 and the macOS C++ toolchain.
Zero in the reference is a null placeholder. It constrains position but gives
no evidence of the original type, name or parent. Report such differences separately.
"""
from collections import Counter
from pathlib import Path
import subprocess
import shlex
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
CPP = ROOT / "rive-cpp"


def rows(exe, path=None):
    args = () if path is None else (path,)
    output = subprocess.check_output([exe, *args], text=True, timeout=15)
    parsed = []
    for line in output.splitlines():
        toks = line.split()
        if path is not None:
            # "type parent target hexname" groups; "-" is the empty name.
            parsed.append([(int(toks[i]), int(toks[i + 1]), int(toks[i + 2]),
                            b"" if toks[i + 3] == "-" else bytes.fromhex(toks[i + 3]))
                           for i in range(0, len(toks), 4)])
        else:
            parsed.append(list(map(int, toks)))
    return parsed


def compare(ref, actual):
    if len(ref) != len(actual):
        return "artboard count"
    nulls = False
    for board, (left, right) in enumerate(zip(ref, actual)):
        if len(left) != len(right):
            return f"board {board} lengths {len(left)} vs {len(right)}"
        for slot, (x, y) in enumerate(zip(left, right)):
            xt, xp, xd, xn = x
            yt, yp, yd, yn = y
            if not xt:
                # A null constrains the slot index alone. Keep checking later slots.
                nulls |= yt != 0
                continue
            if xt != yt:
                return f"board {board} slot {slot} type {xt} vs {yt}"
            # ComponentBase initializes an omitted parentId to zero.
            if xp != yp and not (xp == 0 and yp == -1):
                return f"board {board} slot {slot} parent {xp} vs {yp}"
            if xd != yd:
                return f"board {board} slot {slot} target {xd} vs {yd}"
            if xn != yn:
                return f"board {board} slot {slot} name {xn!r} vs {yn!r}"
    return "null differences" if nulls else "exact"


def check_sensitivity():
    # An early null must not hide a later swap of two objects of the same type.
    ref = [[(0, 0, -1, b""), (3, 0, -1, b"star"), (3, 0, -1, b"triangle")]]
    actual = [[(83, 4, -1, b""), (3, -1, -1, b"star"), (3, 0, -1, b"triangle")]]
    if compare(ref, actual) != "null differences":
        raise ValueError("placeholder and absent parent handling")
    actual[0][1], actual[0][2] = actual[0][2], actual[0][1]
    if "slot 1 name" not in compare(ref, actual):
        raise ValueError("same-type swap went undetected")
    actual[0][1] = (3, 9, -1, b"star")
    if "slot 1 parent" not in compare(ref, actual):
        raise ValueError("parent change went undetected")

    ref = [[(92, 0, 0, b"mount")]]
    actual = [[(92, 0, 0xffffffff, b"mount")]]
    if "slot 0 target" not in compare(ref, actual):
        raise ValueError("missing nested target treated as artboard zero")


def check(work):
    check_sensitivity()
    core = (ROOT / "rive/rive_core.zig").read_text()
    live = (ROOT / "rive/index.kz").read_text()
    for fn in ("claimsArtboardSlot", "reservesNullSlot"):
        marker = "fn " + fn + "("
        body = core[core.index(marker):].split("\n}", 1)[0] + "\n}"
        if body not in live:
            raise SystemExit(f"live and compile-time {fn} differ")
    for fn in ("claimsArtboardSlot", "propUK"):
        core = core.replace(f"fn {fn}(", f"pub fn {fn}(")
    (work / "rive_core.zig").write_text(core)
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
    mounts = Counter()
    for path in sorted((CPP / "tests/unit_tests/assets").glob("*.riv")):
        try:
            ref = rows(cpp, path)
        except subprocess.CalledProcessError as exc:
            if path.name != "solar-system.riv" or exc.returncode != 1:
                raise
            print(path.name, "C++ import failed, no reference")
            totals["no reference"] += 1
            continue
        mounts.update(t for board in ref for t, _, target, _ in board if target >= 0)
        verdict = compare(ref, rows(zig, path))
        if verdict not in ("exact", "null differences"):
            errors.append(f"{path.name} {verdict}")
        totals[verdict] += 1
    print("Nested targets by type", dict(mounts))
    print(len(registry), "registry types", dict(totals))
    if not mounts:
        raise SystemExit("no nested targets checked")
    if not totals["exact"] or errors:
        raise SystemExit("\n".join(errors) or "no exact matches")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        check(Path(tmp))
