#!/usr/bin/env python3
"""Input-coverage gate: input-fired goldens (oracle/goldens/inputs/) vs our
input-fired ops. Reads oracle/inputs_manifest.json — each entry names a
fixture, its corpusdump driver, and the SM inputs to inject. Ops are
generated on demand into OPS_DIR (default /tmp/corpus_ops_inputs) by running
the driver with RIVE_INPUTS set, then compared via tier1_compare.

Usage: input_gates.py [--regen]   (run from koru-rive worktree root)
Exit 0 only if every manifest fixture is stream-equal.
"""
import json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'oracle'))
import tier1_compare as tc

MANIFEST = os.path.join(ROOT, 'oracle', 'inputs_manifest.json')
GDIR = os.path.join(ROOT, 'oracle', 'goldens', 'inputs')
ODIR = os.environ.get('OPS_DIR_INPUTS', '/tmp/corpus_ops_inputs')

def rive_inputs_spec(entry):
    parts = []
    for i in entry.get('inputs', []):
        t = i.get('type', 'bool')
        if t == 'trigger':
            # trigger fires as an edge event; the value slot is unused.
            parts.append(f"{i['name']}:fire@{i.get('frame', 0)}")
        elif t == 'number':
            parts.append(f"{i['name']}:{i.get('value', 0)}@{i.get('frame', 0)}")
        else:
            v = 'true' if i.get('value') else 'false'
            parts.append(f"{i['name']}:{v}@{i.get('frame', 0)}")
    return ';'.join(parts)

def dump_input_args(entry):
    parts = []
    for i in entry.get('inputs', []):
        t = i.get('type', 'bool')
        if t == 'trigger':
            parts.append(f"trigger:{i['name']}")
        elif t == 'number':
            parts.append(f"number:{i['name']}={i.get('value', 0)}")
        else:
            parts.append(f"{i['name']}={'1' if i.get('value') else '0'}")
    return ' '.join(parts)

def ensure_ops(entry, regen):
    fx = entry['fixture']
    op = os.path.join(ODIR, f'{fx}.txt')
    if os.path.exists(op) and not regen:
        return op
    drv = os.path.join(ROOT, entry['driver'])
    exe = f'/tmp/inputops_{fx}'
    env = dict(os.environ); env['RIVE_INPUTS'] = rive_inputs_spec(entry)
    b = subprocess.run(['koruc', 'build', drv, '-o', exe], cwd=ROOT,
                       capture_output=True, text=True)
    if b.returncode != 0:
        print(f'{fx}: driver build FAIL\n{b.stderr[-400:]}'); return None
    os.makedirs(ODIR, exist_ok=True)
    with open(op, 'w') as f:
        # corpusdump emits OP records via std.debug.print -> stderr; merge it.
        r = subprocess.run([exe], cwd=ROOT, env=env, stdout=f,
                           stderr=subprocess.STDOUT, timeout=300)
    return op if r.returncode == 0 else None

def main():
    regen = '--regen' in sys.argv
    entries = json.load(open(MANIFEST))
    fails = 0
    for e in entries:
        fx = e['fixture']
        g = os.path.join(GDIR, f'{fx}.txt')
        if not os.path.exists(g):
            # golden missing: generate once via dump_input (needs built binary)
            print(f'{fx}: MISSING golden {g} — run oracle/dump_input first'); fails += 1; continue
        op = ensure_ops(e, regen)
        if op is None:
            print(f'{fx}: ops gen FAIL'); fails += 1; continue
        res = tc.compare_fixture(fx, gdir=GDIR, odir=ODIR)
        if res is None:
            print(f'{fx}: compare_fixture None'); fails += 1; continue
        for gname, ver, diffs in res:
            ok = ver and '/' in str(ver) and ver.split('/')[0] == ver.split('/')[1] and int(ver.split('/')[1]) > 0
            tag = 'ok' if ok else 'FAIL'
            if not ok: fails += 1
            print(f'{fx} [{gname}]: {ver} {diffs if diffs else ""}  {tag}')
    print('INPUT GATES:', 'ALL HOLD' if fails == 0 else f'{fails} FAIL')
    return 1 if fails else 0

if __name__ == '__main__':
    sys.exit(main())
