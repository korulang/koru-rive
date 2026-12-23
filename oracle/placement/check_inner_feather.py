"""Check inner-fill path lifetime against Canvas and WebGL on a 192×64 board."""
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

from check_strokes import metal
from check_trim import backend, read


def fixture():
    def number(key, value):
        return bytes([key]) + pack("<f", value)

    board = b"RIVE\x07\0\x01\0\x17\0\x01" + number(7, 192) + number(8, 64) + b"\x04\x04Main\0"
    objects = []

    def add(kind, parent, props=b""):
        objects.append(kind + bytes([5, parent]) + props + b"\0")
        return len(objects)

    def shape(x):
        return add(b"\x03", 0, number(13, x) + number(14, 32))

    def paint(parent, color, *, hidden=False, stroke=False, inner=False):
        props = number(47, 6) if stroke else bytes([41, 0]) if hidden else b""
        slot = add(b"\x18" if stroke else b"\x14", parent, props)
        add(b"\x12", slot, b"\x25" + pack("<I", color))
        if inner:
            # Feather 533, strength 749 = 0, inner 752 = true.
            add(b"\x95\x04", slot, bytes.fromhex("ed 05 00 00 00 00 f0 05 01"))

    # Reverse drawable order. A leftover rectangle from the middle shape
    # would be painted cyan under this shape's transform, bridging the gap.
    left = shape(32)
    for x in (-16, 16):
        add(b"\x07", left, number(13, x) + number(20, 12) + number(21, 24))
    paint(left, 0xff00ffff)

    for x in (96, 160):
        box = shape(x)
        add(b"\x07", box, number(20, 48) + number(21, 40))
        paint(box, 0xff00ff00)
        paint(box, 0xff000000, inner=True)
        paint(box, 0xffff0000, hidden=True)
        paint(box, 0x00ff0000)
        if x == 160:
            paint(box, 0xff000000, inner=True)
            paint(box, 0xffffffff, stroke=True)
    return board + b"".join(objects)


def check(path):
    image = read(path, (192, 64))
    for x, y, rgb in [
        (32, 32, (0, 0, 0)), (16, 32, (0, 255, 255)), (48, 32, (0, 255, 255)),
        (96, 32, (0, 255, 0)), (160, 32, (0, 255, 0)), (160, 12, (255, 255, 255)),
    ]:
        if (image[y-1:y+2, x-1:x+2] != rgb).any():
            raise ValueError(f"{path} expected {rgb} around {(x, y)}, got {image[y, x]}")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        asset = work / "inner_feather.riv"
        asset.write_bytes(fixture())
        spec = dict(gate=asset.stem, riv=str(asset), ab="Main", w=192, h=64, tick=1)
        for mod in ("rive_canvas", "rive_webgl"):
            path = backend.render(spec, mod, cache=tmp)
            if path is None:
                raise ValueError(f"{mod} capture failed")
            check(path)
        check(metal(work, spec))
        print("Compound gap and later stroke match Canvas and WebGL")
