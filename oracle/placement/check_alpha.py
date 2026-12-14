"""Compare one authored Rive layer with three native models and three captures."""
import argparse
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent), str(HERE.parents[1] / "console")]
import backend_consensus as backend
from cellify import read_bmp

POINT = (300, 300)


def check(frame, testing):
    sys.path[:0] = [str(testing / "scripts"), str(testing)]
    from differential import Experiment, observations
    from examples.coverage.check import build_programs

    spec, = (row for row in json.loads(Path(backend.MANIFEST).read_text()) if row["gate"] == "cdo")
    if (spec["ab"], spec["tick"], spec["w"], spec["h"]) != ("child", 1, 786, 786):
        raise ValueError("expected the isolated child at tick 1, 786x786")
    asset = Path(backend.sb.resolve_riv(spec["riv"]))
    color = bytes.fromhex("0035eb80")
    if asset.read_bytes().count(color) != 1:
        raise ValueError("fixture must contain one 0x80eb3500 paint")
    alpha = color[-1]

    def capture(path):
        def sample(events):
            # A saved frame is evidence for this single draw only.
            if events != [alpha]:
                raise ValueError("no capture for this history")
            if path.suffix == ".bmp":
                w, h, rows = read_bmp(path)
                image = Image.frombytes("RGBA", (w, h), b"".join(rows), "raw", "BGRA")
            else:
                with Image.open(path) as source:
                    image = source.convert("RGBA")
            if image.size != (786, 786):
                raise ValueError(f"unexpected dimensions for {path}")
            r, g, b, a = image.getpixel(POINT)
            if (r, g, b) not in ((235, 53, 0), (235, 54, 0)):
                raise ValueError(f"sample is outside the orange ellipse in {path}")
            return [a]
        return sample

    with TemporaryDirectory() as tmp:
        programs = build_programs(Path(tmp))
        participants = {name: (lambda events, p=path, n=name: observations(p, events, n))
                        for name, path in programs.items()}
        participants["Metal"] = capture(frame)
        for mod in backend.MODS:
            path = backend.render(spec, mod, cache=tmp)
            if path is None:
                raise ValueError(f"{mod} capture failed")
            participants[mod] = capture(Path(path))
        experiment = Experiment("child ellipse alpha", participants)
        result = experiment.run([alpha])
        result.update(asset=asset.name, artboard=spec["ab"], tick=spec["tick"],
                      xy=POINT, authored_alpha=alpha)
        print(json.dumps(result))
        return {"match": 0, "mismatch": 1, "inconclusive": 3}[result["status"]]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("frame", type=Path)
    parser.add_argument("--testing", type=Path, default=HERE.parents[2] / "koru-testing")
    args = parser.parse_args()
    sys.exit(check(args.frame, args.testing.resolve()))
