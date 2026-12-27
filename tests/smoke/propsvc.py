#!/usr/bin/python3 -I
"""Clients of the property service that do not keep to its protocol, then one that does (tests/smoke/propsvc.sh).
Writes "NAME: RESULT SECONDS" per proper client: its result (0 = set) and how long it waited; at the end the property's value.
usage: propsvc.py FILE"""
import socket, struct, subprocess, sys, time

sys.stdout = sys.stderr = open(sys.argv[1], 'w', buffering=1)

PROP_MSG_SETPROP2 = 0x00020001


def connect():
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.connect('/dev/socket/property_service')
    s.settimeout(20)
    return s


def message(name, value):
    n, v = name.encode(), value.encode()
    return struct.pack('<II', PROP_MSG_SETPROP2, len(n)) + n + struct.pack('<I', len(v)) + v


def proper(step):
    t = time.monotonic()
    try:
        s = connect()
        s.sendall(message('debug.ahl.propsvc', step))
        r = struct.unpack('<I', s.recv(4))[0]
    except (OSError, struct.error) as e:
        r = type(e).__name__
    print(f'{step}: {r} {time.monotonic() - t:.1f}', flush=True)


proper('before')
for i in range(50):   # gone before the answer
    s = connect()
    s.sendall(message('debug.ahl.propsvc', str(i)))
    s.close()
proper('gone')
silent = connect()
proper('silent')
half = connect()   # keeps sending, never ends its message
half.sendall(struct.pack('<II', PROP_MSG_SETPROP2, 60000))
half.settimeout(0.3)
end = time.monotonic() + 1.5
while time.monotonic() < end:
    half.sendall(b'x')
    time.sleep(0.3)
proper('half')
print('value:', subprocess.run(['/system/bin/getprop', 'debug.ahl.propsvc'], env={}, capture_output=True, text=True).stdout.strip(), flush=True)
