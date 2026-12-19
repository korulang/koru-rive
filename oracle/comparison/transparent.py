"""Ball Agent on transparent Metal, Canvas and WebGL2 surfaces."""
from pathlib import Path
import shutil
import subprocess

import numpy as np
from PIL import Image

from . import feather, pairwise

TICKS = 120


def reference(asset):
    # Only for the SHA-checked revision in feather.prepare. The two adjacent
    # root fills (type 20, parent 0) get ShapePaint.isVisible(41) = false.
    # Artboard defaults to clip=true in Rive. Disable its bounds clip (196)
    # for the padded viewport. The independent circular wave clip stays on.
    data = asset.read_bytes()
    fills = bytes.fromhex('14 05 00 00') * 2
    root = b'\x04\x08Artboard\x00'
    if data.count(fills) != 1 or data.count(root) != 1:
        raise ValueError('Unexpected Ball Agent object layout')
    data = data.replace(fills, bytes.fromhex('14 05 00 29 00 00') * 2)
    data = data.replace(root, root[:-1] + bytes.fromhex('c4 01 00 00'))
    path = asset.with_name('transparent-reference.riv')
    path.write_bytes(data)
    return path


def capture(work, output):
    spec = feather.prepare(work)
    # Contain at the original half scale, plus 75 px each side vertically.
    spec.update(gate='ball_agent_alpha', transparent=True, h=600)
    scenes = pairwise.capture_browsers([spec], work, None, ticks=TICKS,
                                     browser_fixture=reference(Path(spec['riv'])))
    frames = scenes[0]['sequences']['Default']
    check(frames)
    report(frames, output)


def pixels(path):
    with Image.open(path) as im:
        if im.size != (800, 600) or im.mode != 'RGBA':
            raise ValueError(f'Expected 800 × 600 RGBA from {path}')
        return np.asarray(im.convert('RGBa'), dtype=np.int16)


def check(frames):
    if len(frames) != TICKS:
        raise ValueError('Incomplete alpha capture')
    worst = np.zeros((2, 3))
    for tick, frame in enumerate(frames, 1):
        canvas, webgl, koru = map(pixels, frame)
        for image in (koru, canvas, webgl):
            alpha = image[:, :, 3]
            if (alpha[:8].any() or alpha[-8:].any() or alpha[:, :100].any()
                    or alpha[:, -100:].any() or not 60 < alpha[300, 400] < 240):
                raise ValueError(f'Expected clear margins and translucent body at tick {tick}')
        # A hard crop at the authored bounds can pass a full-frame average.
        if tick == TICKS and any(im[72, 404, 3] < 10 for im in (koru, canvas, webgl)):
            raise ValueError('Top of the moving halo is clipped')
        for i, ref in enumerate((canvas, webgl)):
            delta = koru - ref
            alpha_error = delta[:, :, 3]
            black = delta[:, :, :3]
            white = black - alpha_error[:, :, None]
            errors = [np.abs(alpha_error).mean(), np.abs(black).max(2).mean(),
                      np.abs(white).max(2).mean()]
            if max(errors) > 1 or np.percentile(np.abs(alpha_error), 99) > 20:
                raise ValueError(f'Alpha or composite mismatch at tick {tick} vs {frame[i]} {errors}')
            worst[i] = np.maximum(worst[i], errors)
    for name, row in zip(('Canvas', 'WebGL2'), worst):
        print(f'{name} worst mean errors · alpha {row[0]:.2f}, black {row[1]:.2f}, white {row[2]:.2f}')


def report(frames, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    assets = output.with_suffix('')
    assets.mkdir(exist_ok=True)
    for tick, row in enumerate(frames, 1):
        for source, path in zip(('canvas', 'webgl', 'metal'), row, strict=True):
            shutil.copyfile(path, assets / f'{source}-{tick}.png')
    # Use a local stock wallpaper. No screen capture or desktop permission.
    pictures = Path('/System/Library/Desktop Pictures')
    wallpaper = next((p for p in (pictures/'Sonoma.heic', pictures/'Mac Blue.heic',
                                  *pictures.glob('*.heic')) if p.is_file()), None)
    if wallpaper:
        subprocess.run(['sips', '-s', 'format', 'jpeg', '-Z', '1920', wallpaper,
                        '--out', assets/'wallpaper.jpg'], check=True, capture_output=True)
    template = Path(__file__).with_suffix('.html').read_text()
    output.write_text(template.replace('__ASSETS__', assets.name).replace('__TICKS__', str(len(frames))))
