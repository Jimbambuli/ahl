# tiles.py LOG: a tile source on 127.0.0.1:18226 for any /z/x/y.png; LOG: the time and path of each request
import http.server, struct, sys, time, zlib
log = open(sys.argv[1], "w")
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
def png(c): return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", 256, 256, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress((b"\0" + bytes(c) * 256) * 256)) + chunk(b"IEND", b"")
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        print(f"{time.time():.2f} {self.path}", file=log, flush=True)
        z, x, y = [int(v) for v in self.path[1:-4].split("/")]; d = png((x * 40 % 200 + 40, y * 70 % 200 + 40, 120))
        self.send_response(200); self.send_header("Content-Type", "image/png"); self.send_header("Content-Length", str(len(d))); self.send_header("Cache-Control", "no-store"); self.end_headers(); self.wfile.write(d)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", 18226), H).serve_forever()
