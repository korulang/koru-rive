#!/usr/bin/env python3
"""Adjudicate bridge_joy_oracle.k — the joystick_databind_keyframe_test oracle.

The .k probe advances two independent scenes in lockstep; only the second
receives pointer moves sweeping x 0->500 at y=250 (the rive-cpp test's
gesture), then prints one `ORACLE <name> k=v ...` line per scene. Until now
nothing consumed those lines — this script is the verdict.

Observed semantics this fixture actually has (verified against the emitted
Scene in output_emitted.zig and a live run):

  control joy_y DRIFTS on its own — __advanceSm writes
      s.joy_y = __eval_0(s.sm_anim_mask) every advance, and with ptr_tick<0
      no pointer normalization overrides it. The keyframed driver moves
      joy_y -1 -> ~0.6 with no input at all. joy_x has NO autonomous
      driver: it holds its handle-source init (-0.6887...) until a pointer
      event rewrites it. So control stability is asserted on state, anim,
      and joy_x — never on joy_y.

  driven saturates — the last pointer.move is (500,250); the ported
      INPUT_STACK normalization maps that corner to joy=(+1,+1) exactly
      (clamped). Without pointer events neither axis can reach (1,1):
      control's finals are the counterexample.

  state/anim do NOT discriminate — both scenes sit in sm_state=3 /
      sm_anim=0 before and after; the joystick scrubs databound keyframes
      inside the state rather than triggering a transition. Equality is
      asserted so a state transition can't masquerade as a joystick read.

Exit 0 = pointer discriminated the joystick axes, 1 = oracle says the
pointer did nothing (or transcript malformed), 2 = harness error.

  python3 oracle/check_joystick_interaction.py [--from-file OUT.txt]
                                                 [--selftest]

--from-file parses a saved transcript instead of building — the
mutation-test hook: a mutant build's ORACLE lines can be captured once and
re-adjudicated cheaply, and a doctored transcript is the artifact-level
negative control. --selftest runs the assertion logic against synthetic
transcripts: a no-divergence transcript MUST fail, saturated MUST pass.
"""
import hashlib, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KORUC = os.environ.get("KORUC", os.path.expanduser("~/src/koru/zig-out/bin/koruc"))
LIBPATH = os.environ.get("KORU_BACKEND_LIBPATH",
                         os.path.expanduser("~/src/oshun/canvas/koruos-darwin"))
DRIVER = os.path.join(ROOT, "bridge_joy_oracle.k")
# Sources whose content changes the emitted scene/probes — cache key covers
# the driver plus the emitter, the verb bridge it forwards through, and the
# fixture-binding module it instantiates.
SRC = [DRIVER,
       os.path.join(ROOT, "spike3_canvas_joy", "index.kz"),
       os.path.join(ROOT, "spike3_canvas", "index.kz"),
       os.path.join(ROOT, "spike3", "index.kz"),
       os.path.join(ROOT, "rive", "index.kz")]
CACHE = "/tmp/koru-compare/joystick-oracle"

ORACLE_RE = re.compile(r"ORACLE (\w+) (.*)")
KV_RE = re.compile(r"(\w+)=([-\d.eE+]+)")

# Saturation target: pointer (500,250) is the fixture's joystick corner.
SAT = 1.0
EPS = 1e-6


def parse_transcript(text):
    """-> {name: {k: float}} for each ORACLE line."""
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
    need = {
        "control": ("initial_state", "initial_anim", "initial_joyx",
                    "initial_joyy", "final_state", "final_anim",
                    "final_joyx", "final_joyy"),
        "driven": ("initial_state", "initial_joyx", "final_state",
                   "final_anim", "final_joyx", "final_joyy"),
    }
    for name, keys in need.items():
        s = scenes.get(name)
        if s is None:
            fails.append(f"missing ORACLE {name} line")
            continue
        missing = [k for k in keys if k not in s]
        if missing:
            fails.append(f"ORACLE {name} missing keys {missing}")
    if fails:
        return False, fails
    c, d = scenes["control"], scenes["driven"]

    # Control stability — state, anim, and joy_x only. joy_y is exempt: it
    # has an autonomous keyframed driver and legitimately drifts.
    for k in ("state", "anim", "joyx"):
        i, f = c[f"initial_{k}"], c[f"final_{k}"]
        if i != f:
            fails.append(f"control not stable: {k} {i}->{f} "
                         "(unprompted motion)")

    # Same fixture, same pre-pointer state.
    if not (d["initial_state"] == c["initial_state"]
            and d["initial_joyx"] == c["initial_joyx"]):
        fails.append("driven initial state/joyx %s/%s != control %s/%s "
                     "(scenes diverged before pointer)" % (
                         d["initial_state"], d["initial_joyx"],
                         c["initial_state"], c["initial_joyx"]))

    # The pointer gesture must land the axes on the saturated corner.
    for k in ("joyx", "joyy"):
        v = d[f"final_{k}"]
        if abs(v - SAT) > EPS:
            fails.append(f"driven final_{k}={v} != saturated {SAT} "
                         "(pointer did not reach the corner)")

    # Discrimination: saturated axes must differ from the unprompted
    # control's finals — otherwise the values aren't evidence of input.
    for k in ("joyx", "joyy"):
        if d[f"final_{k}"] == c[f"final_{k}"]:
            fails.append(f"driven final_{k} == control final_{k} "
                         "(no discrimination)")

    # The joystick scrubs inside the state — a transition would be a
    # different mechanism wearing this oracle's clothes.
    for k in ("state", "anim"):
        if d[f"final_{k}"] != c[f"final_{k}"]:
            fails.append(f"driven final_{k}={d['final_' + k]} != "
                         f"control {c['final_' + k]} (unexpected "
                         "state-machine transition)")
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
    exe = os.path.join(CACHE, f"bjo_{key}")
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


GOOD = (
    "ORACLE control initial_state=3 initial_anim=0 initial_joyx=-0.68871987 "
    "initial_joyy=-1 final_state=3 final_anim=0 final_joyx=-0.68871987 "
    "final_joyy=0.6000000000000001\n"
    "ORACLE driven initial_state=3 initial_joyx=-0.68871987 "
    "final_state=3 final_anim=0 final_joyx=1 final_joyy=1\n")


def selftest():
    cases = [
        # observed transcript -> PASS
        ("observed", GOOD, True),
        # pointer did nothing: driven holds control-like finals -> FAIL
        ("no_effect", GOOD.replace(
            "final_joyx=1 final_joyy=1",
            "final_joyx=-0.68871987 final_joyy=0.6"), False),
        # axes moved but not to the corner -> FAIL (not the gesture's claim)
        ("partial_deflection", GOOD.replace(
            "final_joyx=1 final_joyy=1",
            "final_joyx=0.5 final_joyy=0.5"), False),
        # autonomous control drift on joy_y is legal; drift on joy_x is not
        ("control_joyx_drift", GOOD.replace(
            "final_joyx=-0.68871987 final_joyy=0.6",
            "final_joyx=-0.5 final_joyy=0.6"), False),
        # legal autonomous joy_y drift must NOT fail the control
        ("control_joyy_drift_ok", GOOD, True),
        # unexpected SM transition on driven -> FAIL
        ("driven_transition", GOOD.replace(
            "final_state=3 final_anim=0 final_joyx=1",
            "final_state=4 final_anim=1 final_joyx=1"), False),
        ("missing_driven", GOOD.split("\n")[0] + "\n", False),
        ("malformed", "no oracle lines here\n", False),
    ]
    bad = 0
    for name, text, want in cases:
        ok, fails = adjudicate(parse_transcript(text))
        status = "ok" if ok == want else "BAD"
        if ok != want:
            bad += 1
        print("%-24s want=%s got=%s %s %s" % (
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
        print("PASS: control stable on state/anim/joy_x, driven axes "
              "saturated at the pointer corner")
        sys.exit(0)
    for f in fails:
        print("FAIL:", f)
    print("RESULT: FAIL (%d)" % len(fails))
    sys.exit(1)


if __name__ == "__main__":
    main()
