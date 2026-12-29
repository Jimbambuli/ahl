#!/usr/bin/python3 -I
"""soundhelper.py PULSE_SOCKET SERVER_PID HELPER: in the audio HAL's place beside HELPER (ahl_audio_pulse), its requests by ahl_audio.h.
Prints a line per finding (NAME VALUE...); ends SERVER_PID, a PulseAudio of the test's own."""
import json, mmap, os, select, signal, socket, struct, subprocess, sys, time
pulse, server = sys.argv[1], int(sys.argv[2])
s, end = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
helper = subprocess.Popen([sys.argv[3], 'serve'], stdin=end, env={**os.environ, 'PULSE_SERVER': 'unix:' + pulse})
end.close()
HEAD, DEVICE, HDMI = struct.Struct('=IIiI7I'), struct.Struct('=BB128s128s64s'), 'alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__hdmi-stereo-'
devices, count = [], 0

def text(b): return b.split(b'\0')[0].decode()

def take(t):
    """a message, None after t seconds; DEVICES is kept"""
    global devices
    if not select.select([s], [], [], t)[0]: return None
    b, fds, _, _ = socket.recv_fds(s, 16384, 1)
    if struct.unpack_from('=I', b)[0] == 17:
        n = struct.unpack_from('=I', b, 4)[0]
        devices = [(d[1], text(d[2]), text(d[4])) for d in (DEVICE.unpack_from(b, 8 + i * DEVICE.size) for i in range(n))]
        return ()
    return HEAD.unpack_from(b), fds

def ask(kind, stream=0, is_input=0, device=''):
    global count
    count += 1
    s.send(HEAD.pack(kind, count, 0, stream, 0, is_input, 48000, 2, 1, 960, 0) + bytes(1024) + device.encode()[:63].ljust(64, b'\0'))
    while True:
        r = take(5)
        if r is None: sys.exit('no answer')
        if r and r[0][1] == count: return r[0][2], r[0][3], r[1]

def pactl(*a): return subprocess.run(['pactl', *a], env={**os.environ, 'PULSE_SERVER': 'unix:' + pulse}, capture_output=True, text=True).stdout
def listed(what): return json.loads(pactl('-f', 'json', 'list', what) or '[]')
def until(t, what):
    end = time.monotonic() + t
    while not what() and time.monotonic() < end: take(0.1)
    return what()

def capture():
    status, stream, fds = ask(1, is_input=1)
    m = mmap.mmap(fds[0], 4096)
    return stream, lambda: struct.unpack_from('=I', m, 136)[0]   # ahl_audio_shared.state

for i in range(20): ask(2, ask(1)[1])
source = pactl('load-module', 'module-pipe-source', 'source_name=mic', 'file=' + os.path.dirname(pulse) + '/mic').strip()
until(2, lambda: False)
for i in range(20): ask(2, ask(1, is_input=1)[1])
until(2, lambda: False)
print('left', len(listed('sink-inputs')), len(listed('source-outputs')))

for i in '12': pactl('load-module', 'module-null-sink', 'norewinds=1', 'sink_name=' + HDMI + i)
until(5, lambda: len(devices) == 2)
sinks = {i['index']: i['name'] for i in listed('sinks')}
for kind, name, address in sorted(devices):
    stream = ask(1, device=address)[1]
    until(1, lambda: False)
    print('hdmi', kind, name[-1], address, *(sinks[i['sink']][-1] for i in listed('sink-inputs')))
    ask(2, stream)

pactl('unload-module', source)
until(2, lambda: False)
stream, state = capture()
print('no source', state())
os.kill(server, signal.SIGKILL)
until(5, lambda: state() != 1)
print('no server', state())
s.close()
print('helper', helper.wait(5))
