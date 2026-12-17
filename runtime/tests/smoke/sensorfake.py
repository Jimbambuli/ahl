#!/usr/bin/python3 -I
"""A fake iio-sensor-proxy (net.hadess.SensorProxy) for the smoke test "sensors" (sens.sh), on a bus of its own (dbus-daemon,
never the machine's system bus). As the service does: a reading (LightLevel, ProximityNear, AccelerometerOrientation) is
announced only while its sensor is claimed; what the service has (Has*, LightLevelUnit) always. Printed: "bus ADDRESS", every
method called ("call ClaimLight"), "done COMMAND". Commands on stdin:
  own | drop                the service's name on the bus: taken, given up (its claims are gone with it)
  set PROPERTY GVARIANT     a property's new value
  refuse SENSOR | allow SENSOR   its claim (ClaimLight: Light) refused as polkit refuses it (AccessDenied), or not
usage: sensorfake.py SOCKET [own] [PROPERTY=GVARIANT ...]   (the bus's socket; the name taken at the start; first values)"""
import os, subprocess, sys
from gi.repository import Gio, GLib

SP, PATH = 'net.hadess.SensorProxy', '/net/hadess/SensorProxy'
def var(t): return GLib.Variant.parse(None, t, None, None)
def out(*a): print(*a, flush=True)
bus = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1', '--address=unix:path=' + sys.argv[1]], stdout=subprocess.PIPE, text=True)
addr = bus.stdout.readline().strip()
conn = Gio.DBusConnection.new_for_address_sync(addr, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)

PROPS = {'HasAccelerometer': var('false'), 'AccelerometerOrientation': var('"undefined"'), 'HasAmbientLight': var('false'), 'LightLevelUnit': var('"lux"'),
         'LightLevel': var('0.0'), 'HasProximity': var('false'), 'ProximityNear': var('false')}
READING = {'LightLevel': 'Light', 'ProximityNear': 'Proximity', 'AccelerometerOrientation': 'Accelerometer'}
claimed = set()
refused = set()
INFO = Gio.DBusNodeInfo.new_for_xml('<node><interface name="%s">%s%s</interface></node>' % (SP,
    ''.join('<method name="%s%s"/>' % (m, s) for m in ('Claim', 'Release') for s in set(READING.values())),
    ''.join('<property name="%s" type="%s" access="read"/>' % (n, v.get_type_string()) for n, v in PROPS.items()))).interfaces[0]
def changed(name): conn.emit_signal(None, PATH, 'org.freedesktop.DBus.Properties', 'PropertiesChanged', GLib.Variant('(sa{sv}as)', (SP, {name: PROPS[name]}, [])))
def call(c, sender, path, itf, method, params, inv):
    out('call', method)
    if method.startswith('Claim') and method[5:] in refused: inv.return_dbus_error('org.freedesktop.DBus.Error.AccessDenied', 'Not authorized'); return
    (claimed.add if method.startswith('Claim') else claimed.discard)(method.replace('Claim', '').replace('Release', ''))
    inv.return_value(None)
def get(c, sender, path, itf, name): out('get', name); return PROPS[name]
conn.register_object(PATH, INFO, call, get, None)
def name(method, arg):
    conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method, GLib.Variant(*arg), None, 0, -1, None)
def setprop(n, text):
    PROPS[n] = var(text)
    if n not in READING or READING[n] in claimed: changed(n)

for a in sys.argv[2:]:
    if a == 'own': name('RequestName', ('(su)', (SP, 0)))
    else: n, _, v = a.partition('='); PROPS[n] = var(v)
out('bus ' + addr)
loop = GLib.MainLoop()
buf = [b'']
def cmd():   # every whole line that has come (a write may carry several)
    data = os.read(0, 65536)
    if not data: loop.quit(); return False
    buf[0] += data
    *lines, buf[0] = buf[0].split(b'\n')
    for l in lines:
        a = l.decode().split()
        if not a: continue
        if a[0] == 'set': setprop(a[1], ' '.join(a[2:]))
        elif a[0] == 'own': name('RequestName', ('(su)', (SP, 0)))
        elif a[0] == 'refuse': refused.add(a[1])
        elif a[0] == 'allow': refused.discard(a[1])
        elif a[0] == 'drop': claimed.clear(); name('ReleaseName', ('(s)', (SP,)))
        out('done', l.decode().strip())
    return True
GLib.unix_fd_add_full(0, sys.stdin.fileno(), GLib.IO_IN | GLib.IO_HUP, lambda fd, c, *u: cmd())
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, loop.quit)
try: loop.run()
finally: bus.terminate()
