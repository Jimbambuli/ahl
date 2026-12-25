#!/usr/bin/env python3
"""mediaswitch.py expect CLIPS | check CLIPS OUT: the pictures of smoke part mediaswitch. expect: CLIPS/NAME.ref, the size and the CRC-32 of the planes of
each picture of a clip by ffmpeg's software decoders; check: a line "ok|FAIL run ..." per line of CLIPS/runs against the app's
CLIPS/out-RUN, and one per screenshot of a run with output "view"."""
import os, re, subprocess, sys, zlib

# colour standard, range and transfer (MediaFormat) of a clip; VP9 has no transfer in the stream
COLOURS = {'525': (4, 2, 3), '625': (2, 1, 3), '709': (1, 2, 3), 'pq': (6, 2, 6), 'pq2': (6, 2, 6), 'hlg': (6, 2, 7)}
GREYS = (16, 32, 64, 96, 128, 192)


# the app's HDRStaticInfo: type, R, G, B, white in 1/50000, max in cd/m2, min in 1/10000 cd/m2, MaxCLL, MaxFALL
def hdr(cll, fall):
    v = (34000, 16000, 13250, 34500, 7500, 3000, 15635, 16450, 1000, 50, cll, fall)
    return '00' + b''.join(x.to_bytes(2, 'little') for x in v).hex()


HDR = {'pq': hdr(1000, 400), 'pq2': hdr(600, 200)}


def run(*a):
    return subprocess.run(a, stdin=subprocess.DEVNULL, capture_output=True, check=True).stdout


def expect(d):
    for f in sorted(os.listdir(d)):
        if not f.endswith(('.mp4', '.webm')): continue
        p = os.path.join(d, f)
        info = [l.split(',') for l in run('ffprobe', '-v', 'error', '-select_streams', 'v', '-show_entries', 'frame=width,height,pix_fmt',
                                          '-of', 'csv=p=0', p).decode().split()]
        ten = '10' in info[0][2]
        raw = run('ffmpeg', '-v', 'error', '-i', p, '-map', '0:v', '-noautoscale', '-fps_mode', 'passthrough', '-f', 'rawvideo',
                  '-pix_fmt', 'yuv420p10le' if ten else 'yuv420p', '-')
        o = 0
        with open(p + '.ref', 'w') as out:
            for w, h, *_ in info:
                w, h = int(w), int(h)
                crcs = []
                for s in (1, 2, 2):   # the planes; without the last chroma column and row of an odd size, as Android's Image
                    row = (w + s - 1) // s * (1 + ten)
                    crc = 0
                    for y in range(h // s): crc = zlib.crc32(raw[o + y * row:o + y * row + w // s * (1 + ten)], crc)
                    o += (h + s - 1) // s * row
                    crcs.append('%08x' % crc)
                out.write('%dx%d %s %d\n' % (w, h, ','.join(crcs), ten))
        print(f, len(info), 'pictures', 'complete' if o == len(raw) else 'SIZES WRONG')


def compare(d, line):
    name, _, output, how, *clips = line.split()
    refs = [[l.split() for l in open(os.path.join(d, c + '.ref'))] for c in clips]
    got = [l.split() for l in open(os.path.join(d, 'out-' + name))]
    bad, wrong = [], {}
    order = [(int(g[0]), int(g[1])) for g in got]
    full = [(k, i) for k in range(len(clips)) for i in range(len(refs[k]))]
    if how == 'flush':
        last = len(clips) - 1
        if order != sorted(set(order)): bad.append('order')
        if [o for o in order if o[0] == last] != [f for f in full if f[0] == last]: bad.append('the last clip is not complete')
    elif order != full: bad.append('%d pictures of %d, or their order' % (len(order), len(full)))
    for g, (k, i) in zip(got, order):
        def check(what, ok):
            if not ok: wrong.setdefault(what, []).append((k, i))
        if not 0 <= i < len(refs[k]):
            check('unknown picture', False)
            continue
        size, crc, ten = refs[k][i]
        kind, vp9 = re.sub(r'.*-|\..*', '', clips[k]), clips[k].startswith('vp9')
        check('size', g[2] in (size, '-'))
        check('format width x height', g[4] == size)
        check('format crop', g[5] == size)
        # a 10-bit picture in an 8-bit buffer is rounded by the GPU
        if g[3] != '-' and (ten == '0' or output in ('p010', 'reader10')): check('samples', g[3] == crc)
        if kind in COLOURS:
            want, have = COLOURS[kind], tuple(map(int, g[6].split(',')))
            if vp9: want, have = want[:2], have[:2]
            check('colour %s, not %s' % (have, want), have == want)
            if not vp9: check('HDR metadata', g[7] == HDR.get(kind, '-'))
    bad += ['%s of %d pictures from clip %d picture %d' % (w, len(at), *at[0]) for w, at in wrong.items()]
    print('%s run %s: %d pictures of %d clips, %s, %s%s' % ('FAIL' if bad else 'ok  ', name, len(got), len(clips), output, how,
                                                          ': ' + '; '.join(bad) if bad else ''))


# the grey bars on the screen, found from the red and the blue one, are as encoded whatever the clip's colour description
def bars(path, name):
    import numpy as np
    from PIL import Image
    px = np.asarray(Image.open(path).convert('RGB')).astype(int)

    def middle(c):
        y, x = np.nonzero(np.abs(px - c).max(axis=2) < 40)
        return x.mean(), y.mean()
    (xr, yr), (xb, _) = middle((255, 0, 0)), middle((0, 0, 255))
    w, y = xb - xr, int(yr)
    v = []
    for i in range(6):
        x = int(xr + (i - 6) * w)
        v.append(np.median(px[y - 4:y + 5, x - 4:x + 5].reshape(-1, 3), axis=0).astype(int))
    ok = all(abs(c - g).max() <= 8 for g, c in zip(GREYS, v))
    print('%s screen %s: %s' % ('ok  ' if ok else 'FAIL', name, ' '.join('%d:%d,%d,%d' % ((g,) + tuple(c)) for g, c in zip(GREYS, v))))


if sys.argv[1] == 'expect': expect(sys.argv[2])
else:
    d, o = sys.argv[2:4]
    for line in open(os.path.join(d, 'runs')):
        name, _, output, _, *clips = line.split()
        try: compare(d, line)
        except Exception as e: print('FAIL run %s: %r' % (name, e))
        for k in range(len(clips) if output == 'view' else 0):
            n = '%s-%d' % (name, k)
            try: bars(os.path.join(o, n + '.png'), n)
            except Exception as e: print('FAIL screen %s: %r' % (n, e))
