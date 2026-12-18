#!/usr/bin/env python3
# layershot.py PNG: hello's layers of their own (window.sh, G4): two surfaces side by side, each a picture in quarters red,
# green, blue, yellow (as its buffer has them) shown turned by its buffer transform. Prints, for the left and the right one,
# the colours of its quarters as shown (top left, top right, bottom left, bottom right: R G B Y, - for none), as
# "quarters LEFT RIGHT", and "half N": the areas of green at half its alpha over hello's background (#15bf31).
import sys
from PIL import Image

im = Image.open(sys.argv[1]).convert("RGB")
px = im.load()
W, H = im.size
S = 8
colours = {"R": (255, 0, 0), "G": (0, 255, 0), "B": (0, 0, 255), "Y": (255, 255, 0), "h": (0x15, 0xbf, 0x31)}

def areas(want):   # areas of 8x8 cells mostly of the colour, at least 32x32 pixels: (x, y, w, h)
    w, h = W // S, H // S
    cell = [[sum(all(abs(a - b) <= 8 for a, b in zip(px[x * S + i, y * S + j], want)) for i in range(0, S, 2) for j in range(0, S, 2)) >= 12
             for x in range(w)] for y in range(h)]
    seen, out = set(), []
    for y0 in range(h):
        for x0 in range(w):
            if not cell[y0][x0] or (x0, y0) in seen: continue
            todo, box = [(x0, y0)], [x0, y0, x0, y0]
            seen.add((x0, y0))
            while todo:
                x, y = todo.pop()
                box = [min(box[0], x), min(box[1], y), max(box[2], x), max(box[3], y)]
                for n in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                    if 0 <= n[0] < w and 0 <= n[1] < h and cell[n[1]][n[0]] and n not in seen: seen.add(n); todo.append(n)
            bw, bh = (box[2] - box[0] + 1) * S, (box[3] - box[1] + 1) * S
            if bw >= 32 and bh >= 32: out.append((box[0] * S, box[1] * S, bw, bh))
    return out

quarters = []   # (centre x, centre y, colour)
for name, c in colours.items():
    if name == "h": continue
    for x, y, w, h in areas(c): quarters.append((x + w / 2, y + h / 2, name))
result = []
if quarters:
    xs = sorted(q[0] for q in quarters)
    gaps = [(xs[i + 1] - xs[i], i) for i in range(len(xs) - 1)]
    split = xs[max(gaps)[1]] + max(gaps)[0] / 2 if gaps else xs[0] + 1   # between the two surfaces: the widest gap
    for side in (lambda q: q[0] < split, lambda q: q[0] >= split):
        qs = [q for q in quarters if side(q)]
        if not qs: result.append("----"); continue
        mx = sum(q[0] for q in qs) / len(qs); my = sum(q[1] for q in qs) / len(qs)
        cell = {}
        for x, y, n in qs: cell[(y >= my, x >= mx)] = n
        result.append("".join(cell.get(k, "-") for k in ((False, False), (False, True), (True, False), (True, True))))
print("quarters " + " ".join(result or ["----", "----"]))
print("half %d" % len(areas(colours["h"])))
