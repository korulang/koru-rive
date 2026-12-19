"""Compare a non-drawing scripted layout's callbacks and its sibling's placement."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import manifest_frames as frames

PREFIX = '[Luau/DataGlobalProbeScript] '
TICKS = 4


def probe(trace):
    events = [line.removeprefix('log: ') for line in trace
              if line.removeprefix('log: ').startswith(PREFIX)]
    for i, phase in enumerate(('first-update', 'first-advance')):
        if (len(events) != 4 or
                not events[2*i].endswith(f' context={phase} Data=table ProbeChipVM=table new=function') or
                not events[2*i+1].endswith(f' constructor context={phase} ok=true result=userdata')):
            raise ValueError(f'missing, reordered or unsuccessful constructor probe: {events}')
    return events


def bounds(path):
    with Image.open(path) as image:
        rgb = np.asarray(image.convert('RGB'), dtype=np.int16)
    y, x = np.where(rgb[:, :, 2] - rgb[:, :, 0] > 100)
    if not len(x):
        raise ValueError(f'no blue foreground in {path}')
    return np.array([x.min(), y.min(), x.max(), y.max()])


def main():
    sb = frames.sb
    spec, = [s for s in json.loads(Path(frames.browsers.MANIFEST).read_text())
             if s['gate'] == 'data_global_repro']
    with TemporaryDirectory() as base:
        frames.prepare(base)
        sb.CACHE = base
        sb.COMPILE_TIMES = str(Path(base) / 'times.json')
        native, stats = sb.build_frames(spec, spec['gate'], workdir=str(frames.work),
                                        all_frames=True, frame_count=TICKS)
        if not native:
            raise ValueError(stats['error'])
        events = probe(stats['trace'].splitlines())
        refs = []
        for mod in frames.browsers.MODS:
            series = Path(base) / mod
            series.mkdir()
            env = frames.browsers.spec_env(spec)
            env.update(RIVE_DEBUG='1', RIVE_BROWSER_SERIES=str(series))
            result = sb.run(['node', 'render_browser.mjs', mod, str(TICKS), str(series / 'end.png'),
                             f"{spec['w']}x{spec['h']}", spec['ab'], spec['sm']], cwd=sb.ORACLE, env=env)
            result.check_returncode()
            if probe(json.loads(result.stdout)['errors']) != events:
                raise ValueError(f'{mod} script output differs from native')
            refs.append(series)
        for tick, path in enumerate(native, 1):
            images = [folder / f'tick-{tick}.png' for folder in refs] + [path]
            boxes = np.stack([bounds(p) for p in images])
            if np.ptp(boxes, axis=0).max() > 1:
                raise ValueError(f'foreground moved at tick {tick}: {boxes}')
            row = frames.compare(images, (spec['w'], spec['h']))
            print(tick, boxes.tolist(), row)
            if row['both_against_metal'] > 0.001 * spec['w'] * spec['h']:
                raise ValueError('disagreement exceeds 0.1% of the artboard')
        print(*events, sep='\n')


if __name__ == '__main__':
    main()
