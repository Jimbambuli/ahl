#!/usr/bin/python3 -I
"""The Codec2 HAL's side of its VA-API helper's socket (ahl_vaapi.h), run as `ahl_vaapi 9 CODEC... 9 -- python3 -I vaapihelper.py SMALL LARGE`
(tests/smoke/helpers.sh): kills the codec process, decodes two HEVC streams, encodes pictures of sizes that do and do not fit.
Prints "NAME: RESULT" per step."""
import fcntl, mmap, os, signal, socket, struct, sys, time

M = struct.Struct('<IiQ5I6II8I2I4B8H2I2H')   # ahl_vaapi_msg
PROBE, OPEN, INPUT, DECODE, FRAME, DONE, ENCODE, LOST = 1, 2, 3, 4, 5, 8, 9, 12
AVC, HEVC = 0, 1
NV12 = 0x3231564e
control = socket.socket(fileno=9)
control.settimeout(20)
tag = 0


def message(kind, status=0, tag=0, size=0, flags=0, width=0, height=0, offset=(0, 0, 0), pitch=(0, 0, 0), fourcc=0, encoder=(0,) * 8):
    return M.pack(kind, status, tag, 0, size, flags, width, height, *offset, *pitch, fourcc, *encoder, 0, 0, 2, 2, 2, 0, *(0,) * 12)


def receive(s):
    data, fds, _, _ = socket.recv_fds(s, M.size, 1)
    if len(data) != M.size:
        raise EOFError('the helper is gone')
    return M.unpack(data), fds


def request(kind, status=0, flags=0):
    global tag
    tag += 1
    control.send(message(kind, status, tag, flags=flags))


def answer():
    """the answer to the last request, None if the codec process was lost"""
    while True:
        m, fds = receive(control)
        if m[0] == LOST:
            return None, fds
        if m[2] == tag:
            return m, fds


def ask(kind, status=0, flags=0):
    for _ in range(2):
        request(kind, status, flags)
        m, fds = answer()
        if m:
            return m[1], fds
    return 'lost', []


def step(name, run):
    try:
        r = run()
    except (OSError, EOFError) as e:
        r = f'{type(e).__name__} {e}'
    print(f'{name}: {r}', flush=True)


def codec():
    """the codec process: below its sandbox's bwrap, which the helper starts, this process' child"""
    def children(parent):
        for p in filter(str.isdigit, os.listdir('/proc')):
            try:
                with open(f'/proc/{p}/stat') as f:
                    if int(f.read().rpartition(')')[2].split()[1]) == parent:
                        yield int(p)
            except OSError:
                pass
    def below(parent):
        for p in children(parent):
            yield p
            yield from below(p)
    return next(p for p in below(os.getpid()) if open(f'/proc/{p}/comm').read().startswith('ahl_vaapi_codec'))


def sees():
    ask(PROBE)
    p = codec()
    has = lambda path: 'yes' if os.path.exists(f'/proc/{p}/root{path}') else 'no'
    net = ' '.join(l.split(':')[0].strip() for l in open(f'/proc/{p}/net/dev') if ':' in l)
    return f"home {has(os.environ['HOME'])}, data {has(os.environ['AHL_RUN'])}, net {net}, gpu {has('/dev/dri')}"


def killed():
    os.kill(codec(), signal.SIGKILL)
    time.sleep(0.5)
    return 'answered' if ask(PROBE)[0] == mask else 'not answered'


def taken():
    p = codec()
    os.kill(p, signal.SIGSTOP)
    request(PROBE)
    os.kill(p, signal.SIGKILL)
    if answer()[0] is not None:
        return 'not told'
    return 'answered' if ask(PROBE)[0] == mask else 'not answered'


def session(kind, flags=0):
    status, fds = ask(OPEN, kind, flags)
    if status != 0 or not fds:
        raise OSError(f'open {status}')
    s = socket.socket(fileno=fds[0])
    s.settimeout(30)
    return s


def decode(path):
    data = open(path, 'rb').read()
    fd = os.memfd_create('input')
    os.write(fd, data)
    s = session(HEVC)
    socket.send_fds(s, [message(INPUT, size=len(data))], [fd])
    s.send(message(DECODE, size=len(data), flags=1))
    out = []
    while True:
        m, _ = receive(s)
        if m[0] == DONE:
            return ' '.join(out + [f'done {m[1]}'])
        out.append(f'{m[6]}x{m[7]}')


def dmabuf(width, height):
    """a black NV12 picture as minigbm makes a buffer; its rows' length"""
    pitch = (width + 255) & ~255
    size = (pitch * height * 3 // 2 + 4095) & ~4095
    fd = os.memfd_create('picture', os.MFD_ALLOW_SEALING)
    os.truncate(fd, size)
    with mmap.mmap(fd, size) as m:
        m[pitch * height:pitch * height * 3 // 2] = b'\x80' * (pitch * height // 2)
    fcntl.fcntl(fd, 1033, 2)   # F_ADD_SEALS, F_SEAL_SHRINK
    with open('/dev/udmabuf', 'wb', buffering=0) as u:
        return fcntl.ioctl(u, 0x40187542, bytearray(struct.pack('<IIQQ', fd, 1, 0, size)), True), pitch   # UDMABUF_CREATE


def encode(s, buffer, pitch, width, height):
    settings = (1000000, 0, 30, 30, 1, 77, 0, 0)
    socket.send_fds(s, [message(ENCODE, tag=1, width=width, height=height, offset=(0, pitch * height, 0), pitch=(pitch, pitch, 0),
                                fourcc=NV12, encoder=settings)], [buffer])
    while True:
        m, fds = receive(s)
        for fd in fds:
            os.close(fd)
        if m[0] == DONE:
            return m[1]


mask = ask(PROBE)[0]
print('mask:', mask, flush=True)
if mask:
    step('sees', sees)
    step('killed', killed)
    step('taken', taken)
if mask >> HEVC & 1:
    step('small', lambda: decode(sys.argv[1]))
    step('large', lambda: decode(sys.argv[2]))
if mask >> 8 + AVC & 1:
    encoder = session(AVC, 1)
    step('encode', lambda: encode(encoder, *dmabuf(640, 480), 640, 480))
    step('resize', lambda: encode(encoder, *dmabuf(1280, 720), 1280, 720))
    encoder.close()
    encoder = session(AVC, 1)
    step('short', lambda: encode(encoder, dmabuf(640, 480)[0], 1280, 1280, 720))
