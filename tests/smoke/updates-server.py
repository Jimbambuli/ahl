# updates-server.py DIR LOG [RATE]: (updatetest.sh, tests/updates.sh) the files of DIR on 127.0.0.1:8099, also ranges of them; RATE: bytes a second of an AppImage.
# env UPDATES_CERT: https, with this certificate and its key.
# LOG: a line per answer: METHOD FILE FIRST LAST SENT
import ctypes, http.server, os, re, signal, ssl, sys, time

ctypes.CDLL(None).prctl(1, signal.SIGTERM)  # PR_SET_PDEATHSIG: with the script that started it, whatever its end

d, log = sys.argv[1], open(sys.argv[2], 'a', 1)
rate = int(sys.argv[3]) if len(sys.argv) > 3 else 0


class Files(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def do_HEAD(self):
        self.answer(False)

    def do_GET(self):
        self.answer(True)

    def answer(self, body):
        p = os.path.join(d, os.path.basename(self.path))
        if not os.path.isfile(p):
            self.send_response(404)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        n = os.path.getsize(p)
        a, b = 0, n - 1
        m = re.match(r'bytes=(\d+)-(\d*)$', self.headers.get('Range', ''))
        if m:
            a, b = int(m[1]), min(int(m[2] or b), n - 1)
            self.send_response(206)
            self.send_header('Content-Range', f'bytes {a}-{b}/{n}')
        else:
            self.send_response(200)
        self.send_header('Content-Length', str(b - a + 1))
        self.send_header('Accept-Ranges', 'bytes')
        self.end_headers()
        sent = 0
        try:
            if body:
                with open(p, 'rb') as f:
                    f.seek(a)
                    left = b - a + 1
                    while left:
                        x = f.read(min(65536, left))
                        left -= len(x)
                        self.wfile.write(x)
                        sent += len(x)
                        if rate and p.endswith('.AppImage'):
                            time.sleep(len(x) / rate)
        except OSError:
            self.close_connection = True
        log.write(f'{self.command} {os.path.basename(p)} {a} {b} {sent}\n')

    def log_message(self, *a):
        pass


server = http.server.ThreadingHTTPServer(('127.0.0.1', 8099), Files)
if os.environ.get('UPDATES_CERT'):
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(os.environ['UPDATES_CERT'])
    server.socket = tls.wrap_socket(server.socket, server_side=True, do_handshake_on_connect=False)
server.serve_forever()
