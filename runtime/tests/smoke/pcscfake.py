"""pcscfake.py OUTDIR PCSC [NAME]: a pcscd of the test's own (tools/test-pcscd.sh: PCSC) at OUTDIR/pcscd.comm with a contactless reader NAME (default
"ACME Contactless Reader"; -: none) and a contact reader with a card in it, both virtual (vpcd); the cards are made up here.
Commands on stdin: "tag KIND" (ntag, desfire, typeb, mfc, icode, blank: on the reader), "untag", "alone" (does any program hold the card? an exclusive
connection of the test's own), "hold 1|0" (another program holds it alone), "lock 1|0" (another program shares it and is in a transaction), "text" (the NDEF message on it),
"down", "up" (pcscd and its readers go, come back).
Lines on stdout: "apdu READER HEX" each command a card or reader gets, "state ..." answers."""
import ctypes, os, signal, socket, struct, subprocess, sys, threading
O, P = sys.argv[1], sys.argv[2]
NAME = sys.argv[3] if len(sys.argv) > 3 else 'ACME Contactless Reader'
OK, NO = b'\x90\x00', b'\x6a\x82'
lock = threading.Lock()
def out(*a):
    with lock: print(*a, flush=True)
def uri(s): p = b'\x00' + s.encode(); return bytes([0xD1, 1, len(p)]) + b'U' + p
def atr(hist):
    a = bytes([0x3B, 0x80 | len(hist), 0x80, 0x01]) + hist; x = 0
    for b in a[1:]: x ^= b
    return a + bytes([x])
def storage(standard, name): return atr(bytes.fromhex('804f0ca000000306') + bytes([standard]) + struct.pack('>H', name) + bytes(4))
def tlv(m): return b'\x03' + bytes([len(m)]) + m + b'\xfe'
def ndef(b):
    i = 0
    while i + 1 < len(b) and b[i] != 3: i += 1 if b[i] == 0 else 2 + b[i + 1]
    return b[i + 2:i + 2 + b[i + 1]] if i + 1 < len(b) else b''

class Storage:   # a card without a file system behind PC/SC part 3's commands of a reader
    size, blocks, transparent = 4, 0, None
    def __init__(self): self.mem = bytearray(self.size * self.blocks)
    def put(self, block, data): self.mem[block * self.size:block * self.size + len(data)] = data
    def allowed(self, block): return True
    def apdu(self, c):
        if c[:3] == b'\xff\xca\x00': return self.uid + OK
        if c[:2] == b'\xff\xb0':
            a, n = c[3] * self.size, c[4]
            return bytes(self.mem[a:a + n]) + OK if a + n <= len(self.mem) and self.allowed(c[3]) else NO
        if c[:2] == b'\xff\xd6':
            a, n = c[3] * self.size, c[4]
            if n != self.size or a + n > len(self.mem) or not self.allowed(c[3]): return NO
            self.mem[a:a + n] = c[5:5 + n]; return OK
        if c[:3] == b'\xff\xc2\x00' and self.transparent:
            if c[3] == 0: return bytes.fromhex('c003009000') + OK
            f = c[7:7 + c[6]]; r = self.transparent.get(f)
            return bytes.fromhex('c003009000') + (b'\x97' + bytes([len(r)]) + r if r else b'') + OK
        return b'\x6a\x81'
class Ntag(Storage):   # NTAG213
    atr, uid, blocks = storage(3, 3), bytes.fromhex('04a1b2c3d4e580'), 45
    transparent = {b'\x60': bytes.fromhex('0004040201000f03')}
    def __init__(self):
        super().__init__(); self.put(0, self.uid[:3] + b'\x9f' + self.uid[3:] + bytes(1)); self.put(3, bytes.fromhex('e1101200')); self.put(4, tlv(uri('ahldev://one?x=1')))
    def text(self): return ndef(bytes(self.mem[16:]))
class Blank(Ntag):   # MIFARE Ultralight from the factory
    uid, blocks, transparent = bytes.fromhex('04111213141580'), 16, None
    def __init__(self): super().__init__(); self.mem[12:] = bytes(4) + b'\xff' * 8 + bytes(40)
class Mfc(Storage):   # MIFARE Classic 1K: a MAD and an NDEF message in sector 1
    atr, uid, size, blocks = storage(3, 1), bytes.fromhex('a1b2c3d4'), 16, 64
    def __init__(self):
        super().__init__(); self.open, self.key = None, None
        self.put(1, bytes.fromhex('140103e103e103e103e103e103e103e1')); self.put(2, bytes.fromhex('03e1') * 8); self.put(4, tlv(uri('ahldev://mfc')))
        for s in range(16): self.put(4 * s + 3, bytes.fromhex(('a0a1a2a3a4a5787788c1' if s == 0 else 'd3f7d3f7d3f77f078840') + 'ff' * 6))
    def allowed(self, block): return self.open == block // 4
    def apdu(self, c):
        if c[:2] == b'\xff\x82': self.key = c[5:11]; return OK
        if c[:2] == b'\xff\x86':
            t = self.mem[(c[7] // 4 * 4 + 3) * 16:][:16]; good = self.key == bytes(t[:6] if c[8] == 0x60 else t[10:])
            self.open = c[7] // 4 if good else None; return OK if good else b'\x63\x00'
        return super().apdu(c)
    def text(self): return ndef(bytes(self.mem[64:112]))
class Icode(Storage):   # ICODE SLIX, NFC Forum type 5
    atr, uid, blocks = storage(0x0B, 0x14), bytes.fromhex('0102030405500104e0')[1:], 28
    def __init__(self): super().__init__(); self.put(0, bytes.fromhex('e1400e00')); self.put(1, tlv(uri('ahldev://icode')))
    def text(self): return ndef(bytes(self.mem[4:]))
class Desfire:   # ISO 14443-4 type A, NFC Forum type 4
    atr, uid = atr(b'\x80'), bytes.fromhex('04a2b3c4d5e680')
    def __init__(self):
        m = uri('ahldev://desfire'); self.f = {0xE103: bytearray(bytes.fromhex('000f20003b00340406e104010000 00'.replace(' ', ''))), 0xE104: bytearray(struct.pack('>H', len(m)) + m).ljust(256, b'\0')}
        self.app = self.cur = None
    def apdu(self, c):
        if c[:3] == b'\xff\xca\x00': return self.uid + OK
        if c[:3] == b'\xff\xca\x01': return bytes.fromhex('0675778102') + b'\x80' + OK
        if c[0] == 0xFF: return b'\x6a\x81'
        if c[:4] == bytes.fromhex('00a40400'): self.app = c[5:5 + c[4]] == bytes.fromhex('d2760000850101'); return OK if self.app else NO
        if c[:4] == bytes.fromhex('00a4000c') and self.app: self.cur = struct.unpack('>H', c[5:7])[0]; return OK if self.cur in self.f else NO
        if c[:2] == b'\x00\xb0' and self.cur in self.f: a = c[2] << 8 | c[3]; return bytes(self.f[self.cur][a:a + (c[4] or 256)]) + OK
        if c[:2] == b'\x00\xd6' and self.cur in self.f: a = c[2] << 8 | c[3]; self.f[self.cur][a:a + c[4]] = c[5:5 + c[4]]; return OK
        if c[:2] == b'\x80\xee': return c[5:5 + c[4]] + OK   # an echo
        if c[:2] == b'\x80\xef': return bytes(i & 255 for i in range(256)) + OK
        return b'\x6d\x00'
    def text(self): f = self.f[0xE104]; return bytes(f[2:2 + struct.unpack('>H', f[:2])[0]])
class TypeB:   # as an identity card: no NDEF
    atr, uid = atr(bytes.fromhex('0011223377818100')), bytes.fromhex('5a6b7c8d')
    def apdu(self, c): return self.uid + OK if c[:3] == b'\xff\xca\x00' else b'\x6a\x81' if c[0] == 0xFF else NO
    def text(self): return b''
class Contact:
    atr = bytes.fromhex('3b9f95811fc3')
    def apdu(self, c): return b'\x6d\x00'
KINDS = dict(ntag=Ntag, blank=Blank, desfire=Desfire, typeb=TypeB, mfc=Mfc, icode=Icode)

class Reader:   # vpcd's side of a card: 2 bytes of length, a control byte or an APDU
    def __init__(self, name, card=None):
        self.name, self.card = name, card
        self.s = socket.socket(); self.s.bind(('127.0.0.1', 0)); self.s.listen(4); self.port = self.s.getsockname()[1]
        threading.Thread(target=self.serve, daemon=True).start()
    def serve(self):
        while True:
            c, _ = self.s.accept(); threading.Thread(target=self.talk, args=(c,), daemon=True).start()
    def talk(self, c):
        try:
            while True:
                h = c.recv(2, socket.MSG_WAITALL)
                if len(h) < 2: return
                n = struct.unpack('>H', h)[0]; d = c.recv(n, socket.MSG_WAITALL) if n else b''
                card = self.card
                if n == 1:
                    if d == b'\x04' and not card: return   # none there: the connection ends
                    if d == b'\x04': c.sendall(struct.pack('>H', len(card.atr)) + card.atr)
                    continue
                out('apdu', self.name, d.hex())
                r = card.apdu(d) if card else b'\x6f\x00'; c.sendall(struct.pack('>H', len(r)) + r)
        except OSError: pass
        finally: c.close()

R = [Reader('nfc'), Reader('contact', Contact())]
SHOWN = [x for x in zip((NAME, 'ACME Smart Card Terminal'), R, (0, 1)) if x[0] != '-']
sock = O + '/pcscd.comm'
if os.path.exists(sock): os.unlink(sock)
with open(O + '/pcscd.conf', 'w') as f:
    for n, r, i in SHOWN: f.write('FRIENDLYNAME "%s"\nDEVICENAME 127.0.0.1:%d\nLIBPATH %s/lib/libifdvpcd%d.so\nCHANNELID %d\n\n' % (n, r.port, P, i, r.port))
l = socket.socket(socket.AF_UNIX); l.bind(sock); l.listen(16)
def child(): os.dup2(l.fileno(), 3); ctypes.CDLL(None).prctl(1, signal.SIGKILL)   # systemd's way to hand a daemon its socket
def start(): return subprocess.Popen(['/bin/sh', '-c', 'export LISTEN_FDS=1 LISTEN_PID=$$; exec %s/sbin/pcscd -f -c %s/pcscd.conf' % (P, O)], stdout=open(O + '/pcscd.log', 'a'), stderr=subprocess.STDOUT, pass_fds=(3,), preexec_fn=child)
d = start()
os.environ['PCSCLITE_CSOCK_NAME'] = sock; os.environ['LD_LIBRARY_PATH'] = P + '/lib'
L = ctypes.CDLL(P + '/lib/libpcsclite_real.so.1'); W, H = ctypes.c_ulong, ctypes.c_long
L.SCardEstablishContext.argtypes = [W, ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(H)]; L.SCardConnect.argtypes = [H, ctypes.c_char_p, W, W, ctypes.POINTER(H), ctypes.POINTER(W)]
L.SCardDisconnect.argtypes = [H, W]; L.SCardBeginTransaction.argtypes = [H]; L.SCardReleaseContext.argtypes = [H]
def connect(share=1):
    x, c, p = H(), H(), W()
    L.SCardEstablishContext(2, None, None, x)
    r = L.SCardConnect(x, (NAME + ' 00 00').encode(), share, 3, c, p) & 0xFFFFFFFF
    if r: L.SCardReleaseContext(x)
    return r, x, c
held = None
out('ready')
for line in sys.stdin:
    w = line.split()
    if not w: continue
    if w[0] == 'tag': R[0].card = KINDS[w[1]](); out('state on', w[1])
    elif w[0] == 'untag': R[0].card = None; out('state off')
    elif w[0] == 'text': out('state text', (R[0].card.text() if R[0].card else b'').hex())
    elif w[0] == 'alone':
        r, x, c = connect(); out('state alone %08x' % r)
        if r == 0: L.SCardDisconnect(c, 0); L.SCardReleaseContext(x)
    elif w[0] == 'down': d.kill(); d.wait(); out('state down')
    elif w[0] == 'up': d = start(); out('state up')
    elif w[0] in ('hold', 'lock'):
        if w[1] == '1':
            held = connect(1 if w[0] == 'hold' else 2)
            if w[0] == 'lock' and held[0] == 0: held = (L.SCardBeginTransaction(held[2]) & 0xFFFFFFFF,) + held[1:]
            out('state held %08x' % held[0])
        elif held: L.SCardDisconnect(held[2], 0); L.SCardReleaseContext(held[1]); held = None; out('state released')
d.kill()
