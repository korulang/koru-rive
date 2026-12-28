"""Probe repaired regions of the breadth corpus in seven browser poses."""
import argparse
from pathlib import Path

import numpy as np

from check_breadth_motion import check


def table(frames):
    # Blank leading cell spans two shares. Find the five visible columns
    # from the ink in all three rows, without relying on font edge coverage.
    columns = []
    for frame in frames:
        ink = (255 - frame[246:261, 225:285].mean(axis=2)).sum(axis=0)
        x = np.flatnonzero(ink > 120) + 225
        groups = np.split(x, np.flatnonzero(np.diff(x) > 1) + 1)
        if len(groups) != 5:
            raise ValueError(f"expected five visible columns, found {x}")
        columns.append([group.mean() for group in groups])
    return np.array(columns)


def markers(frames):
    # Green-channel deficit measures red marker coverage. These small
    # cutouts exclude both the score digits and the expanding celebration.
    return np.stack([(255 - frames[:, 247:253, x - 3:x + 4, 1]).sum(axis=(1, 2))
                     for x in (209, 364)])


def bars(frames):
    boxes = []
    for frame in frames:
        for x0, x1, y0, y1 in [(75, 245, 70, 164), (70, 427, 175, 228)]:
            crop = frame[y0:y1, x0:x1]
            y, x = np.where((crop.max(axis=2) > 125) & (np.ptp(crop, axis=2) > 90))
            if not len(x):
                raise ValueError("missing bar series")
            boxes.append([x.min() + x0, x.max() + x0, y.min() + y0, y.max() + y0])
    return np.array(boxes)


def chart(frames):
    # The constrained skin connects six columns. Ignoring the normalized
    # origin shifts the entire series left by half a column.
    boxes = []
    for frame in frames:
        crop = frame[73:160, 258:412]
        y, x = np.where((np.ptp(crop, axis=2) > 90) & (crop.max(axis=2) > 120))
        if not len(x):
            raise ValueError("missing chart line")
        boxes.append([x.min() + 258, x.max() + 258, y.min() + 73, y.max() + 73])
    return np.array(boxes)


def circle_strip(frames):
    # The mounted 120-unit board clips the arcs. Ensure the next sibling
    # still paints the rightmost pink bar outside that clip.
    boxes = []
    for frame in frames:
        crop = frame[231:311, 90:410]
        y, x = np.where((np.ptp(crop, axis=2) > 90) & (crop.max(axis=2) > 120))
        if not len(x) or frame[197, 380, 0] < 200:
            raise ValueError("missing circles or clipped sibling")
        boxes.append([x.min() + 90, x.max() + 90, y.min() + 231, y.max() + 231])
    return np.array(boxes)


def bounds(mask):
    y, x = np.where(mask)
    if not len(x):
        raise ValueError("missing ink")
    return [x.min(), x.max(), y.min(), y.max()]


def number_contrast(frames):
    # Red channel through the purple bar. Compare the top highlight
    # and a scan across both digits, away from the outer feather.
    red = frames[:, :, :, 0]
    return np.stack([red[:, 185, 300:310].mean(axis=1),
                     red[:, 193, 316], red[:, 200, 289]])


def electric(frames):
    # Isolate the body at mid-height and both lightning strokes away from the sparks.
    result = []
    for frame in frames:
        r, g, b = frame.transpose(2, 0, 1)
        body = (b > 102) & (b - r > 72) & (g < 75)
        hot = (r > 220) & (g < 190)
        cold = (b > 230) & (r < 190)
        result.append(bounds(body[244:254])[:2] + bounds(hot[222:260]) + bounds(cold[260:]))
    return np.array(result)


def paragraph(frames):
    lines = []
    for frame in frames:
        # The small type has little fully opaque ink. Track each line separately.
        red = frame[:, :, 0]
        rows = []
        for top in (118, 126, 134, 142):
            y, x = np.where(red[top:top + 7] < 205)
            if not len(x):
                raise ValueError("missing body line")
            rows.extend([x.min(), x.max(), y.mean()])
        lines.append(rows)
    return np.array(lines)


def drops(frames):
    boxes = []
    for frame in frames:
        r, g, b = frame.transpose(2, 0, 1)
        green = (r > 130) & (r < 210) & (g > 215) & (b < 65)
        if green[410:, 370:].any():
            raise ValueError("floor drops visible before first scale key")
        # Six grouped ellipses. Only the lower tip of the fifth clears the disk.
        for x, y, w, h in [(220, 178, 18, 14), (230, 211, 34, 46), (307, 204, 26, 28),
                           (291, 231, 18, 22), (276, 286, 14, 12), (279, 309, 22, 26)]:
            boxes.append(bounds(green[y:y + h, x:x + w]))
    return np.array(boxes)


def dashboard(frames):
    result = []
    for frame in frames:
        green = frame[:, :, 1]
        saturated = np.ptp(frame, axis=2) > 96
        title = bounds(green[:65] > 170)
        pie = bounds(saturated[299:, 200:])
        rows = np.flatnonzero(saturated[315:436, 80:97].any(axis=1))
        chips = np.split(rows, np.flatnonzero(np.diff(rows) > 1) + 1)
        if len(chips) != 6:
            raise ValueError("expected six separate legend swatches")
        result.append(title + pie + [chip.mean() for chip in chips])
    return np.array(result)


def labels(frames):
    # Ink above the columns and under the line, then overlay highlights
    # on the blue bar. Plain white gradient paint overshoots the latter.
    green = frames[:, :, :, 1]
    return np.stack([(green[:, y:y+h, x:x+w] > threshold).sum(axis=(1, 2))
                     for x, y, w, h, threshold in [(107, 94, 135, 5, 108),
                                                    (260, 157, 150, 5, 108),
                                                    (234, 185, 25, 32, 175)]])


def cover(frames):
    # Exclude the animated character below the album cover.
    return np.array([bounds(frame[53:180, :, 1] > 79) for frame in frames])


def compound_ink(frames):
    # Stem in the artist name and upper dot of the elapsed time colon.
    g = frames[:, :, :, 1]
    return np.stack([g[:, 32:43, 270].max(axis=1), g[:, 430:439, 152].max(axis=1)])


def wrists(frames):
    # The dark cuffs are attached to the moving forearms by nested draw
    # targets. Track both centroids through the dance, excluding the feet.
    ink = (frames < [36, 50, 60]).all(axis=3)
    positions = []
    for frame in ink:
        pair = []
        for left in (164, 275):
            y, x = np.where(frame[302:364, left:left + 55])
            if not len(x):
                raise ValueError("missing wristband")
            pair.extend([x.mean(), y.mean()])
        positions.append(pair)
    return np.array(positions)


def fingers(frames):
    # Look just inside each cuff. Counter-wound overlapping finger paths
    # leave a red seam across this strip if painted without normalization.
    pairs = []
    for frame, (lx, ly, rx, ry) in zip(frames, wrists(frames)):
        row = []
        for x, y, side in [(lx + 164, ly + 302, 1), (rx + 275, ry + 302, -1)]:
            start = round(x) + (6 if side == 1 else -13)
            strip = frame[round(y) - 6:round(y) + 7, start:start + 8, 1]
            row.append((strip > 165).sum())
        pairs.append(row)
    return np.array(pairs)


def chart_fade(frames):
    # A short layout rectangle cuts the dark fade off halfway down.
    return frames[:, [103, 110, 120, 140, 155], 309, 0]


def pie_center(frames):
    # Sample the upper rim and the gradient across the doubly covered disk.
    return frames[:, [364, 373, 388, 409], 296]


def backdrop(frames):
    return frames[:, [15, 265], [250, 420]]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("--refs", type=Path)
    args = parser.parse_args()
    for name, probe, limit in [("superbowl", table, 1), ("superbowl", markers, 300),
                               ("data_viz_demo", dashboard, 1), ("data_viz_demo", labels, 18),
                               ("spotify_kids_demo", cover, 1), ("spotify_kids_demo", wrists, 1),
                               ("spotify_kids_demo", compound_ink, 25), ("spotify_kids_demo", fingers, 4),
                               ("data_viz_demo", chart, 1), ("data_viz_demo", pie_center, 2),
                               ("data_viz_demo", chart_fade, 2),
                               ("data_viz_demo", number_contrast, 4),
                               ("electrified_button_simple", electric, 2),
                               ("data_viz_demo", circle_strip, 1),
                               ("game_menu_ad_police_files", paragraph, 1), ("zombie_skins", drops, 1),
                               ("data_viz_demo", bars, 2), ("data_viz_demo", backdrop, 1)]:
        print(probe.__name__, end=" ")
        check(args.work, args.refs or args.work, name, probe, limit)
