"""github.py DIR CERT: (in the VM, as root) the three hosts of GitHub a package source uses, on port 443 of this machine (/etc/hosts names it for them), with GitHub's peculiarities:
DIR/pages as Pages serves the project (static, below /ahl/), DIR/releases/TAG/FILE as the files of its releases, which are sent on (302) to another host at an address without their name.
Every request is a line of DIR/log: STATUS HOST PATH."""
import hashlib, http.server, os, socket, ssl, sys, urllib.parse
D, CERT = sys.argv[1:]
RELEASES, FILES = '/Jimbambuli/ahl/releases/download/', 'release-assets.githubusercontent.com'


class Host(http.server.SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def send_head(self):
        host, url = self.headers.get('Host', '').split(':')[0], urllib.parse.urlsplit(self.path)
        path = urllib.parse.unquote(url.path)
        file = None
        if '..' in path.split('/'):
            pass
        elif host == 'jimbambuli.github.io' and path.startswith('/ahl/'):
            file = D + '/pages/' + path[5:]
        elif host == 'github.com' and path.startswith(RELEASES) and path.count('/') == 6 and os.path.isfile(D + '/releases/' + path[len(RELEASES):]):
            name = path[len(RELEASES):]
            self.send_response(302)
            self.send_header('Location', 'https://%s/github-production-release-asset/1/%s?%s' % (FILES, hashlib.md5(name.encode()).hexdigest(), urllib.parse.urlencode(
                {'sp': 'r', 'sig': 'a+b/c=', 'jwt': 'x' * 400, 'of': name, 'response-content-disposition': 'attachment; filename=' + os.path.basename(name)})))
            self.send_header('Content-Length', '0')
            self.end_headers()
            return None
        elif host == FILES:
            file = D + '/releases/' + urllib.parse.parse_qs(url.query).get('of', ['-'])[0]
        if not file or not os.path.isfile(file):
            self.send_error(404)
            return None
        f = open(file, 'rb')
        self.send_response(200)
        self.send_header('Content-Type', 'application/octet-stream')
        self.send_header('Content-Length', str(os.fstat(f.fileno()).st_size))
        self.end_headers()
        return f

    def log_request(self, code='-', size='-'):
        with open(D + '/log', 'a') as log:
            log.write('%s %s %s\n' % (int(code), self.headers.get('Host'), self.path.split('?')[0]))

    def log_message(self, *a):
        pass


http.server.ThreadingHTTPServer.address_family = socket.AF_INET6   # (and IPv4 with it)
server = http.server.ThreadingHTTPServer(('::', 443), Host)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(CERT)
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
