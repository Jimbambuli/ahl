#!/usr/bin/python3 -I
"""The Bluetooth helper alone against the fake BlueZ (btfake.py): this program is the service at the other end of its socket (ahl_bluetooth.h).
What the stack app does not bring about in the world's test (bt.sh): messages of another form, an adapter that is pulled out, sessions that end in the
middle of something, a service that dies.
usage: bthelper.py OUTDIR HELPER...   HELPER: the command that serves its standard input. Lines "ok|FAIL WHAT" on stdout, exit 0: all ok"""
import errno, os, select, signal, socket, struct, subprocess, sys, time
O, HELPER = sys.argv[1], sys.argv[2:]
HERE = os.path.dirname(os.path.abspath(__file__))
HELLO, ADAPTER, POWER, START, STOP, DEVICE, GONE, LIST, BYE, PAIR, CANCEL, REMOVE, CONNECT, DISCONNECT, DATABASE, READ, WRITE, SUBSCRIBE, VALUE = range(1, 20)
P_REGISTER, P_UNREGISTER, P_CONNECT, P_CONNECTION, P_DISCONNECT, P_RELEASED, A_REGISTER, A_UNREGISTER, A_RELEASED = range(20, 29)
S_ADD, S_REMOVE, S_READ, S_WRITE, S_RESPOND, S_SUBSCRIBED, S_NOTIFY = range(29, 36)
HCI, D = '/org/bluez/hci0', 'org.bluez.Device1'
LE, CL = bytes.fromhex('c00000000001') + b'\2', bytes.fromhex('000000000002') + b'\0'
P_LE, P_CL = HCI + '/dev_C0_00_00_00_00_01', HCI + '/dev_00_00_00_00_00_02'
UUID = lambda x: bytes.fromhex('%08x00001000800000805f9b34fb' % x)
blob = lambda x: struct.pack('<H', len(x)) + x
bad = 0
def chk(what, ok, more=''):
    global bad; bad |= not ok; print('ok  ' if ok else 'FAIL', what, '' if ok else more, flush=True)

class Fake:
    def __init__(self, name):
        self.log = open(O + '/' + name + '.log', 'w+'); self.bus = O + '/sysbus'
        if os.path.exists(self.bus): os.unlink(self.bus)
        self.p = subprocess.Popen([sys.executable, '-I', HERE + '/btfake.py', self.bus], stdin=subprocess.PIPE, stdout=self.log, stderr=subprocess.STDOUT, text=True)
        self.wait('bus unix')
    def lines(self): return open(self.log.name).read().splitlines()
    def count(self, what): return sum(what in l for l in self.lines())
    def wait(self, what, n=1, s=10):
        end = time.time() + s
        while time.time() < end:
            if self.count(what) >= n: return True
            time.sleep(0.02)
        return False
    def __call__(self, c): self.p.stdin.write(c + '\n'); self.p.stdin.flush(); time.sleep(0.1)
    def state(self): n = self.count('state '); self('state'); self.wait('state ', n + 1); return [l for l in self.lines() if l.startswith('state ')][-1]
    def end(self): self.p.stdin.close(); self.p.wait()

class Helper:
    def __init__(self, fake):
        self.s, other = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET); self.seq, self.events, self.replies = 0, [], {}
        env = dict(os.environ, DBUS_SYSTEM_BUS_ADDRESS='unix:path=' + fake.bus)
        self.p = subprocess.Popen(HELPER, stdin=other, env=env, stderr=open(O + '/helper.log', 'a')); other.close()
    def raw(self, m): self.s.send(m)
    def ask(self, t, body=b''): self.seq += 1; self.raw(struct.pack('<IIiI', t, self.seq, 0, len(body)) + body); return self.seq
    def take(self, s):
        if not select.select([self.s], [], [], s)[0]: return False
        m, fds, _, _ = socket.recv_fds(self.s, 65536, 4)
        if not m: raise EOFError('the helper ended')
        t, seq, status, n = struct.unpack_from('<IIiI', m)
        assert n == len(m) - 16
        if seq: self.replies[seq] = (status, m[16:])
        else: self.events.append((t, m[16:], fds))
        return True
    def answer(self, seq, s=10):
        end = time.time() + s
        while seq not in self.replies and time.time() < end: self.take(0.1)
        return self.replies.pop(seq, (None, b''))
    def do(self, t, body=b'', s=10): return self.answer(self.ask(t, body), s)
    def event(self, t, is_=lambda b: True, s=5):
        end = time.time() + s
        while True:
            for e in self.events:
                if e[0] == t and is_(e[1]): self.events.remove(e); return e
            if time.time() > end: return None
            self.take(0.1)
    def quiet(self, s):
        end = time.time() + s
        while time.time() < end: self.take(0.05)
    def hello(self): return self.do(HELLO, struct.pack('<I', 1))
    def end(self, s=5): self.s.close(); return self.p.wait(s)

for f in ('helper.log', 'bonds'):
    if os.path.exists(O + '/' + f): os.unlink(O + '/' + f)
f = Fake('fake1'); h = Helper(f)

# messages of another form
chk('no session yet: refused', h.do(LIST)[0] == -errno.EPROTO)
chk('a session of another version is refused', h.do(HELLO, struct.pack('<I', 2))[0] == -errno.EPROTO)
r, b = h.hello()
chk('a session: the adapter with its reply', r == 0 and b[:8] == bytes([1, 1, 3, 0, 1, 5, 251, 3]) and b'Computer' in b, (r, b))
h.raw(b'\1\2\3'); h.raw(struct.pack('<IIiI', LIST, 77, 0, 9))
chk('a message without a header does no harm, one of another length is refused', h.answer(77)[0] == -errno.EINVAL)
chk('an unknown request, and an event of its own', h.do(99)[0] == -errno.EOPNOTSUPP and h.do(DEVICE)[0] == -errno.EOPNOTSUPP)
chk('requests cut anywhere are refused', all(h.do(WRITE, (LE + struct.pack('<HBB', 0x21, 2, 1) + blob(b'abc'))[:n])[0] in (-errno.EINVAL, -errno.ENOENT) for n in range(16)))
chk('the devices, then the reply', h.do(LIST)[0] == 0 and sum(e[0] == DEVICE for e in h.events) == 4)
chk('a device BlueZ does not have', h.do(CONNECT, bytes(7))[0] == -errno.ENOENT)

# links and a GATT server
chk('a link: made', h.do(CONNECT, LE)[0] == 0 and f.count('Connect /dev_C0_00_00_00_00_01') == 1)
while h.do(DATABASE, LE)[0] == -errno.EAGAIN: time.sleep(0.05)
r, b = h.do(DATABASE, LE)
rows = [struct.unpack_from('<HHB16sH', b, 4 + 23 * i) for i in range(struct.unpack_from('<H', b, 2)[0])]
chk('its attributes', struct.unpack_from('<H', b)[0] == 185 and sorted(x[:3] for x in rows) == [(0x10, 0, 1), (0x11, 0x10, 2), (0x13, 0x11, 3), (0x20, 0, 1), (0x21, 0x20, 2), (0x23, 0x20, 2), (0x30, 0, 1), (0x31, 0x30, 2)] and (0x11, 0x10, 2, UUID(0x2a37), 0x12) in rows, rows)
chk('a read, a refused one', h.do(READ, LE + struct.pack('<HB', 0x21, 2)) == (0, b'\0' + blob(b'alt')) and h.do(READ, LE + struct.pack('<HB', 0x23, 2)) == (0, b'\x0f' + blob(b'')))
chk('a write', h.do(WRITE, LE + struct.pack('<HBB', 0x21, 2, 1) + blob(b'neu')) == (0, b'\0') and h.do(READ, LE + struct.pack('<HB', 0x21, 2)) == (0, b'\0' + blob(b'neu')))
chk('notifications come, and end', h.do(SUBSCRIBE, LE + struct.pack('<HB', 0x11, 1)) == (0, b'\0') and h.event(VALUE, lambda b: b[7:9] == b'\x11\0') is not None and h.do(SUBSCRIBE, LE + struct.pack('<HB', 0x11, 0)) == (0, b'\0'))
h.events.clear(); h.quiet(0.8); chk('... none after it', not any(e[0] == VALUE for e in h.events))
on, off = h.ask(SUBSCRIBE, LE + struct.pack('<HB', 0x11, 1)), h.ask(SUBSCRIBE, LE + struct.pack('<HB', 0x11, 0))
h.answer(on); h.answer(off); chk('subscribed and at once no more: BlueZ notifies nobody', ' notify 0 ' in f.state(), f.state())

# this world's pairing, and an adapter that is pulled out
chk("the desktop's pairing stays", h.do(REMOVE, LE)[0] == -errno.EPERM)
chk('a pairing', h.do(PAIR, CL)[0] == 0 and open(O + '/bonds').read() == '00:00:00:00:00:02\n')
f('unplug'); chk('the adapter is pulled out', h.event(ADAPTER, lambda b: b[0] == 0) is not None and h.do(LIST)[0] == -errno.ENETDOWN)
h.quiet(1.5); f('plug'); chk('... and back', h.event(ADAPTER, lambda b: b[0] == 1) is not None)
h.quiet(1.5); chk("... the world's pairing is still the world's", open(O + '/bonds').read() == '00:00:00:00:00:02\n')
f('die'); h.quiet(0.5); f('back'); h.quiet(1.5); chk('... also when bluetoothd ends and comes back', open(O + '/bonds').read() == '00:00:00:00:00:02\n')
chk('... it may remove it', h.do(REMOVE, CL)[0] == 0 and open(O + '/bonds').read() == '')
h.do(PAIR, CL); f('set %s %s Paired false' % (P_CL, D)); f('set %s %s Paired true' % (P_CL, D)); h.quiet(0.3)
chk('a pairing the desktop made anew is not', h.do(REMOVE, CL)[0] == -errno.EPERM and open(O + '/bonds').read() == '')

# discovery across sessions
f('slowstart 1'); a = h.ask(START, b'\0\0'); f.wait('StartDiscovery'); h.ask(BYE); h.hello(); b = h.ask(START, b'\0\0')
r = h.answer(b)[0]; chk('a session that ends while its discovery starts: the next one has a discovery', r == 0 and 'discovery 1' in f.state(), (r, f.state()))
f('slowstart 0'); chk('... and ends it', h.do(STOP)[0] == 0 and 'discovery 0' in f.state())
h.do(START, b'\0\0'); f('set %s org.bluez.Adapter1 Powered false' % HCI); f('set %s org.bluez.Adapter1 Powered true' % HCI); h.quiet(0.3)
r = h.do(START, b'\0\0')[0]; chk('the adapter was off: a discovery is a new one', r == 0 and 'discovery 1' in f.state(), (r, f.state())); h.do(STOP)

# what the world offers
def profile(n, role=1): return struct.pack('<I', n) + UUID(0x1101) + bytes([role, 0]) + blob(b'name')
chk('a server; the number is taken', h.do(P_REGISTER, profile(1))[0] == 0 and h.do(P_REGISTER, profile(1))[0] == -errno.EEXIST)
f('incoming %s hallo' % '00001101-0000-1000-8000-00805f9b34fb'); e = h.event(P_CONNECTION)
chk('... a connection with its socket', e is not None and e[1] == struct.pack('<I', 1) + CL and len(e[2]) == 1 and os.read(e[2][0], 10) == b'hallo', e); [os.close(x) for x in (e or (0, 0, []))[2]]
head = lambda n: struct.pack('<IBHIIhB', n, 5, 0, 0, 0, -32768, 0) + struct.pack('<H', 1) + UUID(0x180d) + bytes(2) + struct.pack('<HH', 1, 0x4c) + blob(b'ab') + bytes(2)
adv = lambda n: head(n) + bytes(4)
chk('an advertisement', h.do(A_REGISTER, adv(1))[0] == 0 and any("('Type', 'peripheral')" in l and "{76: [97, 98]}" in l for l in f.lines()))
r = [h.do(A_REGISTER, adv(n))[0] for n in range(2, 7)]; chk('... no more than BlueZ has room for', r == [0] * 4 + [-errno.EUSERS], r)
twice = head(9) + struct.pack('<H', 2) + (b'\1' + blob(b'x')) * 2 + bytes(2); chk('... no data type twice', h.do(A_REGISTER, twice)[0] == -errno.EINVAL)
one = lambda i, kind, u, fl, pe: struct.pack('<HB', i, kind) + u + struct.pack('<HH', fl, pe)
app = struct.pack('<IH', 1, 4) + one(1, 1, UUID(0xfff0), 1, 0) + one(2, 2, UUID(0xfff1), 0x1a, 0x11) + one(3, 3, UUID(0x2902), 0, 0x11) + one(4, 3, UUID(0x2901), 0, 1)
chk('a GATT service', h.do(S_ADD, app)[0] == 0 and any(l.startswith('application') and "'Flags': ['read', 'write', 'notify']" in l and l.count('GattDescriptor1') == 1 for l in f.lines()))
order = struct.pack('<IH', 3, 3) + one(20, 1, UUID(0xfff0), 1, 0) + one(27, 2, UUID(0xfff1), 2, 1) + one(25, 2, UUID(0xfff2), 2, 1)
chk('... its characteristics in the order they have (BlueZ gives the handles by it)', h.do(S_ADD, order)[0] == 0 and any(l.startswith('application') and -1 < l.find("gatt3/service'") < l.find("char001b': ") < l.find("char0019': ") for l in f.lines()) and h.do(S_REMOVE, struct.pack('<I', 3))[0] == 0)
chk('... a descriptor before its characteristic', h.do(S_ADD, struct.pack('<IH', 2, 2) + one(9, 1, UUID(1), 1, 0) + one(10, 3, UUID(2), 0, 1))[0] == -errno.EINVAL)
f('central read'); e = h.event(S_READ); n = struct.unpack_from('<I', e[1])[0]
chk('... a read is answered', e[1][4:] == struct.pack('<H', 2) + LE + struct.pack('<HH', 0, 185) and h.do(S_RESPOND, struct.pack('<IB', n, 0) + blob(b'wert'))[0] == 0 and f.wait("central read b'wert'"))
chk('... once', h.do(S_RESPOND, struct.pack('<IB', n, 0) + blob(b'wert'))[0] == -errno.ENOENT)
f('central notify'); e = h.event(S_SUBSCRIBED); chk('... a subscriber', e is not None and e[1][9] == 1 and h.do(S_NOTIFY, struct.pack('<H', 2) + LE + blob(b'*'))[0] == 0 and f.wait('central notified [42]'))
f('central unsubscribe'); e = h.event(S_SUBSCRIBED); chk('... no more', e is not None and e[1][9] == 0 and h.do(S_NOTIFY, struct.pack('<H', 2) + LE + blob(b'*'))[0] == -errno.ENOTCONN)
f('central write'); e = h.event(S_WRITE); chk('... its service goes while a write waits: refused', h.do(S_REMOVE, struct.pack('<I', 1))[0] == 0 and f.wait('not answered'))
h.ask(BYE); h.quiet(0.5); s = f.state(); chk('the session ends: nothing is left at BlueZ', 'discovery 0 notify 0 adverts 0 profiles 0 apps 0' in s, s)

# the service dies in the middle
h.hello(); n = f.count(' Disconnect /'); f('link %s false' % P_LE); chk('a link again', h.do(CONNECT, LE)[0] == 0)
os.kill(h.p.pid, signal.SIGSTOP); h.s.close(); os.kill(h.p.pid, signal.SIGCONT)
chk('the service dies: the link this world made is closed, the helper ends', h.p.wait(5) == 0 and f.wait(' Disconnect /dev_C0_00_00_00_00_01', n + 1) and 'connected []' in f.state(), f.state())
f.end(); sys.exit(bad)
