#!/usr/bin/python3 -I
"""The camera HAL's side of its helper's socket (ahl_camera.h): camhelper.py OUTDIR COMMAND..., COMMAND's standard input is the helper's end
(tests/smoke/camhelper.sh). Prints "NAME: RESULT" per step; a frame of each camera in OUTDIR/NAME.jpg.
--none in OUTDIR's place: whether the helper names no device within 3 s (tests/smoke/cam.sh, without PipeWire)."""
import json, os, select, socket, struct, subprocess, sys, time

M = struct.Struct('<IiIIIIIIIIQ32s')   # ahl_camera_msg
ADDED, MODE, READY, REMOVED, FRAME, DONE, START, QUEUE, STOP = 1, 2, 3, 4, 5, 6, 16, 17, 18
out = sys.argv[1]
s, theirs = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
helper = subprocess.Popen(sys.argv[2:], stdin=theirs)
theirs.close()
devices, frames, done = {}, {}, {}


def say(name, *what):
    print(f'{name}:', *what, flush=True)


def until(true, limit=15):
    """takes messages until TRUE() or the time is over"""
    end = time.monotonic() + limit
    while not true():
        if not select.select([s], [], [], max(0, end - time.monotonic()))[0]:
            return False
        b = s.recv(200)
        if not b:
            raise EOFError('the helper has ended')
        m = M.unpack(b)
        kind, status, device = m[:3]
        if kind == ADDED:
            devices[device] = {'name': m[11].split(b'\0')[0].decode(), 'modes': [], 'ready': False}
        elif kind == MODE:
            devices[device]['modes'].append(m[4:8])
        elif kind == READY:
            devices[device]['ready'] = True
        elif kind == REMOVED:
            devices.pop(device)
        elif kind == FRAME:
            frames.setdefault(device, []).append((m[3], m[8], m[10]))
        elif kind == DONE:
            done.setdefault(device, []).append(status)
    return True


def request(kind, device, index=0, mode=(0, 0, 0, 0), size=0, fd=None):
    b = M.pack(kind, 0, device, index, *mode, size, 0, 0, b'')
    socket.send_fds(s, [b], [] if fd is None else [fd])


def answer(device):
    if not until(lambda: done.get(device)):
        raise TimeoutError('no answer')
    return done[device].pop(0)


def start(device, mode=None, buffers=4, short=0):
    mode = mode or devices[device]['modes'][0]
    size = (mode[0] * mode[1] * 2 + 4095) & ~4095
    fd = os.memfd_create('buffers')
    os.truncate(fd, buffers * size - short)
    frames[device] = []
    request(START, device, buffers, mode, size, fd)
    return fd, size


def steady(device, at=0):
    """until a frame of DEVICE came at the camera's pace, 15 a second: its next one is some time off. After a start the test camera sends those it is late with at once;
    GStreamer's sink crashes when its stream ends while it sends one, stays there in its fault handler and holds up all of PipeWire (pipewiresink 1.6.12)"""
    while until(lambda: frames[device], 5):
        index, n, now = frames[device].pop(0)
        request(QUEUE, device, index)
        if at and now - at > 40 * 10**6:
            return
        at = now
    raise TimeoutError('no steady frames')


def stream(device, count):
    """the last of COUNT frames"""
    fd, size = start(device)
    status = answer(device)
    if status:
        return None, f'start {status}'
    for i in range(4):
        request(QUEUE, device, i)
    for seen in range(count):
        if not until(lambda: frames[device], 5):
            return None, f'{seen} frames'
        index, n, at = frames[device].pop(0)
        late = time.monotonic_ns() - at
        jpeg = os.pread(fd, n, index * size)
        request(QUEUE, device, index)
    steady(device, at)
    request(STOP, device)
    os.close(fd)
    if answer(device) or n > size or not 0 <= late < 10**9:
        return None, 'not as told'
    return jpeg, f'{n} bytes'


def below(parent):
    for p in filter(str.isdigit, os.listdir('/proc')):
        try:
            f = open(f'/proc/{p}/stat').read()
        except OSError:
            continue
        if int(f.rpartition(')')[2].split()[1]) == parent:
            yield int(p), f[f.index('(') + 1:f.rindex(')')]
            yield from below(int(p))


def sees():
    p = next(p for p, name in below(os.getpid()) if name == 'ahl_camera')
    has = lambda path: 'yes' if os.path.exists(f'/proc/{p}/root{path}') else 'no'
    net = ' '.join(l.split(':')[0].strip() for l in open(f'/proc/{p}/net/dev') if ':' in l)
    status = dict(l.rstrip('\n').split(':\t', 1) for l in open(f'/proc/{p}/status') if ':\t' in l)
    video = 'yes' if any(n.startswith('video') for n in os.listdir(f'/proc/{p}/root/dev')) else 'no'
    return (f"home {has(os.environ['HOME'])}, runtime {has(os.environ['XDG_RUNTIME_DIR'])}, net {net}, video {video}, "
            f"NoNewPrivs {status['NoNewPrivs']}, Seccomp {status['Seccomp']}, CapBnd {int(status['CapBnd'], 16)}")


def refused():
    start(0, short=1)
    a = answer(0)
    start(0, mode=(99, 99, 30, 1))
    return f'{a} {answer(0)}'


def busy():
    start(0)
    answer(0)
    start(1)
    r = answer(1)
    for i in range(4):
        request(QUEUE, 0, i)
    steady(0)
    request(STOP, 0)
    answer(0)
    return r


def stopped():
    start(0)
    request(STOP, 0)
    return f'{answer(0)} {answer(0)}'


def wrong():
    s.send(b'short')
    request(QUEUE, 0, 99)
    request(QUEUE, 77, 1)
    request(STOP, 2**32 - 1)
    return 'goes on' if stream(0, 2)[0] else 'no frames'


def failed():
    """a stream that fails while its camera stays: the helper's node is destroyed from outside, the device goes and comes and streams again"""
    start(0)
    if answer(0):
        return 'not started'
    for i in range(4):
        request(QUEUE, 0, i)
    steady(0)
    props = lambda o: (o.get('info') or {}).get('props') or {}
    nodes = [o['id'] for o in json.loads(subprocess.check_output(['pw-dump'])) if props(o).get('media.class') == 'Stream/Input/Video']
    if len(nodes) != 1:
        return f'{len(nodes)} streams'
    subprocess.check_call(['pw-cli', 'destroy', str(nodes[0])], stdout=subprocess.DEVNULL)
    gone = until(lambda: 0 not in devices, 10)
    come = until(lambda: 0 in devices and devices[0]['ready'], 10)
    return f"{'gone' if gone else 'stays'}, {'come' if come else 'not come'}, {'streams' if come and stream(0, 3)[0] else 'no frames'}"


def again():
    before = len(devices)
    open(f'{out}/again', 'w').close()
    gone = until(lambda: not devices, 30)
    come = until(lambda: len(devices) == 2 and all(d['ready'] for d in devices.values()), 30)
    return f"gone {before if gone else 'no'}, come {len(devices)}, {'streams' if come and stream(0, 3)[0] else 'no frames'}"


if out == '--none':
    print('a device' if until(lambda: devices, 3) else 'no device within 3 s')
    s.close()
    sys.exit(helper.wait(10))
until(lambda: len(devices) == 12 and all(d['ready'] for d in devices.values()))
say('devices', len(devices))
for device in [d for d in sorted(devices) if d != 1]:
    name = devices[device]['name'].removeprefix('AHL-')
    jpeg, what = stream(device, 5)
    say(name, what)
    if jpeg:
        with open(f'{out}/{name}.jpg', 'wb') as f:
            f.write(jpeg)
for step in sees, refused, busy, wrong, failed, stopped, again:   # (stopped ends a stream at any moment, see steady: PipeWire starts anew after it)
    try:
        say(step.__name__, step())
    except (OSError, EOFError, StopIteration, KeyError) as e:
        say(step.__name__, type(e).__name__, e)
s.close()
say('end', 'ended', helper.wait(10))
