#!/usr/bin/python3 -I
"""A fake GeoClue (org.freedesktop.GeoClue2) and a fake access dialog of a portal backend for the smoke test "location"
(loc.sh) and the Flatpak's case location: the desktop's xdg-desktop-portal (unchanged, the machine's) is the world's location
portal; GeoClue is this one on a bus of its own as the portal's system bus (dbus-daemon, never the machine's system bus); the
portal's access dialog (org.freedesktop.impl.portal.Access, which the location portal asks when an app of a sandbox has no
answer in the permission store) is this one's on the session bus, as the backend "ahltest".
As GeoClue does: a client of the manager (GetClient) gets LocationUpdated(old, new) after Start once there is a location, and
on every new one while it is active, never after Stop; a location is an object of its own with Latitude, Longitude,
Accuracy, Altitude, Speed, Heading, Description and Timestamp. Printed: "system ADDRESS", every call ("call Start client N",
"call Stop client N", "access APP-ID"), "done COMMAND". Commands on stdin:
  fix LAT LON ACCURACY [ALTITUDE SPEED HEADING]   a new location (GeoClue's unknown: altitude -1.7976931348623157e308,
                                                  speed and heading -1); its Description "ahl test" (not a receiver's)
  gpsfix LAT LON ACCURACY [ALTITUDE SPEED HEADING] the same as a satellite receiver's: Description "GPS GGA+RMC", as geoclue's
                                                  sources modem GPS and NMEA give it (gclue_location_create_from_nmeas)
  answer yes|no                                   the access dialog's next answers
  drop | own                                      GeoClue's name given up (no GeoClue: the portal's Start fails) and taken
usage: geocluefake.py SOCKET [session]   (the system bus's socket; session: the access dialog on the session bus)"""
import os, subprocess, sys, time
from gi.repository import Gio, GLib

GC, MP = 'org.freedesktop.GeoClue2', '/org/freedesktop/GeoClue2/Manager'
def out(*a): print(*a, flush=True)
bus = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1', '--address=unix:path=' + sys.argv[1]], stdout=subprocess.PIPE, text=True)
addr = bus.stdout.readline().strip()
conn = Gio.DBusConnection.new_for_address_sync(addr, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
def node(xml): return Gio.DBusNodeInfo.new_for_xml('<node>%s</node>' % xml).interfaces[0]
MANAGER = node('<interface name="org.freedesktop.GeoClue2.Manager"><method name="GetClient"><arg type="o" direction="out"/></method>'
               '<method name="CreateClient"><arg type="o" direction="out"/></method><method name="DeleteClient"><arg type="o" direction="in"/></method>'
               '<property name="InUse" type="b" access="read"/><property name="AvailableAccuracyLevel" type="u" access="read"/></interface>')
CLIENT = node('<interface name="org.freedesktop.GeoClue2.Client"><method name="Start"/><method name="Stop"/>'
              '<signal name="LocationUpdated"><arg type="o"/><arg type="o"/></signal>'
              '<property name="Location" type="o" access="read"/><property name="DistanceThreshold" type="u" access="readwrite"/>'
              '<property name="TimeThreshold" type="u" access="readwrite"/><property name="DesktopId" type="s" access="readwrite"/>'
              '<property name="RequestedAccuracyLevel" type="u" access="readwrite"/><property name="Active" type="b" access="read"/></interface>')
LOCATION = node('<interface name="org.freedesktop.GeoClue2.Location">' + ''.join('<property name="%s" type="%s" access="read"/>' % p for p in
                (('Latitude', 'd'), ('Longitude', 'd'), ('Accuracy', 'd'), ('Altitude', 'd'), ('Speed', 'd'), ('Heading', 'd'),
                 ('Description', 's'), ('Timestamp', '(tt)'))) + '</interface>')
clients = {}   # path: {property: GLib.Variant}
locations = []   # paths, the newest last
fixes = {}
def lpath(): return locations[-1] if locations else '/'

def client_call(c, sender, path, itf, method, params, inv):
    out('call', method, 'client', path.rsplit('/', 1)[1])
    cl = clients[path]
    if method == 'Start':
        cl['Active'] = GLib.Variant('b', True); inv.return_value(None)
        if locations: GLib.idle_add(lambda: update(path, '/', lpath()) and False)
    else: cl['Active'] = GLib.Variant('b', False); inv.return_value(None)
def client_get(c, sender, path, itf, name):
    if name == 'Location': return GLib.Variant('o', lpath() if clients[path]['Active'].unpack() else '/')
    return clients[path][name]
def client_set(c, sender, path, itf, name, value):
    out('set', name, value.print_(False)); clients[path][name] = value; return True
def update(path, old, new):
    conn.emit_signal(None, path, 'org.freedesktop.GeoClue2.Client', 'LocationUpdated', GLib.Variant('(oo)', (old, new)))
n = [0]
def manager_call(c, sender, path, itf, method, params, inv):
    out('call', method)
    if method == 'DeleteClient': inv.return_value(None); return
    n[0] += 1; p = '/org/freedesktop/GeoClue2/Client/%d' % n[0]
    clients[p] = {'DistanceThreshold': GLib.Variant('u', 0), 'TimeThreshold': GLib.Variant('u', 0), 'DesktopId': GLib.Variant('s', ''),
                  'RequestedAccuracyLevel': GLib.Variant('u', 0), 'Active': GLib.Variant('b', False)}
    conn.register_object(p, CLIENT, client_call, client_get, client_set)
    inv.return_value(GLib.Variant('(o)', (p,)))
def manager_get(c, sender, path, itf, name): return GLib.Variant('b', any(v['Active'].unpack() for v in clients.values())) if name == 'InUse' else GLib.Variant('u', 8)
conn.register_object(MP, MANAGER, manager_call, manager_get, None)
def location_get(c, sender, path, itf, name): return fixes[path][name]
def fix(a, desc='ahl test'):
    v = [float(x) for x in a] + [-1.7976931348623157e308, -1.0, -1.0][len(a) - 3:]
    now = time.time()
    p = '/org/freedesktop/GeoClue2/Location/%d' % (len(locations) + 1)
    fixes[p] = {'Latitude': GLib.Variant('d', v[0]), 'Longitude': GLib.Variant('d', v[1]), 'Accuracy': GLib.Variant('d', v[2]),
                'Altitude': GLib.Variant('d', v[3]), 'Speed': GLib.Variant('d', v[4]), 'Heading': GLib.Variant('d', v[5]),
                'Description': GLib.Variant('s', desc), 'Timestamp': GLib.Variant('(tt)', (int(now), int((now % 1) * 1e6)))}
    conn.register_object(p, LOCATION, None, location_get, None)
    old = lpath(); locations.append(p)
    for cp, cl in clients.items():
        if cl['Active'].unpack(): update(cp, old, p)
def name(method, arg):
    conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method, GLib.Variant(*arg), None, 0, -1, None)
name('RequestName', ('(su)', (GC, 0)))

answers = []
if len(sys.argv) > 2 and sys.argv[2] == 'session':   # the portal backend's access dialog
    sess = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    ACCESS = node('<interface name="org.freedesktop.impl.portal.Access"><method name="AccessDialog"><arg type="o" direction="in"/>'
                  '<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="in"/>'
                  '<arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="u" direction="out"/><arg type="a{sv}" direction="out"/></method></interface>')
    def access(c, sender, path, itf, method, params, inv):
        a = answers.pop(0) if answers else 'no'
        out('access', params[1] or '-', a)
        inv.return_value(GLib.Variant('(ua{sv})', (0 if a == 'yes' else 1, {})))
    sess.register_object('/org/freedesktop/portal/desktop', ACCESS, access, None, None)
    sess.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                   GLib.Variant('(su)', ('org.freedesktop.impl.portal.desktop.ahltest', 0)), None, 0, -1, None)
out('system ' + addr)
loop = GLib.MainLoop()
buf = [b'']
def cmd(*_):   # every whole line that has come (a write may carry several)
    data = os.read(0, 65536)
    if not data: loop.quit(); return False
    buf[0] += data
    *lines, buf[0] = buf[0].split(b'\n')
    for l in lines:
        a = l.decode().split()
        if not a: continue
        if a[0] == 'fix': fix(a[1:])
        elif a[0] == 'gpsfix': fix(a[1:], 'GPS GGA+RMC')
        elif a[0] == 'answer': answers.extend(a[1:])
        elif a[0] == 'drop': name('ReleaseName', ('(s)', (GC,)))
        elif a[0] == 'own': name('RequestName', ('(su)', (GC, 0)))
        out('done', l.decode())
    return True
GLib.io_add_watch(0, GLib.IO_IN | GLib.IO_HUP, cmd)
import signal
for sg in (signal.SIGTERM, signal.SIGINT): GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, sg, lambda: loop.quit() or False)   # its bus ends with it
loop.run()
bus.terminate()
