"""apk-key.py KEYFILE FINGERPRINT PEM: the RSA key FINGERPRINT, the first of an OpenPGP file (a secret key packet of RFC 4880, 5.5.3), as a PEM file, which apk signs with: the same numbers.
PEM is made anew, for its owner alone. No number of the key is ever printed."""
import base64, hashlib, os, sys


def der(tag, body):
    size = len(body)
    length = bytes([size]) if size < 128 else bytes([0x80 | (size.bit_length() + 7) // 8]) + size.to_bytes((size.bit_length() + 7) // 8, 'big')
    return bytes([tag]) + length + body


def integer(i):
    return der(2, i.to_bytes(i.bit_length() // 8 + 1, 'big'))


data = open(sys.argv[1], 'rb').read()
if data.startswith(b'-----BEGIN PGP PRIVATE KEY BLOCK-----'):
    lines = data.replace(b'\r', b'').split(b'\n\n', 1)[1].split(b'-----END')[0].split()
    data = base64.b64decode(b''.join(x for x in lines if not x.startswith(b'=')))
# the packet's head: the old way of writing a length, then the new one
head, first = data[0], data[1]
if head & 0x40:
    tag, start, size = (head & 0x3f, 2, first) if first < 192 else (head & 0x3f, 3, ((first - 192) << 8) + data[2] + 192) if first < 224 else (head & 0x3f, 6, int.from_bytes(data[2:6], 'big'))
else:
    width = 1 << (head & 3)
    tag, start, size = head >> 2 & 0x0f, 1 + width, int.from_bytes(data[1:1 + width], 'big')
body = data[start:start + size]
if tag != 5 or body[0] != 4:
    sys.exit('the file does not begin with a private OpenPGP key of version 4')
if body[5] not in (1, 3):
    sys.exit('the key is not RSA, the only kind that apk and OpenPGP both know')


def number(at):
    end = at + 2 + (int.from_bytes(body[at:at + 2], 'big') + 7) // 8
    return int.from_bytes(body[at + 2:end], 'big'), end


n, at = number(6)
e, at = number(at)
if hashlib.sha1(b'\x99' + at.to_bytes(2, 'big') + body[:at]).hexdigest() != sys.argv[2].lower():
    sys.exit('the first key of the file is not the one the rest is signed with')
if body[at]:
    sys.exit('the key has a password; apk needs it without one')
d, at = number(at + 1)
p, at = number(at)
q, at = number(at)
if p * q != n or pow(pow(2, e, n), d, n) != 2:
    sys.exit('the numbers of the key do not belong together')
# RSAPrivateKey of RFC 8017
private = der(0x30, b''.join(map(integer, (0, n, e, d, p, q, d % (p - 1), d % (q - 1), pow(q, -1, p)))))
with os.fdopen(os.open(sys.argv[3], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as f:
    f.write(b'-----BEGIN RSA PRIVATE KEY-----\n' + base64.encodebytes(private) + b'-----END RSA PRIVATE KEY-----\n')
