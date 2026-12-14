"""Run a reset_phase bench-frames binary at both Metal sample counts."""

from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from reset_phase_probe import bounds, edge_profile, load, sb


def capture(binary, root, samples):
    folder = root / str(samples)
    folder.mkdir()
    env = sb._env(SPIKE3_MSAA=str(samples), SPIKE3_LIST_ROWS="1",
                  SPIKE3_FRAME_DT="0.0333333", SPIKE3_FRAME_COUNT="10",
                  SPIKE3_FRAME_DIR=str(folder), SPIKE3_READBACK="frame",
                  SPIKE3_OUT_BMP=str(folder / "out.bmp"))
    subprocess.run([binary], cwd=folder, env=env, check=True, timeout=120)
    return [load(folder / f"spike3-frame-{i}.bmp") for i in range(10)]


def check(binary):
    with TemporaryDirectory() as tmp:
        multi, single = (capture(binary, Path(tmp), n) for n in (4, 1))
    if bounds(multi[0])["x"] != [[16, 45], [78, 107], [140, 169]]:
        raise ValueError("expected reset_phase at the first advance")
    for i, (ref, frame) in enumerate(zip(multi, single, strict=True)):
        if ref.shape != (120, 180, 3) or ref.shape != frame.shape:
            raise ValueError(f"unexpected dimensions in frame {i}")
        # The neutral bars, background and pink fill survive in both modes.
        if set(np.unique(frame[..., 0])) != {61, 197, 204}:
            raise ValueError(f"unexpected single-sample colors in frame {i}")
        profile = edge_profile(ref, frame)
        if profile["max_off_edge"] or not profile["edge_over_16"]:
            raise ValueError(f"unexpected sampling difference in frame {i}: {profile}")
    print("10 frame pairs agree away from edges and differ at edges")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(strict=True))
