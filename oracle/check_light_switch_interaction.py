#!/usr/bin/env python3
"""Adjudicate bridge_interaction_oracle.k — the light_switch click oracle.

The .k probe advances two independent light_switch scenes in lockstep; only
the second receives pointer move/down/up inside the compiled hit polygon,
then prints one `ORACLE <name> k=v ...` line per scene. Until now nothing
consumed those lines — the oracle could print but never say no. This script
is the verdict:

  control stable   initial_state==final_state, initial_input==final_input
                   (no pointer events -> no transition)
  clicked == control at start   same fixture, same pre-click state
  clicked diverges final_state != control final_state OR
                   final_input != control final_input, AND
                   final_anim != control final_anim  (toggle semantics)

Exit 0 = click discriminated, 1 = oracle says the click did nothing (or the
transcript is malformed), 2 = harness error (build/run/parse failure).

  python3 oracle/check_light_switch_interaction.py [--from-file OUT.txt]
                                                  [--selftest]

--from-file parses a saved transcript instead of building — this is the
mutation-test hook: a mutant build's ORACLE lines can be captured once and
re-adjudicated cheaply, and a doctored transcript (clicked==control) is the
artifact-level negative control.
--selftest runs the assertion logic against synthetic transcripts: a
no-divergence transcript MUST fail and a diverged one MUST pass.
"""
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KORUC = os.environ.get("KORUC", os.path.expanduser("~/src/koru/zig-out/bin/koruc"))
LIBPATH = os.environ.get("KORU_BACKEND_LIBPATH",
                         os.path.expanduser("~/src/oshun/canvas/koruos-darwin"))
DRIVER = os.path.join(ROOT, "bridge_interaction_oracle.k")
# Sources whose content changes the emitted scene/probes — cache key covers
# the driver plus the emitter and bridge module it instantiates.
SRC = [DRIVER,
       os.path.join(ROOT, "spike3_canvas", "index.kz"),
       os.path.join(ROOT, "spike3", "index.kz"),
       os.path.join(ROOT, "rive", "index.kz")]
CACHE = "/tmp/koru-compare/light-switch-oracle"

ORACLE_RE = re.compile(r"ORACLE (\w+) (.*)")
KV_RE = re.compile(r"(\w+)=([-\d.eE+]+)")


def parse_transcript(text):
    """-> {name: {k: float}} for each ORACLE line; {} keys missing -> error."""
    out = {}
    for line in text.splitlines():
        m = ORACLE_RE.search(line)
        if not m:
            continue
        kv = dict((k, float(v)) for k, v in KV_RE.findall(m.group(2)))
        out[m.group(1)] = kv
    return out


def adjudicate(scenes):
    """-> (ok, failures[list[str]]). Pure function — selftest feeds it
    synthetic transcripts."""
    fails = []
    need = ("initial_state", "initial_input", "final_state",
            "final_input", "final_anim")
    for name in ("control", "clicked"):
        s = scenes.get(name)
        if s is None:
            fails.append(f"missing ORACLE {name} line")
            continue
        missing = [k for k in need if k not in s]
        if missing:
            fails.append(f"ORACLE {name} missing keys {missing}")
    if fails:
        return False, fails
    c, k = scenes["control"], scenes["clicked"]

    if not (c["initial_state"] == c["final_state"]
            and c["initial_input"] == c["final_input"]):
        fails.append("control not stable: state %s->%s input %s->%s "
                     "(unprompted transition)" % (
                         c["initial_state"], c["final_state"],
                         c["initial_input"], c["final_input"]))
    if not (k["initial_state"] == c["initial_state"]
            and k["initial_input"] == c["initial_input"]):
        fails.append("clicked initial %s/%s != control initial %s/%s "
                     "(scenes diverged before the click)" % (
                         k["initial_state"], k["initial_input"],
                         c["initial_state"], c["initial_input"]))
    diverged = (k["final_state"] != c["final_state"]
                or k["final_input"] != c["final_input"])
    if not diverged:
        fails.append("click had no effect: clicked final state/input "
                     "%s/%s == control %s/%s" % (
                         k["final_state"], k["final_input"],
                         c["final_state"], c["final_input"]))
    if k["final_anim"] == c["final_anim"]:
        fails.append("click changed state/input but not anim: "
                     "clicked=%s control=%s" % (k["final_anim"],
                                                 c["final_anim"]))
    return not fails, fails


def build_exe():
    os.makedirs(CACHE, exist_ok=True)
    h = hashlib.sha1()
    for p in SRC:
        h.update(os.path.basename(p).encode())
        try:
            h.update(open(p, "rb").read())
        except OSError:
            pass
    key = h.hexdigest()[:12]
    exe = os.path.join(CACHE, f"bio_{key}")
    if os.path.exists(exe):
        return exe
    env = dict(os.environ, KORU_BACKEND_LIBPATH=LIBPATH)
    r = subprocess.run([KORUC, "build", DRIVER, "-o", exe],
                       cwd=ROOT, env=env, capture_output=True, text=True,
                       timeout=600)
    if r.returncode != 0 or not os.path.exists(exe):
        sys.stderr.write("BUILD FAIL\n" + (r.stderr or r.stdout)[-2000:] + "\n")
        sys.exit(2)
    return exe


def transcript():
    if "--from-file" in sys.argv:
        path = sys.argv[sys.argv.index("--from-file") + 1]
        try:
            return open(path).read()
        except OSError as e:
            sys.stderr.write(f"cannot read {path}: {e}\n")
            sys.exit(2)
    exe = build_exe()
    env = dict(os.environ)
    r = subprocess.run([exe], cwd=ROOT, env=env, capture_output=True,
                       text=True, timeout=120)
    if r.returncode != 0:
        sys.stderr.write("RUN FAIL rc=%d\n%s\n%s\n" % (
            r.returncode, r.stdout[-1000:], r.stderr[-1000:]))
        sys.exit(2)
    return r.stdout + r.stderr


def selftest():
    good = ("ORACLE control initial_state=1 initial_input=1 "
            "final_state=1 final_input=1 final_anim=1\n"
            "ORACLE clicked initial_state=1 initial_input=1 "
            "final_state=0 final_input=0 final_anim=0\n")
    cases = [
        ("diverged_click", good, True),
        ("no_effect_click", good.replace(
            "final_state=0 final_input=0 final_anim=0",
            "final_state=1 final_input=1 final_anim=1"), False),
        ("control_unstable", good.replace(
            "final_state=1 final_input=1 final_anim=1",
            "final_state=0 final_input=0 final_anim=0", 1), False),
        ("missing_clicked", "ORACLE control initial_state=1 "
            "initial_input=1 final_state=1 final_input=1 "
            "final_anim=1\n", False),
    ]
    bad = 0
    for name, text, want in cases:
        ok, fails = adjudicate(parse_transcript(text))
        status = "ok" if ok == want else "BAD"
        if ok != want:
            bad += 1
        print("%-20s want=%s got=%s %s %s" % (
            name, "PASS" if want else "FAIL",
            "PASS" if ok else "FAIL", status,
            "; ".join(fails) if fails else ""))
    print("SELFTEST", "PASS" if not bad else f"FAIL ({bad})")
    sys.exit(0 if not bad else 1)


def main():
    if "--selftest" in sys.argv:
        selftest()
    scenes = parse_transcript(transcript())
    ok, fails = adjudicate(scenes)
    for name, s in sorted(scenes.items()):
        print("ORACLE %-8s %s" % (name, " ".join(
            f"{k}={v:g}" for k, v in sorted(s.items()))))
    if ok:
        print("PASS: control stable, click toggled state/input/anim")
        sys.exit(0)
    for f in fails:
        print("FAIL:", f)
    print("RESULT: FAIL (%d)" % len(fails))
    sys.exit(1)


if __name__ == "__main__":
    main()
