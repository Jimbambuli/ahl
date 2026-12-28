#!/usr/bin/python3 -I
"""Fake system services for the smoke test "events" (events.sh), on buses of its own (dbus-daemon, never the machine's): a
system bus with UPower (on mains, a battery at 80 % charging), systemd-timedated (Europe/Copenhagen) and systemd-logind (the
user's display session, unlocked), and a session bus for the test's Settings portal (portalfake.py) and NetworkManager's
fake (nmfake.py, AHL_FAKE_BUS: the system bus). Printed: "system ADDRESS", "session ADDRESS", every property read. Commands on
stdin: "set PATH IFACE PROP GVARIANT" (PropertiesChanged), "sleep true|false" (logind's PrepareForSleep).
usage: evfake.py PATH (the buses' sockets: PATH.sys, PATH.ses)"""
import os, subprocess, sys
from gi.repository import Gio, GLib

def var(t): return GLib.Variant.parse(None, t, None, None)
def daemon(path):
    p = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1', '--address=unix:path=' + path], stdout=subprocess.PIPE, text=True)
    return p, p.stdout.readline().strip()
bus, addr = daemon(sys.argv[1] + '.sys')
sesbus, sesaddr = daemon(sys.argv[1] + '.ses')
conn = Gio.DBusConnection.new_for_address_sync(addr, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
def out(*a): print(*a, flush=True)

UP, TD, LG = 'org.freedesktop.UPower', 'org.freedesktop.timedate1', 'org.freedesktop.login1'
SESSION = '/org/freedesktop/login1/session/_31'
OBJ = {
    ('/org/freedesktop/UPower', UP): {'OnBattery': var('false')},
    ('/org/freedesktop/UPower/devices/DisplayDevice', UP + '.Device'): {'Type': var('uint32 2'), 'IsPresent': var('true'), 'Percentage': var('80.0'), 'State': var('uint32 1')},
    ('/org/freedesktop/timedate1', TD): {'Timezone': var('"Europe/Copenhagen"')},
    ('/org/freedesktop/login1/user/self', LG + '.User'): {'Display': GLib.Variant('(so)', ('1', SESSION))},
    (SESSION, LG + '.Session'): {'LockedHint': var('false')},
}
PX = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.DBus.Properties"><method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
<method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method></interface></node>''').interfaces[0]
def changed(path, itf, d): conn.emit_signal(None, path, 'org.freedesktop.DBus.Properties', 'PropertiesChanged', GLib.Variant('(sa{sv}as)', (itf, d, [])))
def props(c, s, path, itf, m, p, inv):
    a = p.unpack()
    d = OBJ.get((path, a[0]))
    out(m, path, *a)
    if d is None: return inv.return_dbus_error('org.freedesktop.DBus.Error.UnknownInterface', a[0])
    if m == 'GetAll': return inv.return_value(GLib.Variant('(a{sv})', (d,)))
    if a[1] not in d: return inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', a[1])
    inv.return_value(GLib.Variant('(v)', (d[a[1]],)))
for path in {k[0] for k in OBJ}: conn.register_object(path, PX, props, None, None)
for n in (UP, TD, LG): conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName', GLib.Variant('(su)', (n, 0)), None, 0, -1, None)
out('system ' + addr)
out('session ' + sesaddr)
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
        if a[0] == 'set': v = var(' '.join(a[4:])); OBJ[(a[1], a[2])][a[3]] = v; changed(a[1], a[2], {a[3]: v})
        elif a[0] == 'sleep': conn.emit_signal(None, '/org/freedesktop/login1', LG + '.Manager', 'PrepareForSleep', GLib.Variant('(b)', (a[1] == 'true',)))
        out('done', l.decode().strip())
    return True
GLib.unix_fd_add_full(0, sys.stdin.fileno(), GLib.IO_IN | GLib.IO_HUP, lambda fd, c, *u: cmd())
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, loop.quit)
try: loop.run()
finally: bus.terminate(); sesbus.terminate()
