"""Draw one PNG as a full-size quad and a 4:1 minified mesh in both orders."""
from io import BytesIO
from pathlib import Path
from struct import pack
import sys
from tempfile import TemporaryDirectory

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import manifest_frames as frames


def varuint(value):
    if value < 128:
        return bytes([value])
    return bytes([128 | (value & 127)]) + varuint(value >> 7)


def number(key, value):
    return varuint(key) + pack("<f", value)


def blob(key, data):
    return varuint(key) + varuint(len(data)) + data


def grid():
    image = Image.new("RGBA", (64, 64))
    image.putdata([(255 if x % 4 == 0 else 0, 255 if y % 4 == 0 else 0, 128, 255)
                   for y in range(64) for x in range(64)])
    return image


def fixture(mesh_first):
    png = BytesIO()
    grid().save(png, format="PNG")
    asset = b"\x69" + blob(203, b"grid.png") + number(207, 64) + number(208, 64) + b"\0"
    contents = b"\x6a" + blob(212, png.getvalue()) + b"\0"
    board = b"\x01" + number(7, 128) + number(8, 64) + blob(4, b"Main") + b"\0"
    items = []

    def add(kind, parent, props):
        items.append(varuint(kind) + b"\x05" + varuint(parent) + props + b"\0")
        return len(items)

    bone = add(41, 0, b"")  # Identity bone for the mesh.
    # Rive paints the siblings in reverse order. Both use asset zero.
    for mesh in (not mesh_first, mesh_first):
        pos = number(13, 96 if mesh else 32) + number(14, 32)
        image = add(100, 0, pos + varuint(206) + b"\0")
        if mesh:
            parent = add(109, image, blob(223, bytes([0, 1, 2, 0, 2, 3])))
            skin = add(43, parent, number(108, 96) + number(109, 32))
            add(44, skin, varuint(95) + varuint(bone))
            for u, v in [(0, 0), (1, 0), (1, 1), (0, 1)]:
                point = number(24, 16*u - 8) + number(25, 16*v - 8)
                vertex = add(108, parent, point + number(215, u) + number(216, v))
                add(45, vertex, varuint(102) + varuint(255) + varuint(103) + varuint(1))
    return b"RIVE\x07\0\x01\0\x17\0" + asset + contents + board + b"".join(items)


def check(path):
    with Image.open(path) as image:
        actual = image.convert("RGBA")
    if actual.crop((0, 0, 64, 64)).tobytes() != grid().tobytes():
        raise AssertionError("The ordinary quad changed")
    # One in four rows and columns is bright. Level zero misses both stripes.
    mesh = actual.crop((88, 24, 104, 40))
    # WebGL truncates 63.75 to 63 and Canvas rounds it to 64.
    red, green, blue, alpha = mesh.getextrema()
    if not (63 <= red[0] <= red[1] <= 64 and 63 <= green[0] <= green[1] <= 64
            and blue == (128, 128) and alpha == (255, 255)):
        raise AssertionError("The mesh did not sample the 4x4 average")
    if actual.getchannel("A").histogram()[255] != 64*64 + 16*16:
        raise AssertionError("Unexpected coverage outside the mesh and quad")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        frames.prepare(tmp)
        frames.sb.CACHE = tmp
        frames.sb.COMPILE_TIMES = str(frames.work / "times.json")
        for first in ("quad", "mesh"):
            asset = Path(tmp) / (first + ".riv")
            asset.write_bytes(fixture(first == "mesh"))
            spec = dict(riv=str(asset), ab="Main", w=128, h=64, mesh=True, tick=1)
            images, stats = frames.sb.build_frames(
                spec, first, workdir=str(frames.work), frame_count=2, all_frames=True)
            if not images:
                raise RuntimeError(stats)
            for image in images:
                check(image)
