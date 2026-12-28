"""Check SVG and recorder entry poses, then compare ball motion with Canvas and WebGL.

Run with Python, Pillow and numpy. Builds in a private directory so a previous
spike3.svg or recorder output cannot satisfy a failed compilation.
"""
from decimal import Decimal
import json
import os
from pathlib import Path
import subprocess
import tempfile
from xml.etree import ElementTree

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
BALL = ROOT / "rive-cpp/tests/unit_tests/assets/ball_test.riv"
COUNT = 32  # dt=0, one 30-tick period and the first sample after wrap


def setup(work):
    config = json.loads((ROOT / "koru.json").read_text())
    config["paths"] = {k: str((ROOT / v).resolve()) for k, v in config["paths"].items()}
    (work / "koru.json").write_text(json.dumps(config))
    (work / "rive").symlink_to(ROOT / "rive", target_is_directory=True)


def compile_scene(work, fixture, artboard, driver, autoplay=False):
    (work / "linkage.kz").write_text(driver)
    (work / "spike3.svg").unlink(missing_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_") and k != "RIVE_INPUTS"}
    env.update(SPIKE3_RIV=str(fixture), SPIKE3_AB=artboard, SPIKE3_FRAME_DIR=str(work))
    if autoplay:
        env["SPIKE3_ROOT_PLAYBACK"] = "autoplay"
    exe = work / "record"
    subprocess.run(["koruc", "build", "linkage.kz", "--build=recorder",
                    "-O", "ReleaseFast", "-o", exe], env=env, cwd=work, check=True)
    return exe, env, ElementTree.parse(work / "spike3.svg")


def check_entry(work, name, board, autoplay=False):
    fixture = ROOT / "fixtures/gradients/gradients.riv" if name == "gradients" else BALL.with_name(name + ".riv")
    exe, env, svg = compile_scene(work, fixture, board,
                                  (ROOT / "bench-gate.kz").read_text(), autoplay)
    out = work / (name + ".jsonl")
    subprocess.run([exe], cwd=work, env=dict(env, SPIKE3_OUT_REC=str(out)), check=True)
    ops = [json.loads(line) for line in out.read_text().splitlines()]
    paths = [path for group in svg.findall(".//{*}g") for path in group.findall("{*}path")]
    if name == "gradients":
        draws = [op["op"] for op in ops if op["op"].startswith("draw.")]
        if draws != ["draw.strokeGradient", "draw.fillAngularGradient",
                     "draw.fillGradient", "draw.fillGradient"]:
            raise ValueError(f"incorrect gradient stream {draws}")
        # The angular paint has no SVG equivalent but retains its ordinal.
        defs = svg.find("{*}defs")
        ids = [(node.get("id"), node.tag.split("}")[-1]) for node in defs]
        if ids != [("g0", "linearGradient"), ("g2", "radialGradient"), ("g3", "linearGradient")]:
            raise ValueError(f"incorrect gradient definitions {ids}")
        refs = [p.get("stroke", p.get("fill")) for p in paths]
        if refs != ["url(#g0)", "url(#g2)", "url(#g3)"]:
            raise ValueError(f"incorrect gradient references {refs}")
    elif name == "echo_show_demo":
        # The first screen clip is in world coordinates, outside the
        # transformed group. It ends at the top of the speaker grille.
        screen = svg.find("{*}g[@clip-path]")
        if screen is None:
            raise ValueError("missing screen clip")
        ref = screen.get("clip-path")
        contour = svg.find(f".//{{*}}clipPath[@id='{ref[5:-1]}']/{{*}}path")
        if contour is None or not contour.get("d").startswith("M 842.194 452.73206"):
            raise ValueError("incorrect world-space screen clip")
        if autoplay:
            # The local moon clip survives the pop of its temporary
            # transform. Its paint lives under a different transform.
            moon, = [g for g in svg.findall(".//{*}g[@clip-path]")
                     if any(p.get("d").startswith("M -1.2228903 ")
                            for p in g.findall("./{*}g/{*}path"))]
            clip_id = moon.get("clip-path")[5:-1]
            clip = svg.find(f".//{{*}}clipPath[@id='{clip_id}']/{{*}}path")
            if clip is None or not clip.get("d").startswith("M 500.62592 215.31233"):
                raise ValueError("incorrect world-space moon clip")
        image, = svg.findall(".//{*}image")
        draw, = [op for op in ops if op["op"] == "draw.image"]
        placement = tuple(float(image.get(k, "0")) for k in ("x", "y", "width", "height", "opacity"))
        expected = (-draw["ox"] * draw["w"], -draw["oy"] * draw["h"], draw["w"], draw["h"], draw["o"])
        if placement != expected or placement != (-511, -445, 1022, 890, 1):
            raise ValueError(f"incorrect background image placement {placement}")
        # The shadow and its sibling reuse one contour across pop/push.
        if any(not path.get("d") for path in paths):
            raise ValueError("transform change dropped painted geometry")
        first = next(i for i, op in enumerate(ops)
                     if op["op"] == "path.move" and (op["x"], op["y"]) == (1.635, 2.66))
        pushes = [op["m"] for op in ops[first:] if op["op"] == "transform.push"][:2]
        groups = [g for g in svg.findall(".//{*}g") if g.find("{*}path") is not None
                  and g.find("{*}path").get("d").startswith("M 1.635 ")]
        shadow, paint = groups[:2]
        if shadow.find("{*}path").get("d") != paint.find("{*}path").get("d"):
            raise ValueError("shadow geometry differs from sibling")
        for group, matrix in zip((shadow, paint), pushes):
            attrs = group.get("transform").removeprefix("matrix(").removesuffix(")")
            np.testing.assert_allclose(list(map(float, attrs.split())), matrix, atol=0.0001, rtol=0)
        # Pair the three mounted clock runs by their first contour, so
        # changing paint visibility cannot silently shift the comparison.
        starts = {(9.0999, 122.4023), (105.0112, 73.2023), (150.1229, 122.4023)}
        recorded_runs = {}
        for op in ops:
            if op["op"] == "transform.push":
                matrix = op["m"]
            if op["op"] == "path.move" and (op["x"], op["y"]) in starts:
                recorded_runs[op["x"], op["y"]] = matrix
        if recorded_runs.keys() != starts:
            raise ValueError("missing mounted text in recorder")
        for group in svg.findall(".//{*}g"):
            path = group.find("{*}path")
            if path is None:
                continue
            x, y = map(float, path.get("d").split()[1:3])
            start = next((pt for pt in recorded_runs
                          if max(abs(x - pt[0]), abs(y - pt[1])) <= 0.00006), None)
            if start in recorded_runs:
                attrs = group.get("transform").removeprefix("matrix(").removesuffix(")")
                np.testing.assert_allclose(list(map(float, attrs.split())), recorded_runs.pop(start),
                                           atol=0.0001, rtol=0)
        if recorded_runs:
            raise ValueError(f"missing mounted text in SVG {recorded_runs}")
        # Compare positive-alpha paint order and alpha at recorder precision.
        visible = []
        matrices = []
        modes = {14: "screen", 15: "overlay", 17: "lighten", 18: "color-dodge",
                 21: "soft-light", 24: "multiply"}
        empty_inner = False
        for op in ops:
            verb = op["op"]
            if verb == "transform.push":
                matrix = op["m"]
            if verb == "feather.pushInner":
                empty_inner = op["strength"] == 0 and op["off"] == [0, 0]
            elif verb == "feather.pop":
                empty_inner = False
            if not verb.startswith("draw.") or verb == "draw.image":
                continue
            alpha = op["opacity"] if "Gradient" in verb else op["rgba"][3]
            if alpha > 0:
                matrices.append(matrix)
                visible.append(("stroke" if "stroke" in verb else "fill", "Gradient" in verb, alpha, op.get("blend"), empty_inner))
        if len(paths) != len(visible):
            raise ValueError(f"{len(paths)} SVG paints for {len(visible)} visible recorder paints")
        if autoplay:
            # The Canvas entry trace has two sets of three collapsed rain
            # paths. Positive alpha alone cannot establish their visibility.
            rain = [m[4:] for m in matrices if m[:4] == [0, 0, 0, 0]]
            expected = [[480.4444, 272.9774], [511.8839, 291.3661], [543.3227, 287.9043]]
            for point in expected:
                if rain.count(point) != 2:
                    raise ValueError(f"missing collapsed rain pair at {point}")
            projected = [list(map(float, group.get("transform")[7:-1].split()))
                         for group in svg.findall(".//{*}g") for _ in group.findall("{*}path")]
            np.testing.assert_allclose(projected, matrices, atol=0.0001, rtol=0)
        for path, (kind, gradient, alpha, blend, empty) in zip(paths, visible):
            if (path.get("visibility") == "hidden") != (empty and kind == "fill"):
                raise ValueError("incorrect inner feather coverage")
            expected_style = f"mix-blend-mode:{modes[blend]}" if blend else None
            if path.get("style") != expected_style:
                raise ValueError(f"incorrect SVG blend for {blend}")
            paint = path.get(kind, "none")
            if paint == "none" or paint.startswith("url(") != gradient:
                raise ValueError(f"expected {kind} gradient={gradient}, got {paint}")
            actual = float(path.get("opacity", path.get(kind + "-opacity", "1")))
            if abs(actual - alpha) > 0.000051:
                raise ValueError(f"expected {alpha} opacity, got {actual}")
        # A shifted inner fill subtracts its own silhouette. Unshifted
        # masks have empty coverage and no translated path.
        masked = [path for path in paths if path.get("mask")]
        expected_masks = 0
        shifted = False
        for op in ops:
            if op["op"] == "feather.pushInner":
                shifted = op["strength"] == 0 and op["off"] != [0, 0]
            elif op["op"] == "feather.pop":
                shifted = False
            elif shifted and op["op"].startswith("draw.fill"):
                expected_masks += op.get("opacity", op.get("rgba", [0])[-1]) > 0
        if len(masked) != expected_masks:
            raise ValueError(f"{len(masked)} shifted masks for {expected_masks} paints")
        for path in masked:
            mask = svg.find(f".//{{*}}mask[@id='{path.get('mask')[5:-1]}']")
            base, cut = list(mask)
            if base.get("d") != path.get("d") or cut.get("d") != path.get("d"):
                raise ValueError("inner mask lost its paint contour")
        gradients = [op for op in ops if "Gradient" in op["op"] and op["opacity"] > 0]
        refs = [path.get("stroke", path.get("fill")) for path in paths]
        for ref, draw in zip((v for v in refs if v.startswith("url(")), gradients):
            node = svg.find(f".//*[@id='{ref[5:-1]}']")
            if node is None:
                raise ValueError(f"missing gradient {ref}")
            if draw["kind"] == 1:
                xy = [float(node.get(k)) for k in ("cx", "cy")]
                radius = np.linalg.norm(np.subtract(draw["e"], draw["s"]))
                np.testing.assert_allclose(float(node.get("r")), radius, atol=0.0002, rtol=0)
            else:
                xy = [float(node.get(k)) for k in ("x1", "y1")]
                end = [float(node.get(k)) for k in ("x2", "y2")]
                np.testing.assert_allclose(end, draw["e"], atol=0.0001, rtol=0)
            np.testing.assert_allclose(xy, draw["s"], atol=0.0001, rtol=0)
            values = []
            for stop in node:
                values.extend(int(c) / 255 for c in stop.get("stop-color")[4:-1].split(","))
                values.extend([float(stop.get("stop-opacity")), float(stop.get("offset")[:-1]) / 100])
            np.testing.assert_allclose(values, draw["stops"], atol=0.00006, rtol=0)
    elif name == "click_event":
        # sm-1 enters red. The inactive static color is grey.
        fills = [op["rgba"] for op in ops if op["op"] == "draw.fill"][1:]
        if fills != [[0.749, 0, 0, 0.8]] * 2:
            raise ValueError(f"incorrect entry colors {fills}")
        for path in (paths[1], paths[3]):
            if path.get("fill") != "rgb(191,0,0)" or round(float(path.get("fill-opacity")), 4) != 0.8:
                raise ValueError(f"incorrect SVG paint {path.attrib}")
    elif name == "trim_path_linear":
        root = svg.getroot()
        if (root.get("width"), root.get("height"), root.get("viewBox")) != (
                "384", "330", "0 0 384.3711 329.70312"):
            raise ValueError("fractional artboard must fit the integer viewport")
        if root.get("stroke-miterlimit") != "10":
            raise ValueError("missing Canvas miter limit")
        # The full fill and the two open stroke contours share one transform.
        cut = max(i for i, op in enumerate(ops) if op["op"] == "draw.fill")
        stroke = [op for op in ops[cut + 1:] if op["op"] in ("path.move", "path.line")]
        tokens = paths[-1].attrib["d"].split()
        expected = [("M" if op["op"] == "path.move" else "L", op["x"], op["y"]) for op in stroke]
        if len(tokens) != 36 or tokens[::3] != ["M"] + ["L"] * 6 + ["M"] + ["L"] * 4:
            raise ValueError("expected two open trim contours of seven and five vertices")

        # The recorder prints four decimals. Round the emitted decimal
        # directly so 151.27835 does not round down through binary64.
        def recorded(token):
            return float(round(Decimal(token), 4))

        actual = [(tokens[i], recorded(tokens[i+1]), recorded(tokens[i+2]))
                  for i in range(0, len(tokens), 3)]
        if len(expected) != 12 or actual != expected:
            raise ValueError(f"incorrect trimmed stroke {actual}")
    else:
        matrix = [op["m"] for op in ops if op["op"] == "transform.push"][-1]
        if matrix != [1, 0, 0, 1, 239.6667, 316.9970]:
            raise ValueError(f"incorrect recorder entry transform {matrix}")
    print(f"{name} entry checked" + (" (autoplay)" if autoplay else ""))


def compile_frames(work):
    # Enter the SM at dt=0 before the first positive advance, as in the browser.
    exe, env, svg = compile_scene(work, BALL, "Artboard", """~import std/io
~import kr/spike3
~kr/spike3:create(): s |> kr/spike3:advance(s, dt: 0.0) |> kr/spike3:frames(s) |> kr/spike3:free(s)
""")
    ball, = [g for g in svg.findall(".//{*}g")
             if g.find("{*}path[@fill='rgb(38,84,255)']") is not None]
    matrix = ball.attrib["transform"].removeprefix("matrix(").removesuffix(")")
    entry = list(map(float, matrix.split()))
    # rive-cpp dump, Artboard mount (91,100) x local (148.6667,216.9970).
    if [round(x, 4) for x in entry] != [1, 0, 0, 1, 239.6667, 316.9970]:
        raise ValueError(f"incorrect SVG entry transform {entry}")
    subprocess.run([exe], env=dict(env, SPIKE3_FRAME_COUNT=str(COUNT - 1)),
                   cwd=work, check=True)
    result = [entry[-1]]
    for i in range(COUNT - 1):
        ops = [json.loads(line) for line in
               (work / f"spike3-frame-{i}.ops.jsonl").read_text().splitlines()]
        matrices = [op["m"] for op in ops if op["op"] == "transform.push"]
        result.append(matrices[-1][-1])
    return np.array(result)


def reference(work, backend):
    dest = work / backend
    dest.mkdir()
    # Default autoplay's empty one-shot root stops RAF after callback 31.
    env = dict(os.environ, RIVE_FIXTURE=str(BALL), RIVE_BROWSER_SERIES=str(dest))
    run = subprocess.run(["node", ROOT / "oracle/render_browser.mjs", backend,
                          str(COUNT), dest / "last.png", "500", "Artboard", "State Machine 1"],
                         check=True, env=env, capture_output=True, text=True)
    counts = json.loads(run.stdout.splitlines()[-1])["cbCounts"]
    if len(counts) != COUNT or not all(counts):
        raise ValueError(f"{backend} missed callbacks {counts}")
    centers = []
    for tick in range(1, COUNT + 1):
        with Image.open(dest / f"tick-{tick}.png") as im:
            rgb = np.asarray(im.convert("RGB"), dtype=np.int16)
        y, _ = np.where(rgb[:, :, 2] - rgb[:, :, 0] > 100)
        centers.append((y.min() + y.max() + 1) / 2)
    return np.array(centers)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        setup(work)
        check_entry(work, "gradients", "Gradients")
        check_entry(work, "trim_path_linear", "New Artboard")
        check_entry(work, "echo_show_demo", "Main_Artboard")
        check_entry(work, "echo_show_demo", "Main_Artboard", autoplay=True)
        check_entry(work, "click_event", "art-2")
        check_entry(work, "ball_test", "Artboard")
        actual = compile_frames(work)
        for backend in ("rive_canvas", "rive_webgl"):
            expected = reference(work, backend)
            error = abs(actual - expected)
            if error.max() > 0.5:  # pixel bounds quantize centers to half-pixels
                i = error.argmax()
                raise ValueError(f"{backend} tick {i}: y={actual[i]}, browser={expected[i]}")
            print(f"{backend} {COUNT} poses, maximum center error {error.max():.4f}px")
