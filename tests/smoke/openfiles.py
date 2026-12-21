# openfiles.py DIR: the files a desktop opens with the test app open (opentest.sh, flatpak/devcase.sh open): test.pdf (one
# page), picture.png (64x48, #2f8f6a), note.txt ("hello note")
import struct, sys, zlib
d = sys.argv[1]
s = b"BT /F1 28 Tf 30 120 Td (AHL open test) Tj ET 0.18 0.56 0.42 rg 30 40 240 40 re f"
objs = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        b"<< /Length %d >>\nstream\n" % len(s) + s + b"\nendstream", b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
out, offs = b"%PDF-1.4\n", []
for i, o in enumerate(objs, 1):
    offs.append(len(out))
    out += b"%d 0 obj\n" % i + o + b"\nendobj\n"
x = len(out)
out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1) + b"".join(b"%010d 00000 n \n" % o for o in offs)
out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
open(d + "/test.pdf", "wb").write(out)
c = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b))
raw = b"".join(b"\0" + bytes([0x2f, 0x8f, 0x6a]) * 64 for _ in range(48))
open(d + "/picture.png", "wb").write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 64, 48, 8, 2, 0, 0, 0))
                                      + c(b"IDAT", zlib.compress(raw)) + c(b"IEND", b""))
open(d + "/note.txt", "w").write("hello note\n")
