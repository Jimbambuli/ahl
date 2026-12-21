# camhelper.py OUT.jpg WIDTH HEIGHT: the HAL's side of the camera helper's socket (ahl_camera.h), run as
# `ahl_camera 9 python3 -I camhelper.py ...`: device 0 streamed 2 s at 30/1, its first frame to OUT.jpg, its rate printed.
import array, os, socket, struct, sys, time
F = struct.Struct('<IiIIIIIIIIQ32s')   # struct ahl_camera_msg
ADDED, MODE, READY, FRAME, DONE, START, QUEUE, STOP = 1, 2, 3, 5, 6, 16, 17, 18
s = socket.socket(fileno=9)
out, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
def msg(t, camera=0, index=0, width=0, height=0, fps_num=0, fps_den=0, size=0): return F.pack(t, 0, camera, index, width, height, fps_num, fps_den, size, 0, 0, b'')
def recv():
    s.settimeout(10); return F.unpack(s.recv(F.size))
modes = {}
while True:
    m = recv()
    if m[0] == ADDED: print('added %u location %u name %s' % (m[2], m[9], m[11].split(b'\0')[0].decode())); modes[m[2]] = []
    if m[0] == MODE: modes[m[2]].append('%ux%u@%u/%u' % (m[4], m[5], m[6], m[7]))
    if m[0] == READY:
        print('ready %u modes %s' % (m[2], ' '.join(modes[m[2]])))
        if m[2] == 1: break
n, size = 4, w * h * 2
fd = os.memfd_create('buffers'); os.ftruncate(fd, n * size)
s.sendmsg([msg(START, 0, n, w, h, 30, 1, size)], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', [fd]))])
m = recv()
while m[0] != DONE: m = recv()
print('start status %d' % m[1])
if m[1] != 0: sys.exit(1)
for i in range(n): s.send(msg(QUEUE, 0, i))
times, first, end = [], None, time.monotonic() + 2
while time.monotonic() < end:
    m = recv()
    if m[0] != FRAME: continue
    times.append(m[10])
    if first is None: first = os.pread(fd, m[8], m[3] * size); open(out, 'wb').write(first)
    s.send(msg(QUEUE, 0, m[3]))
s.send(msg(STOP))
print('frames %d fps %.1f bytes %d' % (len(times), (len(times) - 1) * 1e9 / (times[-1] - times[0]) if len(times) > 1 else 0, len(first or b'')))
