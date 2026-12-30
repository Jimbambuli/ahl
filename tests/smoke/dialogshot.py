#!/usr/bin/env python3
"""A screenshot of wintest's window with a dialog over it (dialogwindow.sh), light theme.
usage: dialogshot.py PNG X Y W H    the window's content on the screen. Prints "card L T R B edge dimmed|bright|other|mixed bright N": the dialog's box in the
content, what the content's edge shows of the app's ground (its right, bottom and top line beside the app's blocks), and how many pixels of the ground anywhere on the screen are not dimmed"""
import sys
from PIL import Image

im = Image.open(sys.argv[1]).convert("RGB")
x, y, w, h = (round(float(v)) for v in sys.argv[2:6])
px = im.load()
GROUND = (0x33, 0x66, 0xCC)


def kind(p):
    if all(abs(a - b) <= 6 for a, b in zip(p, GROUND)):
        return "bright"
    f = p[2] / GROUND[2]   # the ground, darker
    return "dimmed" if 0.15 < f < 0.8 and all(abs(a - f * b) <= 6 for a, b in zip(p, GROUND)) else "other"


line = [(x + w - 3, v) for v in range(y + 12, y + h - 12)] + [(v, y + h - 3) for v in range(x + 110, x + w - 12)] + [(v, y + 3) for v in range(x + 110, x + w - 12)]
edge = {kind(px[p]) for p in line if p[0] < im.width and p[1] < im.height}
card = [(i, j) for j in range(y, min(y + h, im.height), 2) for i in range(x + 2, min(x + w, im.width), 2) if min(px[i, j]) > 215]
# (each line's part of the card; the window's own border has no such pixels)
box = (min(c[0] for c in card) - x, min(c[1] for c in card) - y, max(c[0] for c in card) - x + 2, max(c[1] for c in card) - y + 2) if card else (0, 0, 0, 0)
bright = sum(kind(px[i, j]) == "bright" for j in range(0, im.height, 3) for i in range(0, im.width, 3))
print("card %d %d %d %d" % box, "edge", edge.pop() if len(edge) == 1 else "mixed", "bright", bright)
