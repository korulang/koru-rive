"""Probe repaired regions of Scoreboard and Data Viz in seven browser poses."""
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


def backdrop(frames):
    return frames[:, [15, 265], [250, 420]]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("--refs", type=Path)
    args = parser.parse_args()
    for name, probe, limit in [("superbowl", table, 1), ("superbowl", markers, 300),
                               ("data_viz_demo", chart, 1),
                               ("data_viz_demo", circle_strip, 1),
                               ("data_viz_demo", bars, 2), ("data_viz_demo", backdrop, 1)]:
        print(probe.__name__, end=" ")
        check(args.work, args.refs or args.work, name, probe, limit)
