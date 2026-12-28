"""Lower the static path subset emitted by scene_svg.zig to a Koru flow."""
import math
import re
import sys
from xml.etree import ElementTree as ET

SVG = "{http://www.w3.org/2000/svg}"
COMMANDS = {
    "M": ("path.move", ("x", "y")),
    "L": ("path.line", ("x", "y")),
    "C": ("path.cubic", ("c1x", "c1y", "c2x", "c2y", "x", "y")),
    "Z": ("path.close", ()),
}


def number(token):
    if not re.fullmatch(r"-?[0-9]+(?:\.[0-9]+)?", token):
        raise ValueError(f"unsupported number {token!r}")
    value = float(token)
    if not math.isfinite(value):
        raise ValueError("nonfinite number")
    return value


def verb(name, **args):
    operands = "".join(f", {key}: {value}" for key, value in args.items())
    return f"{name}(f: 0{operands})"


def check(node, *allowed):
    extra = node.attrib.keys() - set(allowed)
    if extra or (node.text or "").strip() or (node.tail or "").strip():
        raise ValueError(f"unsupported attributes {extra} or text on {node.tag}")


def path(node):
    check(node, "d", "fill", "fill-opacity")
    if len(node):
        raise ValueError("unexpected path children")
    rgb = re.fullmatch(r"rgb\(([0-9]+),([0-9]+),([0-9]+)\)", node.get("fill", ""))
    alpha = number(node.get("fill-opacity", "1"))
    if not rgb or max(map(int, rgb.groups())) > 255 or not 0 <= alpha <= 1:
        raise ValueError("expected solid rgb() and unit fill-opacity")
    tokens = node.get("d", "").split()
    if not tokens or tokens[0] != "M":
        raise ValueError("expected absolute moveto")
    i = 0
    while i < len(tokens):
        command = tokens[i]
        if command not in COMMANDS:
            raise ValueError(f"unsupported path command {command!r}")
        name, keys = COMMANDS[command]
        i += 1
        values = map(number, tokens[i:i + len(keys)])
        yield verb(name, **dict(zip(keys, values, strict=True)))
        i += len(keys)
    r, g, b = (int(channel) / 255 for channel in rgb.groups())
    yield verb("draw.fill", r=r, g=g, b=b, a=alpha)


def children(parent):
    for node in parent:
        if node.tag == SVG + "path":
            yield from path(node)
        elif node.tag == SVG + "g":
            check(node, "transform")
            matrix = re.fullmatch(r"matrix\(([^()]*)\)", node.get("transform", ""))
            if not matrix:
                raise ValueError("expected group matrix")
            # SVG's sixth coefficient is named g in transform.push (f is frame).
            values = map(number, matrix[1].split())
            yield verb("transform.push", **dict(zip("abcdeg", values, strict=True)))
            yield from children(node)
            yield verb("transform.pop")
        else:
            raise ValueError(f"unsupported element {node.tag}")


def lower(root):
    if root.tag != SVG + "svg":
        raise ValueError("expected SVG root")
    check(root, "width", "height", "viewBox", "stroke-miterlimit")
    w, h = (number(root.get(key, "")) for key in ("width", "height"))
    if not all(n.is_integer() and 1 <= n <= 8192 for n in (w, h)):
        raise ValueError("expected integer viewport in 1..8192")
    if list(map(number, root.get("viewBox", "").split())) != [0, 0, w, h]:
        raise ValueError("expected 1:1 viewBox")
    calls = [verb("frame.begin", width=w, height=h), *children(root), verb("frame.flush")]
    return "~" + " |> ".join(calls) + "\n"


if __name__ == "__main__":
    print(lower(ET.parse(sys.argv[1]).getroot()), end="")
