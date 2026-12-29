#!/usr/bin/python3 -I
"""The picture below AHL's logo in its window at the start (rust/splash): AHL and the version, grey on black, four times as large as at the scale 1.
usage: logo-text.py VERSION > logo-text.pgm            put together of the letters' pictures, data/logo-letters.pgm (build: the tree's data/)
       logo-text.py --letters SEMIBOLD.ttf REGULAR.ttf > data/logo-letters.pgm    those pictures, once: Noto Sans; needs Pillow"""
import os, string, sys

LETTERS = os.path.join(os.path.dirname(os.path.realpath(__file__)), "../data/logo-letters.pgm")
NAME, SMALL = "AHL", string.digits + ".-+" + string.ascii_lowercase
# the font's sizes; the row of a letter's picture that it stands on, and the rows; what a picture has at each side beyond the letter's width
SIZES, LINES, ROWS, SIDE = (88, 50), (66, 44), 72, 6
# from the name's line to the version's
DOWN = 92

def write(rows, comment=""):
    sys.stdout.buffer.write(b"P5\n%s%d %d\n255\n" % (comment.encode(), len(rows[0]), len(rows)) + b"".join(map(bytes, rows)))

def letters(*fonts):
    from PIL import Image, ImageDraw, ImageFont
    cells, all_ = [], Image.new("L", (100 * ROWS, ROWS))
    at = 0
    for style, file, size, line, chars in zip("br", fonts, SIZES, LINES, (NAME, SMALL)):
        font = ImageFont.truetype(file, size)
        for c in chars:
            width = round(font.getlength(c))
            ImageDraw.Draw(all_).text((at + SIDE, line), c, 255, font, "ls")
            cells.append("%s%s:%d:%d" % (style, c, at, width))
            at += width + 2 * SIDE
    data = all_.crop((0, 0, at, ROWS)).tobytes()
    write([data[y * at:(y + 1) * at] for y in range(ROWS)], "# of the font Noto Sans (SIL Open Font License 1.1), by tools/logo-text.py; STYLE LETTER:PLACE:WIDTH\n# " + " ".join(cells) + "\n")

def picture(version):
    data = open(LETTERS, "rb").read()
    _, _, cells, size, _, pixels = data.split(b"\n", 5)
    wide = int(size.split()[0])
    cells = {c[:2]: tuple(map(int, c[3:].split(":"))) for c in cells.decode()[2:].split(" ")}
    lines = [[cells[style + c] for c in text] for style, text in (("b", NAME), ("r", version))]
    width = max(sum(w for _, w in l) for l in lines) + 2 * SIDE
    rows = [bytearray(width) for _ in range(LINES[0] + DOWN - LINES[1] + ROWS)]
    for line, top in zip(lines, (0, LINES[0] + DOWN - LINES[1])):
        x = (width - sum(w for _, w in line)) // 2 - SIDE
        for at, w in line:
            for y in range(ROWS):
                for i, p in enumerate(pixels[y * wide + at:y * wide + at + w + 2 * SIDE]):
                    if p:
                        rows[top + y][x + i] = max(rows[top + y][x + i], p)
            x += w
    write(rows)

if sys.argv[1] == "--letters":
    letters(*sys.argv[2:])
else:
    picture(sys.argv[1])
