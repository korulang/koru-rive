"""Check that Coin's inner paint follows the skinned face and inset."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "oracle"))
sys.path.insert(0, str(ROOT / "gauntlet/rive-parity"))
import closer
import manifest_frames as frames


def check(spec):
    result = frames.measure(spec, frames.identity())
    if result["status"] != "compared":
        raise RuntimeError(result)
    misses = result["both_against_metal"]
    interior = closer.interior_3x3_count(frames.LIVE / spec["gate"])
    print("Coin tick", spec["tick"], "misses", misses, "interior", interior)
    # Regression budget for the two feather inputs. The scoreboard also
    # has an area limit, and fractional inset coverage is still separate.
    if misses > 50 or interior != 0:
        raise ValueError("Skinned inner feather differs from both browsers")


if __name__ == "__main__":
    manifest = json.loads(Path(frames.browsers.MANIFEST).read_text())
    coin, = (s for s in manifest if s["gate"] == "coin")
    with TemporaryDirectory() as tmp:
        frames.LIVE = Path(tmp)
        frames.prepare(frames.LIVE)
        # Vertical advances, but the joystick keeps the same skinned pose.
        for tick in (1, 10):
            check(dict(coin, tick=tick, browser_version="2.37.0"))
