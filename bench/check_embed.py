"""Rebuild the host against previously emitted modules. Requires a macOS display."""
from pathlib import Path
import os
import subprocess
import sys

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
work = Path(sys.argv[1]).resolve()


def run(frames, press=False):
    subprocess.run([sys.executable, ROOT/'bench/embed.py', work, '--host-only', '--frames',
                    str(frames), *(['--press'] if press else [])], check=True)
    snap = work/'pair.bmp'
    snap.unlink(missing_ok=True)
    subprocess.run([work/'pair'], cwd=work, check=True, timeout=30)
    path = work/f'pair-{frames}-{"down" if press else "idle"}.bmp'
    snap.rename(path)
    return Image.open(path).convert('RGB')


def compare(im, side, tick, press=False):
    asset, board, machine = [('ball_test','Artboard',[]), ('click_event','art-2',['sm-1'])][side]
    refs = []
    for backend in ('rive_canvas','rive_webgl'):
        path = work/f'{asset}-{backend}-{tick}-{press}.png'
        env = {k:v for k,v in os.environ.items() if not k.startswith(('RIVE_', 'BIND_VM'))}
        env['RIVE_FIXTURE'] = str(ROOT/f'rive-cpp/tests/unit_tests/assets/{asset}.riv')
        if press:
            env['RIVE_INPUTS'] = 'pointerdown:50,50@1'
        subprocess.run(['node',ROOT/'oracle/render_browser.mjs',backend,str(tick),path,
                        '512',board,*machine],env=env,check=True)
        refs.append(np.array(Image.open(path).convert('RGB'),int))
    a,b = refs
    host = np.array(im.resize((1024,512),Image.Resampling.BOX),int)[:,side*512:(side+1)*512]
    def gap(x,y):
        return np.abs(x-y).max(axis=2)
    wrong = ((gap(a,b)<=4) & (gap(host,a)>8) & (gap(host,b)>8)).sum()
    print(asset,tick,press,'consensus outliers',wrong)
    if wrong > (1500,3800)[side] or gap(host,a).mean() > 1:
        raise ValueError('window diverged from browser')
    if side and not np.array_equal(host[50,50],a[50,50]):
        raise ValueError('Click color')


initial = run(1)
idle = run(31)
down = run(31,True)
if idle.size not in ((1024,512),(2048,1024)) or initial.size != idle.size or down.size != idle.size:
    raise ValueError('requires a 1024 by 512 point window at 1x or 2x')
half = idle.width//2
start, end, pressed = map(np.asarray,(initial,idle,down))
if np.array_equal(start[:,:half],end[:,:half]):
    raise ValueError('Ball did not advance')
if not np.array_equal(end[:,:half],pressed[:,:half]):
    raise ValueError('Click changed Ball pixels')
if np.array_equal(end[:,half:],pressed[:,half:]):
    raise ValueError('pointer had no effect')
compare(initial,0,1)
compare(idle,0,16)
compare(idle,1,16)
compare(down,1,16,True)
