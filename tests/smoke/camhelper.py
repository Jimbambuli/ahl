# camhelper.py: the HAL's side of the camera helper's socket (ahl_camera.h), run as `ahl_camera 9 python3 -I camhelper.py`
# without PipeWire: the helper names no device (an ADDED message each would be printed), the socket stays open for 3 s.
import socket, struct, sys
F = struct.Struct('<IiIIIIIIIIQ32s')   # struct ahl_camera_msg
ADDED = 1
s = socket.socket(fileno=9)
s.settimeout(3)
try:
    while True:
        m = F.unpack(s.recv(F.size))
        if m[0] == ADDED: print('added %u' % m[2])
except socket.timeout:
    print('no device within 3 s')
