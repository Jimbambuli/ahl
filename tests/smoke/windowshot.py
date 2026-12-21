#!/usr/bin/env python3
# windowshot.py PNG RRGGBB [edges]: the areas of a screenshot that show the colour RRGGBB (within 8 per channel), each as
# "area X Y W H" (pixels; areas smaller than 32x32 left out), then "areas N". tests/smoke/window.sh: an app's windows
# on the test session's desktop. edges: then "edges X TOP BOTTOM ABOVE RRGGBB" of the largest area, exact to the pixel in
# its middle column X: the first and the last row of the colour there, and the rows of one colour (RRGGBB) directly above
# TOP (a caption there: its height and colour; a black band: its height and 000000; the row right above TOP counted with them);
# then "hedges Y LEFT RIGHT": the first and the last column of the colour in its middle row Y.
import sys
from PIL import Image

im = Image.open(sys.argv[1]).convert("RGB")
want = tuple(int(sys.argv[2][i:i + 2], 16) for i in (0, 2, 4))
S = 8   # cells of 8x8 pixels: a cell counts when most of its pixels have the colour
w, h = im.size[0] // S, im.size[1] // S
px = im.load()
cell = [[sum(all(abs(a - b) <= 8 for a, b in zip(px[x * S + i, y * S + j], want)) for i in range(0, S, 2) for j in range(0, S, 2)) >= 12
         for x in range(w)] for y in range(h)]
seen, areas = set(), []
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
        if bw >= 32 and bh >= 32: areas.append((box[0] * S, box[1] * S, bw, bh))
for a in areas: print("area %d %d %d %d" % a)
print("areas %d" % len(areas))
if len(sys.argv) > 3 and sys.argv[3] == "edges" and areas:
    ax, ay, aw, ah = max(areas, key=lambda a: a[2] * a[3])
    x = ax + aw // 2
    has = lambda y: all(abs(a - b) <= 8 for a, b in zip(px[x, y], want))
    top = ay + ah // 2
    while top > 0 and has(top - 1): top -= 1
    bottom = ay + ah // 2
    while bottom < im.size[1] - 1 and has(bottom + 1): bottom += 1
    # (the row right above TOP may blend both colours, the picture scaled: counted with the colour above it)
    above, c = 1, px[x, max(top - 2, 0)]
    while top - above > 0 and all(abs(a - b) <= 8 for a, b in zip(px[x, top - above - 1], c)): above += 1
    print("edges %d %d %d %d %02x%02x%02x" % ((x, top, bottom, above) + tuple(c)))
    y = ay + ah // 2
    hasx = lambda x: all(abs(a - b) <= 8 for a, b in zip(px[x, y], want))
    left = right = ax + aw // 2
    while left > 0 and hasx(left - 1): left -= 1
    while right < im.size[0] - 1 and hasx(right + 1): right += 1
    print("hedges %d %d %d" % (y, left, right))
