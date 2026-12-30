#!/usr/bin/python3 -I
"""reorder.py IN OUT N: an H.264 or H.265 stream (Annex B, .h264 or .hevc) whose SPS says that N pictures are reordered, with the picture
buffer that takes; the pictures stay as they are. Where the SPS has the two numbers: ffmpeg's trace_headers."""
import re, subprocess, sys

src, dst, n = sys.argv[1], sys.argv[2], int(sys.argv[3]); d = open(src, 'rb').read(); hevc = src.endswith('.hevc')
t = subprocess.run(['ffmpeg', '-nostdin', '-hide_banner', '-i', src, '-c', 'copy', '-bsf:v', 'trace_headers', '-frames:v', '1', '-f', 'null', '-'],
                   capture_output=True, text=True).stderr
names = ('sps_max_dec_pic_buffering_minus1', 'sps_max_num_reorder_pics') if hevc else ('max_dec_frame_buffering', 'max_num_reorder_frames')
sps = t[t.index('Sequence Parameter Set'):]; places = []
for name, v in zip(names, (min(n + 1, 15) if hevc else 16, n)):
    m = re.search(r'(\d+)\s+' + name + r'(?:\[0\])?\s+([01]+) = ', sps); places.append((int(m[1]), len(m[2]), v))


def code(v):
    b = f'{v + 1:b}'
    return '0' * (len(b) - 1) + b


def edit(nal):
    raw = re.sub(b'\0\0\3(?=[\0-\3])', b'\0\0', nal); bits = ''.join(f'{b:08b}' for b in raw)
    for at, size, v in sorted(places, reverse=True): bits = bits[:at] + code(v) + bits[at + size:]
    bits = bits[:bits.rindex('1') + 1]; bits += '0' * (-len(bits) % 8)
    return re.sub(b'\0\0(?=[\0-\3])', b'\0\0\3', bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8)))


out = b''
for p in re.split(b'\0\0\0\1|\0\0\1', d)[1:]:
    out += b'\0\0\0\1' + (edit(p.rstrip(b'\0')) if (p[0] >> 1 & 63 == 33 if hevc else p[0] & 31 == 7) else p)
open(dst, 'wb').write(out)
