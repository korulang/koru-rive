"""Compare text wrapping, placement and inline paint changes with the live Rive recorder.

Run python3 oracle/check_zero_width_space.py --binary /path/to/corpusdump
after building oracle/dump. The unbound fixture normally displays "---".
"""
import argparse
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from check_work_area import ASSETS, HERE, check


def layout_cases(source):
    """Change only authored Text and TextStyle properties in the 500px board."""
    def prop(key, value):
        # These keys are two-byte varuints in the Rive schema.
        data = struct.pack("<f", value) if key in (274, 285, 286, 370, 390) else bytes([value])
        return bytes([128 | (key & 127), key >> 7]) + data

    box = prop(284, 2) + prop(285, 200) + prop(286, 100)
    font = prop(274, 20) + prop(279, 0)
    run = b"\x8c\x02\x03---\x00"
    for field in (box, font, run):
        if source.count(field) != 1:
            raise ValueError(f"expected one fixture field {field.hex()}")

    def make(text, *, sizing=2, height=100, align=0, vertical=0, overflow=0,
             line_height=None, spacing=None, wrap=0):
        bounds = (prop(284, sizing) + prop(285, 200) + prop(286, height)
                  + prop(281, align) + prop(685, vertical)
                  + prop(287, overflow) + prop(683, wrap))
        style = font
        if line_height is not None:
            style += prop(370, line_height)
        if spacing is not None:
            style += prop(390, spacing)
        encoded = text.encode()
        value = b"\x8c\x02" + bytes([len(encoded)]) + encoded + b"\x00"
        return source.replace(box, bounds).replace(font, style).replace(run, value)

    digits = "1234567890" * 2
    yield "auto_height", make(digits, sizing=1, height=0)
    yield "visible_overflow", make(digits, height=26)
    yield "no_wrap", make(digits, wrap=1)
    yield "line_height", make("123\n456", line_height=40)
    yield "letter_spacing", make("123456", spacing=4)
    yield "space_advance", make("12 34", spacing=4)
    yield "center", make("12345\n123", align=2)
    yield "right", make("12345\n123", align=1)
    yield "wrapped_center", make("12345 67890 12345 67890", align=2)
    yield "middle", make("12345\n123", vertical=2)
    yield "bottom", make("12345\n123", vertical=1)
    yield "hidden", make("123\n456", height=25, overflow=1)
    yield "ellipsis", make("123\n456", height=25, overflow=3)
    yield "no_wrap_ellipsis", make(digits, wrap=1, overflow=3)


def cases():
    source = (ASSETS / "zero_width_space_line_break.riv").read_bytes()
    yield from layout_cases(source)
    # TextValueRun.text (268), one-byte length and the original UTF-8 run.
    original = b"\x8c\x02\x03---\x00"
    if source.count(original) != 1:
        raise ValueError("expected one placeholder text run")
    for name, text in (
        ("unbroken", "12345678901234567890"),
        ("soft", "1234567890\u200b1234567890"),
        ("hard", "1234567890\n1234567890"),
        ("fits", "12345\u200b67890"),
    ):
        run = text.encode()
        replacement = b"\x8c\x02" + bytes([len(run)]) + run + b"\x00"
        yield name, source.replace(original, replacement)

    # Keep both runs and their distinct paints. Isolate pen placement from
    # variable font outlines and origin measurement in the original fixture.
    listener = (ASSETS / "text_listener_simpler.riv").read_bytes()
    center = b"\xee\x02" + struct.pack("<f", 0.5) + b"\xef\x02" + struct.pack("<f", 0.5)
    if listener.count(center) != 1:
        raise ValueError("expected one centered text origin")
    listener = listener.replace(center, b"")

    def axis(value):
        return b"\xa0\x02" + struct.pack("<f", value)

    for authored, default in ((200, 400), (500, 400), (-10, 0)):
        if listener.count(axis(authored)) != 1:
            raise ValueError(f"expected one variation axis at {authored}")
        listener = listener.replace(axis(authored), axis(default))
    yield "inline_paints", listener


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--reference", type=Path, default=HERE / "dump")
    args = parser.parse_args()
    passed = True
    with TemporaryDirectory() as tmp:
        for name, data in cases():
            fixture = Path(tmp) / (name + ".riv")
            fixture.write_bytes(data)
            recording = subprocess.check_output(
                [args.reference.resolve(), fixture], text=True, timeout=60)
            output = Path(tmp) / "frame_dump.txt"
            with output.open("wb") as stream:
                subprocess.run([args.binary.resolve(), fixture], stdout=stream,
                               stderr=subprocess.STDOUT, check=True, timeout=180)
            passed &= check(output, name, recording)
    return int(not passed)


if __name__ == "__main__":
    raise SystemExit(main())
