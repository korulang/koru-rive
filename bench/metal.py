"""Time completed Metal frames. Pass native executable and folder of ReleaseFast
bench-frames binaries named for each fixture. Writes raw microseconds to stdout.
"""
import json
import re
import statistics
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT/'rive-cpp/tests/unit_tests/assets'
TAGS = ('ball_test', 'quantize_test', 'stacked_path_effects', 'off_road_car')
COUNT, WARM, PAIRS = 70, 10, 12


def measure(command, **flags):
    result = subprocess.run(command, env=dict(HOME=str(Path.home()), PATH='/usr/bin:/bin', **flags),
                            capture_output=True, text=True, timeout=90)
    times = re.findall(r'total_us=([\d.]+)', result.stdout + result.stderr)
    if result.returncode or len(times) != COUNT:
        raise RuntimeError(f'{command} failed or incomplete\n{result.stderr[-1000:]}')
    return list(map(float, times))


def main(native, folder):
    data = {}
    for tag in TAGS:
        runners = {
            'Rive': lambda: measure([native, ASSETS/f'{tag}.riv', str(COUNT)]),
            'Koru': lambda: measure([folder/tag], SPIKE3_FRAME_COUNT=str(COUNT),
                                    SPIKE3_FRAME_DT=repr(1/30), SPIKE3_WAIT='frame',
                                    SPIKE3_READBACK='frame', SPIKE3_BENCH='1'),
        }
        runs = data[tag] = {key: [] for key in runners}
        for i in range(PAIRS):
            for key in (list(runners) if i%2 == 0 else list(reversed(runners))):
                runs[key].append(runners[key]())
        totals = [[sum(row[WARM:])/1000 for row in rows] for rows in runs.values()]
        print(tag, 'median ms per batch', *map(statistics.median, totals),
              'Koru wins', sum(k < r for r,k in zip(*totals)), file=sys.stderr, flush=True)
    json.dump(dict(warmup=WARM, frames=COUNT-WARM, runs_us=data), sys.stdout)


if __name__ == '__main__':
    main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
