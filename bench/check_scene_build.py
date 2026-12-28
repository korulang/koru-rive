"""Run against a prepared optimized workspace. The input path stays fixed."""
from pathlib import Path
import hashlib
import subprocess
import sys
import tempfile
import time

from check_tiles import CASES
from check_sw import ROOT, SANDBOX

# Archived SW/Metal entry frames and the edited Echo ReleaseFast frame.
EXPECTED = {
    'ball_test': 'e4286cb554e2fbbfc8665b0bdeee9ef59c2a486dc92bb864e20a852255930327',
    'click_event': '06efb242a72f68585622d094d637b537d378c3df1a675651258160785c7c0e6a',
    'gradients': '3e277984d9d8aa6ff504d698bffce790e441e0c26cdd7cb67b96a732cf2466ff',
    'hello_world': '93b6b4b0403845397c5398842540fc320665b7268af249395b5aa0a419152d4e',
    'trim_path_linear': '8a1ccbf07ac2f24a8a013f6285af4d4e13e377872fd7ab396874e4c9012d7b33',
    'echo_show_demo': '7fa79e69a993d877e422b2aa99a8591dc7d6c2c99c06084f09f0aba90ea0e74c',
    'edited': 'f8cc61def7bb565493a9b730504b89af45b56d9018fc2513b7e4c5ab65803c76',
}


def check(work, tmp, name):
    asset, board, (w,h) = CASES['echo_show_demo' if name == 'edited' else name]
    data = asset.read_bytes()
    if name == 'edited':
        black = bytes.fromhex('25000000ff')
        if data.count(black) != 33:
            raise ValueError('Echo fixture changed')
        data = data.replace(black, bytes.fromhex('252060ffff'))
    path = tmp/'input.riv'
    path.write_bytes(data)
    start = time.monotonic()
    subprocess.run([sys.executable, ROOT/'bench/scene_build.py', work, path, board,
                    str(w), str(h), '--optimize-backend'],check=True)
    duration = time.monotonic()-start
    frame = tmp/'spike3.rgba'
    frame.unlink(missing_ok=True)
    subprocess.run([*SANDBOX,work/'zig-out/bin/output'],cwd=tmp,env={},check=True)
    sha = hashlib.sha256(frame.read_bytes()).hexdigest()
    if sha != EXPECTED[name]:
        raise ValueError((name,sha))
    print(name, f'{duration:.3f}s', 'identical', flush=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as tmp:
        for name in [*EXPECTED,'echo_show_demo','echo_show_demo']:
            check(Path(sys.argv[1]).resolve(),Path(tmp),name)
