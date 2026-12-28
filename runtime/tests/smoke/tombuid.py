"""tombuid.py FILE: pid and uid of a tombstone (tombstone.proto, fields 5 and 7; the last value counts)."""
import sys
d = open(sys.argv[1], 'rb').read(); i = 0; v = {}


def varint():
    global i
    r = s = 0
    while True:
        b = d[i]; i += 1; r |= (b & 0x7f) << s; s += 7
        if b < 0x80: return r


while i < len(d):
    k = varint()
    if k & 7 == 0: v[k >> 3] = varint()
    elif k & 7 == 2:
        n = varint(); i += n
    else: i += 8 if k & 7 == 1 else 4
print(v.get(5), v.get(7))
