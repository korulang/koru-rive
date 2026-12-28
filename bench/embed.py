"""Emit importable scene modules, then link one Oshun host."""
from pathlib import Path
import argparse
import json
import os
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def emit(work, name, asset, board, width, height, autoplay=False):
    # One shared compiler workspace. Never build a native scene executable.
    env = {k:v for k,v in os.environ.items() if not k.startswith(('SPIKE3_', 'RIVE_'))}
    env.update(SPIKE3_RIV=str(asset.resolve()), SPIKE3_AB=board, SPIKE3_NOVMC='1',
               SPIKE3_FB_W=str(width), SPIKE3_FB_H=str(height))
    if autoplay:
        env['SPIKE3_ROOT_PLAYBACK'] = 'autoplay'
    shutil.copy(ROOT/'bench-gate.kz', work)
    out = work/'output_emitted.zig'
    out.unlink(missing_ok=True)
    subprocess.run(['koruc','build','bench-gate.kz','--deep-check','--build=tiles','-O','ReleaseFast'],
                   env=env, cwd=work, check=True)
    publish(work,name,work)


def publish(source, name, work):
    if not name.isidentifier() or name in ('output_emitted','backend','backend_output_emitted'):
        raise ValueError('invalid scene module name')
    if not (work/'scenes').is_dir():
        raise ValueError('expected a host workspace initialized by embed.py')
    tmp = work/f'{name}.zig.tmp'
    target = work/f'{name}.zig'
    emitted = (source/'output_emitted.zig').read_bytes()
    if not target.exists() or target.read_bytes() != emitted:
        tmp.write_bytes(emitted)
        tmp.replace(target)
    template = (ROOT/'embed/module.kz.in').read_text()
    (work/'scenes'/f'{name}.kz').write_text(template.replace('@SCENE@',name))


def setup(work):
    work.mkdir(parents=True,exist_ok=True)
    (work/'scenes').mkdir(exist_ok=True)
    (work/'libs').mkdir(exist_ok=True)
    oshun = ROOT.parent/'oshun'
    for part in ('host','canvas'):
        link = work/'libs'/f'{part}.kz'
        if not link.exists():
            link.symlink_to(oshun/part/'index.macos.kz')
    if not (work/'rive').exists():
        (work/'rive').symlink_to(ROOT/'rive')
    paths = dict(kr=str(ROOT), std=str(ROOT.parent/'koru/koru_std'), oshun=str(oshun),
                 libs=str(work/'libs'), scenes=str(work/'scenes'))
    (work/'koru.json').write_text(json.dumps(dict(name='pair',version='0.1.0',paths=paths)))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('--host-only',action='store_true')
    parser.add_argument('--frames',type=int)
    parser.add_argument('--press',action='store_true')
    parser.add_argument('--serial', action='store_true')
    parser.add_argument('--twins', action='store_true')
    parser.add_argument('--solo',choices=('a','b'),help='build a single Echo reference')
    parser.add_argument('--no-snap',action='store_true',help='bounded run without drawable readback')
    args = parser.parse_args()
    if args.solo and not args.twins:
        parser.error('--solo requires --twins')
    if args.twins and args.press:
        parser.error('--press is for the pair host')
    work = args.work.resolve()
    setup(work)
    assets = ROOT/'rive-cpp/tests/unit_tests/assets'
    name = 'twins' if args.twins else 'pair'
    if args.twins and not args.host_only:
        emit(work,'echo',assets/'echo_show_demo.riv','Main_Artboard',1024,884,True)
    elif not args.host_only:
        emit(work,'ball',assets/'ball_test.riv','Artboard',512,512,True)
        emit(work,'click',assets/'click_event.riv','art-2',512,512)
    host = (ROOT/'embed'/f'{name}.kz').read_text()
    if args.twins and (args.serial or args.solo):
        host = ''.join(line for line in host.splitlines(keepends=True) if ':prepare(' not in line)
        for token in ('first','second'):
            host = host.replace(f'present(ready: {token}, ', 'render(')
    if args.solo:
        other = 'b' if args.solo == 'a' else 'a'
        host = ''.join(line for line in host.splitlines(keepends=True)
                       if f'init(): {other}' not in line and f'(s: {other},' not in line)
        host = host.replace(f' |> scenes/echo:free(s: {other})','')
        name += args.solo
    if args.press:
        host = host.replace('    |> libs/canvas:frames', """    |> scenes/click:advance(s: b, dt: 0.0)
    |> scenes/click:pointer(s: b, x: 50.0, y: 50.0, down: true, up: false)
    |> libs/canvas:frames""")
    if args.frames:
        host = host.replace('frames(win: w)', f'frames(win: w, count: {args.frames})')
    if args.frames and not args.no_snap:
        event = '        ! key-down' if args.twins else '        ! mouse-down'
        host = host.replace(event, f'            |> libs/canvas:window.snap(path: "{name}.bmp")\n'+event)
    (work/f'{name}.kz').write_text(host)
    subprocess.run(['koruc','build',f'{name}.kz','--build=tiles','-O','ReleaseFast','-o',work/name],
                   cwd=work,check=True)
