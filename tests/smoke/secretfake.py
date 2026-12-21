#!/usr/bin/python3 -I
"""xdg-desktop-portal's Secret on the caller's session bus (DBUS_SESSION_BUS_ADDRESS; the Flatpak case deskkey,
flatpak/devcase.sh): RetrieveSecret writes the test keyring's secret to the caller's descriptor, then the request's Response
0 (none: 2). Printed: "own", every call. Commands on stdin: "secret VALUE|-"."""
import os, sys, threading
from gi.repository import Gio, GLib

conn = Gio.bus_get_sync(Gio.BusType.SESSION, None)
def out(*a): print(*a, flush=True)
secret = [sys.argv[1].encode() if len(sys.argv) > 1 else None]
SE = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.portal.Secret"><method name="RetrieveSecret">
<arg type="h" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method></interface></node>''').interfaces[0]
def retrieve(c, s, path, itf, m, p, inv):
    i, o = p.unpack()
    h = '/org/freedesktop/portal/desktop/request/%s/%s' % (s[1:].replace('.', '_'), o.get('handle_token', 'ahl'))
    fd = inv.get_message().get_unix_fd_list().get(i)
    if secret[0] is not None: os.write(fd, secret[0])
    os.close(fd)
    out('call', m, 'secret', 'given' if secret[0] is not None else 'none', 'from', s)
    inv.return_value(GLib.Variant('(o)', (h,)))
    GLib.idle_add(lambda: c.emit_signal(s, h, 'org.freedesktop.portal.Request', 'Response',
                                        GLib.Variant('(ua{sv})', (0 if secret[0] is not None else 2, {}))) and False)
conn.register_object('/org/freedesktop/portal/desktop', SE, retrieve, None, None)
conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName', GLib.Variant('(su)', ('org.freedesktop.portal.Desktop', 4)), None, 0, -1, None)
out('own')
loop = GLib.MainLoop()
def stdin():
    for l in sys.stdin:
        w = l.split(None, 1)
        if w and w[0] == 'secret': secret[0] = None if w[1].strip() == '-' else w[1].strip().encode(); out('done', l.strip())
    GLib.idle_add(loop.quit)
threading.Thread(target=stdin, daemon=True).start()
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, loop.quit)
loop.run()
