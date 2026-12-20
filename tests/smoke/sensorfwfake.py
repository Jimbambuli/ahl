#!/usr/bin/python3 -I
"""A fake SensorFW (sensord: com.nokia.SensorService) with a magnetometer for the smoke test "magnet" (mag.sh) and the Flatpak
case magnet, on a bus of its own (dbus-daemon, never the machine's system bus) or one given, and a data socket of its own (never
/run/sensord.sock). As sensord does (sailfishos/sensorfw: core/sensormanager_a.h, core/abstractsensor_a.h, core/sockethandler.cpp):
  /SensorManager local.SensorManager: loadPlugin(s) -> b, requestSensor(s id, x pid) -> i session (-1: refused),
      releaseSensor(s id, i session, x pid) -> b; the sensor's object exists once a session asked for it
  /SensorManager/magnetometersensor local.MagnetometerSensor: start(i), stop(i), setInterval(i, i ms),
      getAvailableIntervals() -> a(ddd) in ms, getAvailableDataRanges() -> a(ddd) in nT, setStandbyOverride(i, b) -> b
  the socket: a client connects, sensord writes one byte ("\n"), the client writes its session (int32); while the session is
      started a frame every interval: uint32 count, then count CalibratedMagneticFieldData (uint64 timestamp in us of
      CLOCK_MONOTONIC; int32 x, y, z calibrated, rx, ry, rz raw, all in nT; int32 level 0..3; 40 bytes with the padding)
The timestamp of a sample is LAG ms before it is written (a sensor's reading is older than its frame). Printed: "bus ADDRESS",
every method called ("call start 1"), "socket SESSION" for a connection, "frame SESSION TIMESTAMP", "done COMMAND". Commands on stdin:
  own | drop                the service's name: taken, given up (its sessions and connections are gone with it)
  set X Y Z RX RY RZ LEVEL  the next samples' values (nT)
  refuse | allow            requestSensor refused (-1, as sensord for a sensor it has not) or not
usage: sensorfwfake.py SOCKET DATASOCKET [--bus ADDRESS] [own] [noplugin]
  (the bus's socket, or an existing bus; the data socket; the name taken at the start; noplugin: loadPlugin is false)"""
import os, socket, struct, subprocess, sys, time
from gi.repository import Gio, GLib

SVC, MGR, SENS = 'com.nokia.SensorService', '/SensorManager', '/SensorManager/magnetometersensor'
LAG_MS = 300
def out(*a): print(*a, flush=True)
args = sys.argv[3:]
if args[:1] == ['--bus']: addr, args, bus = args[1], args[2:], None
else:
    bus = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1', '--address=unix:path=' + sys.argv[1]], stdout=subprocess.PIPE, text=True)
    addr = bus.stdout.readline().strip()
conn = Gio.DBusConnection.new_for_address_sync(addr, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
plugin = 'noplugin' not in args
values = [20000, -5000, -40000, 21000, -4000, -41000, 3]
refused = [False]
sessions = {}   # session -> {'started': bool, 'interval': ms, 'sock': socket or None, 'timer': id}
nextid = [1]
registered = [None]

MGR_XML = '''<node><interface name="local.SensorManager">
<method name="loadPlugin"><arg type="s" direction="in"/><arg type="b" direction="out"/></method>
<method name="requestSensor"><arg type="s" direction="in"/><arg type="x" direction="in"/><arg type="i" direction="out"/></method>
<method name="releaseSensor"><arg type="s" direction="in"/><arg type="i" direction="in"/><arg type="x" direction="in"/><arg type="b" direction="out"/></method>
</interface></node>'''
SENS_XML = '''<node><interface name="local.MagnetometerSensor">
<method name="start"><arg type="i" direction="in"/></method>
<method name="stop"><arg type="i" direction="in"/></method>
<method name="setInterval"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
<method name="getAvailableIntervals"><arg type="a(ddd)" direction="out"/></method>
<method name="getAvailableDataRanges"><arg type="a(ddd)" direction="out"/></method>
<method name="setStandbyOverride"><arg type="i" direction="in"/><arg type="b" direction="in"/><arg type="b" direction="out"/></method>
</interface></node>'''

def frame(sid):
    s = sessions.get(sid)
    if not s or not s['started'] or s['sock'] is None: s and s.update(timer=0); return False
    ts = time.clock_gettime_ns(time.CLOCK_MONOTONIC) // 1000 - LAG_MS * 1000
    try: s['sock'].send(struct.pack('=I', 1) + struct.pack('=Q7i4x', ts, *values))
    except OSError: s['timer'] = 0; return False
    out('frame', sid, ts)
    return True

def schedule(sid):
    s = sessions[sid]
    if s['timer']: GLib.source_remove(s['timer']); s['timer'] = 0
    if s['started'] and s['sock'] is not None:
        frame(sid); s['timer'] = GLib.timeout_add(max(1, s['interval']), frame, sid)

def close(sid):
    s = sessions.pop(sid, None)
    if not s: return
    if s['timer']: GLib.source_remove(s['timer'])
    if s['sock'] is not None: s['sock'].close()

def mgr_call(c, sender, path, itf, method, params, inv):
    p = params.unpack(); out('call', method, *p)
    if method == 'loadPlugin': inv.return_value(GLib.Variant('(b)', (plugin and p[0] == 'magnetometersensor',)))
    elif method == 'requestSensor':
        if refused[0] or not plugin or p[0] != 'magnetometersensor': inv.return_value(GLib.Variant('(i)', (-1,))); return
        sid = nextid[0]; nextid[0] += 1
        sessions[sid] = {'started': False, 'interval': 100, 'sock': None, 'timer': 0}
        if registered[0] is None: registered[0] = conn.register_object(SENS, Gio.DBusNodeInfo.new_for_xml(SENS_XML).interfaces[0], sens_call, None, None)
        inv.return_value(GLib.Variant('(i)', (sid,)))
    elif method == 'releaseSensor': ok = p[1] in sessions; close(p[1]); inv.return_value(GLib.Variant('(b)', (ok,)))

def sens_call(c, sender, path, itf, method, params, inv):
    p = params.unpack(); out('call', method, *p)
    if method == 'getAvailableIntervals': inv.return_value(GLib.Variant('(a(ddd))', ([(10.0, 1000.0, 0.0)],))); return
    if method == 'getAvailableDataRanges': inv.return_value(GLib.Variant('(a(ddd))', ([(-4912000.0, 4912000.0, 1000.0)],))); return
    s = sessions.get(p[0])
    if s is None: inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'no such session'); return
    if method == 'start': s['started'] = True; schedule(p[0])
    elif method == 'stop': s['started'] = False; schedule(p[0])
    elif method == 'setInterval': s['interval'] = p[1] if p[1] > 0 else 100; schedule(p[0])
    elif method == 'setStandbyOverride': inv.return_value(GLib.Variant('(b)', (True,))); return
    inv.return_value(None)

conn.register_object(MGR, Gio.DBusNodeInfo.new_for_xml(MGR_XML).interfaces[0], mgr_call, None, None)
def name(method, arg):
    conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method, GLib.Variant(*arg), None, 0, -1, None)

try: os.unlink(sys.argv[2])
except FileNotFoundError: pass
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(sys.argv[2]); srv.listen(8)
def accept(*a):
    cl, _ = srv.accept(); cl.send(b'\n')
    mine = {}
    def got(fd, cond, *u):   # its session first; after it only its end
        try: data = cl.recv(4)
        except OSError: data = b''
        if len(data) == 4 and 'sid' not in mine:
            sid = struct.unpack('=i', data)[0]; out('socket', sid)
            if sid in sessions: sessions[sid]['sock'] = cl; mine['sid'] = sid; schedule(sid); return True
            cl.close(); return False
        if not data:
            sid = mine.get('sid'); out('socket closed', sid)
            if sid in sessions: sessions[sid]['sock'] = None; schedule(sid)
            cl.close(); return False
        return True
    GLib.unix_fd_add_full(0, cl.fileno(), GLib.IO_IN | GLib.IO_HUP, got)
    return True
GLib.unix_fd_add_full(0, srv.fileno(), GLib.IO_IN, accept)

if 'own' in args: name('RequestName', ('(su)', (SVC, 0)))
out('bus ' + addr)
loop = GLib.MainLoop()
buf = [b'']
def cmd():
    data = os.read(0, 65536)
    if not data: loop.quit(); return False
    buf[0] += data
    *lines, buf[0] = buf[0].split(b'\n')
    for l in lines:
        a = l.decode().split()
        if not a: continue
        if a[0] == 'set': values[:] = [int(v) for v in a[1:8]]
        elif a[0] == 'own': name('RequestName', ('(su)', (SVC, 0)))
        elif a[0] == 'refuse': refused[0] = True
        elif a[0] == 'allow': refused[0] = False
        elif a[0] == 'drop':
            for sid in list(sessions): close(sid)
            name('ReleaseName', ('(s)', (SVC,)))
        out('done', l.decode().strip())
    return True
GLib.unix_fd_add_full(0, sys.stdin.fileno(), GLib.IO_IN | GLib.IO_HUP, lambda fd, c, *u: cmd())
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, loop.quit)
try: loop.run()
finally:
    os.unlink(sys.argv[2])
    if bus: bus.terminate()
