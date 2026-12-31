"""github.py DIR CERT: (in the VM, as root) the three hosts of GitHub a package source uses, on port 443 of this machine (/etc/hosts names it for them), with GitHub's peculiarities:
DIR/pages as Pages serves the project (static, below /ahl/), DIR/releases/TAG/FILE as the files of its releases, which are sent on (302) to another host at an address without their name.
DIR/published has a line "TAG" or "TAG pre-release" for each release, the newest last: the last without the word is releases/latest, which is sent on to that tag.
Every request is a line of DIR/log: STATUS HOST PATH; every file of a release that is sent a line of DIR/sent: BYTES TAG/FILE."""
import hashlib, http.server, os, socket, ssl, sys, urllib.parse
D, CERT = sys.argv[1:]
RELEASES, LATEST, FILES = '/Jimbambuli/ahl/releases/download/', '/Jimbambuli/ahl/releases/latest/download/', 'release-assets.githubusercontent.com'


class Host(http.server.SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def send_on(self, to):
        self.send_response(302)
        self.send_header('Location', to)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def send_head(self):
        host, url = self.headers.get('Host', '').split(':')[0], urllib.parse.urlsplit(self.path)
        path = urllib.parse.unquote(url.path)
        file = None
        if '..' in path.split('/'):
            pass
        elif host == 'jimbambuli.github.io' and path.startswith('/ahl/'):
            file = D + '/pages/' + path[5:]
        elif host == 'github.com' and path.startswith(LATEST):
            tags = [x.split()[0] for x in open(D + '/published') if len(x.split()) == 1]
            self.send_on('https://github.com' + RELEASES + tags[-1] + '/' + path[len(LATEST):])
            return None
        elif host == 'github.com' and path.startswith(RELEASES) and path.count('/') == 6 and os.path.isfile(D + '/releases/' + path[len(RELEASES):]):
            name = path[len(RELEASES):]
            self.send_on('https://%s/github-production-release-asset/1/%s?%s' % (FILES, hashlib.md5(name.encode()).hexdigest(), urllib.parse.urlencode(
                {'sp': 'r', 'sig': 'a+b/c=', 'jwt': 'x' * 400, 'of': name, 'response-content-disposition': 'attachment; filename=' + os.path.basename(name)})))
            return None
        elif host == FILES:
            file = D + '/releases/' + urllib.parse.parse_qs(url.query).get('of', ['-'])[0]
        if not file or not os.path.isfile(file):
            self.send_error(404)
            return None
        f = open(file, 'rb')
        if host == FILES:
            with open(D + '/sent', 'a') as sent:
                sent.write('%d %s\n' % (os.fstat(f.fileno()).st_size, file[len(D + '/releases/'):]))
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
