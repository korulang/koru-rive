"""Prepare a fixed Koru tiles entry once, then edit only the scene inputs."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import time

import embed

ROOT = embed.ROOT
KORU = (ROOT.parent/'koru').resolve()


def fingerprint(work):
    # koruc's AST and transform closure depend on paths as well as contents.
    digest = hashlib.sha256()
    for path in (ROOT, work, KORU):
        digest.update(os.fsencode(path))
    for tool in ('koruc','zig'):
        p = Path(shutil.which(tool)).resolve()
        digest.update(str((p,p.stat().st_size,p.stat().st_mtime_ns)).encode())
    files = [ROOT/'bench-gate.kz', Path(__file__).resolve(), ROOT/'bench/embed.py']
    for directory in (ROOT/'spike3', ROOT/'trim', ROOT/'skin', ROOT/'rive',
                      KORU/'src', KORU/'koru_std'):
        files.extend(sorted(p for p in directory.rglob('*') if p.is_file()))
    for p in files:
        digest.update(os.fsencode(p))
        digest.update(hashlib.sha256(p.read_bytes()).digest())
    return digest.hexdigest()


def run(work, env, *args):
    subprocess.run(args,cwd=work,env=env,check=True)


def prepare(work, env, optimize):
    embed.setup(work)
    shutil.copy(ROOT/'bench-gate.kz', work)
    run(work,env,'koruc','build','bench-gate.kz','--build=tiles','-O','ReleaseFast','--deep-check')
    if optimize:
        run(work,env,'zig','build','--build-file','build_backend.zig','-Doptimize=ReleaseFast',
            '--prefix','opt','--summary','all')
    preview_plan(work)


def preview_plan(work):
    # Keep the generated dependencies (including cached Metal and ObjC steps).
    # Only change the final executable's codegen policy for preview.
    src = (work/'build_output.zig').read_text()
    for anchor, extra in [('.name = "output",','.use_llvm = true,'),
                          ('.root_source_file = __koru_b.path("output_emitted.zig"),','.strip = true,')]:
        if src.count(anchor) != 1:
            raise RuntimeError('unknown koruc build output format')
        src = src.replace(anchor,anchor+'\n        '+extra)
    path = work/'preview.zig'
    if not path.exists() or path.read_text() != src:
        path.write_text(src)


def build(args):
    start = time.perf_counter()
    work = args.work.resolve()
    work.mkdir(parents=True,exist_ok=True)
    lock = (work/'.scene.lock').open('a')
    fcntl.flock(lock,fcntl.LOCK_EX)
    env = {k:v for k,v in os.environ.items() if not k.startswith(('SPIKE3_', 'RIVE_', 'KORU_'))}
    scene = dict(SPIKE3_RIV=str(args.asset.resolve(strict=True)), SPIKE3_AB=args.board,
                 SPIKE3_FB_W=str(args.width), SPIKE3_FB_H=str(args.height),SPIKE3_NOVMC='1')
    if not args.machine:
        scene['SPIKE3_ROOT_PLAYBACK']='autoplay'
    env.update(scene)
    identity = fingerprint(work)
    stamp = work/'prepared.json'
    compiled = 'opt/bin/backend' if args.optimize_backend else 'zig-out/bin/backend'
    def expected():
        inputs = [compiled, 'compiler_env.json', 'program.ast.json', 'preview.zig']
        return [identity, compiled, *[hashlib.sha256((work/p).read_bytes()).hexdigest() for p in inputs]]
    generated = work/'output_emitted.zig'
    if args.prepare:
        stamp.unlink(missing_ok=True)
        prepare(work,env,args.optimize_backend)
        if identity != fingerprint(work):
            raise RuntimeError('compiler inputs changed during preparation')
        stamp.write_text(json.dumps(expected()))
    elif not stamp.exists() or json.loads(stamp.read_text()) != expected():
        raise SystemExit('missing or stale compiler workspace, rerun with --prepare')
    ready = time.perf_counter()
    # Content, not timestamp. Build only self-contained assets here.
    key = [identity,compiled,scene,hashlib.sha256(args.asset.read_bytes()).hexdigest()]
    last = work/'last-scene.json'
    def receipt():
        return key + [hashlib.sha256(generated.read_bytes()).hexdigest()]
    if not args.prepare and last.exists() and generated.exists() and json.loads(last.read_text()) == receipt():
        print('unchanged emitted scene')
    else:
        if not args.prepare or args.optimize_backend:
            generated.unlink(missing_ok=True)
            run(work,env,work/compiled)
        last.write_text(json.dumps(receipt()))
    emitted = time.perf_counter()
    target = work
    if args.module:
        target = args.destination.resolve()
        if target == work:
            raise ValueError('host and scene workspaces must be separate')
        if args.relink:
            interface = (ROOT/'embed/module.kz.in').read_text().replace('@SCENE@',args.module)
            if (target/'scenes'/f'{args.module}.kz').read_text() != interface or (
                    f'@import("{args.module}.zig")' not in (target/'output_emitted.zig').read_text()):
                raise ValueError('host imports changed, rebuild with embed.py')
            preview_plan(target)
        embed.publish(work,args.module,target)
    if not args.module or args.relink:
        run(target,env,'zig','build','--build-file','preview.zig','-Doptimize=Debug','--summary','all')
    end = time.perf_counter()
    print(f'setup={ready-start:.3f} emit={emitted-ready:.3f} finish={end-emitted:.3f} total={end-start:.3f}')


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('work',type=Path)
    p.add_argument('asset',type=Path)
    p.add_argument('board')
    p.add_argument('width',type=int)
    p.add_argument('height',type=int)
    p.add_argument('--machine',action='store_true')
    p.add_argument('--prepare',action='store_true')
    p.add_argument('--optimize-backend',action='store_true')
    p.add_argument('--module')
    p.add_argument('--destination',type=Path)
    p.add_argument('--relink',action='store_true')
    args = p.parse_args()
    if args.relink and not args.module:
        p.error('--relink requires --module')
    if bool(args.module) != bool(args.destination):
        p.error('--module and --destination go together')
    build(args)
