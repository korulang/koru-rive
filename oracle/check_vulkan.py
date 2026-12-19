#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["pillow", "numpy"]
# ///
"""Replay an exported Ball Agent pass bundle on one or more Vulkan drivers."""
import argparse
import hashlib
from html import escape
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image
from comparison.gpu import PASSES, ROOT, measure_pass

LIVE = ROOT / 'oracle/live/gpu'
# Raw target 5 modules from revision 55233, after the RSTB entry tables.
PIN = {
    'aura': '86f488921560e19bf0969621de6bdd2c238fb0ff3251a3e7444914b44e62d911',
    'burst': 'ed76e295a499d703ab030fa0720eb3a0f294c6d4bc33fedbb46162e541e07ac9',
    'particles': '26856751b045022050b8cde0a15eb71c2b7561fddaa4a267764adec468fe6ab5',
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=LIVE / 'replay')
    parser.add_argument('--icd', type=Path, action='append', help='Vulkan driver JSON, repeat to compare')
    args = parser.parse_args()
    LIVE.mkdir(exist_ok=True, parents=True)
    html = ['''<!doctype html><meta charset="utf-8"><title>Ball Agent · Vulkan</title>
    <style>body{background:#10151d;color:#ecf2f9;font:16px/1.5 system-ui;margin:4vw auto;width:92%;max-width:1300px}
    section{display:flex;gap:14px}article{flex:1;min-width:0}img{width:100%;border-radius:6px}
    strong{color:#ffab72}b{color:#83ecd9}small{color:#acbaca;display:block;margin-bottom:10px}</style>
    <h1>Ball Agent · Vulkan replay</h1><p>Isolated passes at tick 13, displayed over black.
    Mean error uses RGBA where either alpha exceeds 10. Peak error covers the full pass.</p>''']
    report = {}
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        exe = work / 'pass'
        sdk = os.getenv('VULKAN_SDK', '/usr/local' if sys.platform == 'darwin' else '/usr')
        subprocess.run(['zig', 'build-exe', f'-I{sdk}/include', f'-L{sdk}/lib', '-lc', '-lvulkan',
                        '--dep', 'gpu', '-Mroot=oracle/vulkan_pass.zig', '-Mgpu=rive/script_gpu.zig',
                        f'-femit-bin={exe}'], cwd=ROOT, check=True)
        for name, (w, h, size, *_) in PASSES.items():
            for ext in ('json', 'uniform', 'instances', 'spv'):
                shutil.copy(args.bundle / f'{name}.{ext}', work)
            if hashlib.sha256((work / f'{name}.spv').read_bytes()).hexdigest() != PIN[name]:
                raise ValueError(f'{name} SPIR-V revision mismatch')
            if (work / f'{name}.uniform').stat().st_size != size:
                raise ValueError(f'{name} uniform size mismatch')
            ref = np.fromfile(args.bundle / f'{name}.browser', 'u1').reshape(h, w, 4)
            Image.fromarray(ref[:, :, :3]).save(LIVE / f'{name}-browser.png')
            html.append(f'<h2>{name.title()}</h2><section><article>Chrome WebGPU<small>WGSL reference</small>'
                        f'<img src="{name}-browser.png"></article>')
            report[name] = []
            for index, icd in enumerate(args.icd or [None]):
                env = os.environ.copy()
                if icd:
                    env['VK_DRIVER_FILES'] = str(icd.resolve(strict=True))
                run = subprocess.run([exe, name], cwd=work, env=env, stderr=subprocess.PIPE,
                                     text=True, timeout=60)
                if run.returncode or 'Validation Error' in run.stderr:
                    raise RuntimeError(run.stderr)
                device = next(line.removeprefix('Vulkan draw on ') for line in run.stderr.splitlines()
                              if line.startswith('Vulkan draw on '))
                pixels = np.fromfile(work / f'{name}.vulkan', 'u1').reshape(h, w, 4)
                result = measure_pass(name, pixels, ref)
                report[name].append(dict(device=device, icd=icd.name if icd else None, **result))
                print(name, device, result)
                file = f'{name}-vk-{index}.png'
                Image.fromarray(pixels[:, :, :3]).save(LIVE / file)
                status = '<b>Pass</b>' if result['passed'] else '<strong>Mismatch</strong>'
                html.append(f"""<article>{escape(device)}<small>{status} · mean {result['mean']:.5f}
                            · peak {result['peak']}</small><img src="{file}"></article>""")
            html.append('</section>')
    (LIVE / 'vulkan.json').write_text(json.dumps(report, indent=2) + '\n')
    (LIVE / 'vulkan.html').write_text('\n'.join(html))
    print(LIVE / 'vulkan.html')
    if any(not r['passed'] for group in report.values() for r in group):
        raise SystemExit('Vulkan replay differs from Chrome. See vulkan.html.')


if __name__ == '__main__':
    main()
