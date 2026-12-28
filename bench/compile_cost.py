"""Time sequential tiles builds in a fresh local workspace, then repeat."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

root = Path(__file__).resolve().parents[1]
work = Path(sys.argv[1]).resolve()
work.mkdir()
for name in ('rive', 'skin', 'trim'):
    (work/name).symlink_to(root/name)
shutil.copytree(root/'spike3', work/'spike3')
shutil.copy(root/'bench-gate.kz', work)
src = work/'spike3/index.kz'
code = src.read_text()
for marker, label in [('const dec = core.decode(allocator, bytes)', 'decode'),
                      ('core.validateDrawableBlends(&dec)', 'lower')]:
    assert code.count(marker) == 1
    code = code.replace(marker, 'std.debug.print("COST '+label+'\\n", .{});\n    '+marker)
src.write_text(code)
paths = dict(kr=str(work), std=str(root.parent/'koru/koru_std'), oshun=str(root.parent/'oshun'), libs=str(root.parent/'oshun'))
(work/'koru.json').write_text(json.dumps(dict(name='cost',version='0.1.0',paths=paths)))
cases = [('echo_show_demo','Main_Artboard',1024,884), ('ball_test','Artboard',500,500)]
if '--ball-first' in sys.argv:
    cases.reverse()
for name, board, w, h in cases*2:
    env = {k:v for k,v in os.environ.items() if not k.startswith(('SPIKE3_', 'RIVE_'))}
    env.update(SPIKE3_RIV=str(root/'rive-cpp/tests/unit_tests/assets'/f'{name}.riv'),
               SPIKE3_AB=board, SPIKE3_FB_W=str(w), SPIKE3_FB_H=str(h),
               SPIKE3_NOVMC='1', SPIKE3_ROOT_PLAYBACK='autoplay')
    print(name,flush=True)
    start = time.perf_counter()
    with subprocess.Popen(['koruc','build','bench-gate.kz','--build=tiles','-O','ReleaseFast','-o',work/name],
                          cwd=work,env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True) as p:
        for line in p.stdout:
            print(f'{time.perf_counter()-start:.6f}',line.rstrip(),flush=True)
        if p.wait():
            raise SystemExit(p.returncode)
    print('total',time.perf_counter()-start,flush=True)
