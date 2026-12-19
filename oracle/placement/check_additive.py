"""Verify the full additive ramp. Canvas only distinguishes zero from nonzero."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'oracle'))
from comparison import pairwise
import scoreboard as sb


def verify(frames):
    # In the overlap the source blue has red=17, over a red destination
    # with red=255. Every unit of additiveAmount adds one level until saturation.
    if len(frames) != 32:
        raise ValueError('expected entry, a full second and one held tick')
    worst = 0
    canvas_gap = 0
    for i, frame in enumerate(frames):
        images = []
        for path in frame:
            with Image.open(path) as image:
                if image.size != (500, 500):
                    raise ValueError('wrong frame size')
                images.append(np.asarray(image.convert('RGBA'), dtype=np.int16))
        c, g, k = images
        amount = min(255, (i*255+15)//30)
        expected = min(255, 17+amount)
        for player, image in (('WebGL2', g), ('Metal', k)):
            if abs(int(image[110, 250, 0]) - expected) > 1:
                raise ValueError(f'{player} tick {i+1} expected red {expected}, got {image[110,250,0]}')
        if c[110, 250, 0] != (255 if i else 17):
            raise ValueError(f'Canvas behavior changed at tick {i+1}')
        error = int(np.abs(g-k).max())
        if error > 2:
            raise ValueError(f'Metal vs WebGL2 tick {i+1} max channel error {error}')
        worst = max(worst, error)
        canvas_gap = max(canvas_gap, int((np.abs(c-k).max(axis=2) > 16).sum()))
    return dict(ticks=len(frames), webgl_max_channel_error=worst, canvas_peak_pixels_gt16=canvas_gap)


def main():
    spec, = [s for s in json.loads((ROOT / 'oracle/scoreboard_manifest.json').read_text())
             if s['gate'] == 'additive_blendmode_test']
    if spec.get('browser_version') != '2.57.0':
        raise ValueError('review both references before changing players')
    with TemporaryDirectory() as tmp:
        work = Path(tmp)
        config = json.loads((ROOT / 'koru.json').read_text())
        config['paths'] = {k: str((ROOT / v).resolve()) for k, v in config['paths'].items()}
        (work / 'koru.json').write_text(json.dumps(config))
        (work / 'rive').symlink_to(ROOT / 'rive')
        sb.CACHE = tmp
        scenes = pairwise.capture_browsers([spec], work, None, ticks=32)
        results = verify(scenes[0]['sequences']['Default'])
        scenes[0]['note'] = ('Blue ramps from source-over to full additive in one second. '
                             'Canvas switches to full additive at tick two. WebGL2 scales the amount.')
        manifest = work / 'captures.json'
        manifest.write_text(json.dumps(scenes))
        output = ROOT / 'oracle/live/additive.html'
        output.parent.mkdir(exist_ok=True)
        pairwise.build(manifest, output, players=pairwise.BROWSERS)
        print(results, output)


if __name__ == '__main__':
    main()
