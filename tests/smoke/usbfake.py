#!/usr/bin/python3 -I
"""A fake USB portal for the smoke test "usb" (usb.sh) and the Flatpak's case usb, on the session bus of the test
(DBUS_SESSION_BUS_ADDRESS), never the desktop's:
  portal  org.freedesktop.portal.Desktop with org.freedesktop.portal.Usb as xdg-desktop-portal 1.22 has it (src/usb.c): a
          session (CreateSession) gets the devices there now and every one that comes or goes (DeviceEvents add/remove),
          EnumerateDevices lists them, AcquireDevices is a request whose Response is the user's answer, FinishAcquireDevices
          hands out a descriptor of each device the user gave (here: the file of its descriptors, which a read gives as
          usbfs gives the device's), ReleaseDevices; no app id is checked (the machine's portal: the world 2 of usb.sh).
          A request is an object with org.freedesktop.portal.Request.Close (its dialog goes, no Response); as
          xdg-desktop-portal does, the open requests of a client that leaves the bus are closed
  impl    the backend's dialog org.freedesktop.impl.portal.Usb (AcquireDevices) as org.freedesktop.impl.portal.desktop.ahltest,
          for the machine's xdg-desktop-portal
Printed: "call METHOD ARGS", "dialog IDS ANSWER", "closed IDS" (Request.Close), "client gone, request open IDS", "done COMMAND".
Commands on stdin:
  add ID DESCRIPTORS-HEX KEY=VALUE...   a device (portal): device-file, parent, writable (true/false) and the udev properties
                                        (ID_VENDOR_ID, ID_MODEL_ID, ID_VENDOR_ENC, ID_MODEL_ENC, ID_REVISION, ID_SERIAL_SHORT ...)
  remove ID                             the device goes (portal)
  answer yes|no|hold|yes:R:F ...        the next answers of the dialog (hold: none, the dialog stays open; yes:R:F: yes
                                        after R ms, FinishAcquireDevices answered after F ms more)
usage: usbfake.py portal|impl DIR   (DIR: the devices' descriptor files)"""
import os, signal, sys
from gi.repository import Gio, GLib

def out(*a): print(*a, flush=True)
role, D = sys.argv[1], sys.argv[2]
conn = Gio.bus_get_sync(Gio.BusType.SESSION, None)
def node(xml): return Gio.DBusNodeInfo.new_for_xml('<node>%s</node>' % xml).interfaces[0]
PATH = '/org/freedesktop/portal/desktop'
answers = []

if role == 'portal':
    USB = node('<interface name="org.freedesktop.portal.Usb">'
               '<method name="CreateSession"><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>'
               '<method name="EnumerateDevices"><arg type="a{sv}" direction="in"/><arg type="a(sa{sv})" direction="out"/></method>'
               '<method name="AcquireDevices"><arg type="s" direction="in"/><arg type="a(sa{sv})" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>'
               '<method name="FinishAcquireDevices"><arg type="o" direction="in"/><arg type="a{sv}" direction="in"/><arg type="a(sa{sv})" direction="out"/><arg type="b" direction="out"/></method>'
               '<method name="ReleaseDevices"><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/></method>'
               '<signal name="DeviceEvents"><arg type="o"/><arg type="a(ssa{sv})"/></signal>'
               '<property name="version" type="u" access="read"/></interface>')
    devices = {}    # id: a{sv} as the portal gives it
    sessions = {}   # path: sender
    pending = {}    # request path: [ids]
    requests = {}   # open request path: (sender, ids, its object's registration, the source of its Response or 0)
    REQ = node('<interface name="org.freedesktop.portal.Request"><method name="Close"/></interface>')
    def req_end(r):
        sender, ids, reg, src = requests.pop(r)
        conn.unregister_object(reg)
        if src: GLib.source_remove(src)
        pending.pop(r, None)
        return ids
    def req_call(c, sender, path, itf, method, params, inv):
        if path in requests: out('closed', ' '.join(req_end(path)))
        inv.return_value(None)
    def owner_changed(c, sender, path, itf, sig, params):
        name, old, new = params.unpack()
        if new: return
        for r in [r for r, v in requests.items() if v[0] == name]: out('client gone, request open', ' '.join(req_end(r)))
    conn.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', 'NameOwnerChanged', '/org/freedesktop/DBus', None, 0, owner_changed)
    def variant(props):
        d = {}
        for k, v in props.items():
            if k in ('device-file', 'parent'): d[k] = GLib.Variant('s', v)
            elif k in ('readable', 'writable'): d[k] = GLib.Variant('b', v == 'true')
        u = {k: GLib.Variant('s', v) for k, v in props.items() if k.startswith('ID_')}
        if u: d['properties'] = GLib.Variant('a{sv}', u)
        return d
    def events(action, ids):
        for s, sender in sessions.items():
            ev = [(action, i, variant(devices[i]) if action != 'remove' else {}) for i in ids]
            conn.emit_signal(sender, PATH, 'org.freedesktop.portal.Usb', 'DeviceEvents', GLib.Variant('(oa(ssa{sv}))', (s, ev)))
    def objpath(sender, kind, token): return '%s/%s/%s/%s' % (PATH, kind, sender[1:].replace('.', '_'), token)
    def call(c, sender, path, itf, method, params, inv):
        p = params.unpack()
        if method == 'CreateSession':
            s = objpath(sender, 'session', p[0].get('session_handle_token', 'x'))
            sessions[s] = sender; out('call CreateSession')
            inv.return_value(GLib.Variant('(o)', (s,)))
            if devices: GLib.idle_add(lambda: events('add', list(devices)) and False)
        elif method == 'EnumerateDevices':
            out('call EnumerateDevices')
            inv.return_value(GLib.Variant('(a(sa{sv}))', ([(i, variant(v)) for i, v in devices.items()],)))
        elif method == 'AcquireDevices':
            r = objpath(sender, 'request', p[2].get('handle_token', 'x'))
            ids = [d[0] for d in p[1]]
            out('call AcquireDevices', ' '.join('%s writable %s' % (d[0], str(d[1].get('writable', False)).lower()) for d in p[1]))
            reg = conn.register_object(r, REQ, req_call, None, None)
            inv.return_value(GLib.Variant('(o)', (r,)))
            a = answers.pop(0) if answers else 'no'
            out('dialog', ' '.join(ids), a)
            w = a.split(':')
            if w[0] == 'yes': pending[r] = (ids, int(w[2]) if len(w) > 2 else 0)
            def respond():   # the request ends with its Response
                if r not in requests: return False
                conn.unregister_object(requests.pop(r)[2])
                conn.emit_signal(sender, r, 'org.freedesktop.portal.Request', 'Response', GLib.Variant('(ua{sv})', (0 if w[0] == 'yes' else 1, {})))
                return False
            requests[r] = (sender, ids, reg, 0 if a == 'hold' else GLib.timeout_add(int(w[1]) if len(w) > 1 else 100, respond))
        elif method == 'FinishAcquireDevices':
            ids, delay = pending.pop(p[0], (None, 0))
            if ids is None:
                out('call FinishAcquireDevices none')
                inv.return_dbus_error('org.freedesktop.portal.Error.NotAllowed', 'There is no device being acquired'); return
            fds = Gio.UnixFDList.new(); res = []
            for i in ids:
                if i not in devices: res.append((i, {'success': GLib.Variant('b', False), 'error': GLib.Variant('s', 'Device not available')})); continue
                fd = os.open(os.path.join(D, i + '.bin'), os.O_RDONLY)
                res.append((i, {'success': GLib.Variant('b', True), 'fd': GLib.Variant('h', fds.append(fd))})); os.close(fd)
            out('call FinishAcquireDevices', ' '.join(ids) + (' after %d ms' % delay if delay else ''))
            def reply():
                inv.return_value_with_unix_fd_list(GLib.Variant('(a(sa{sv})b)', (res, True)), fds); return False
            if delay: GLib.timeout_add(delay, reply)
            else: reply()
        elif method == 'ReleaseDevices':
            out('call ReleaseDevices', ' '.join(p[0])); inv.return_value(None)
    conn.register_object(PATH, USB, call, lambda *a: GLib.Variant('u', 1), None)
    name = 'org.freedesktop.portal.Desktop'
else:
    IMPL = node('<interface name="org.freedesktop.impl.portal.Usb"><method name="AcquireDevices"><arg type="o" direction="in"/>'
                '<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a(sa{sv}a{sv})" direction="in"/>'
                '<arg type="a{sv}" direction="in"/><arg type="u" direction="out"/><arg type="a{sv}" direction="out"/></method>'
                '<property name="version" type="u" access="read"/></interface>')
    def impl(c, sender, path, itf, method, params, inv):
        p = params.unpack()
        a = answers.pop(0) if answers else 'no'
        out('dialog', p[2] or '-', ' '.join('%s %s:%s' % (d[0], d[1].get('properties', {}).get('ID_VENDOR_ID', '?'), d[1].get('properties', {}).get('ID_MODEL_ID', '?')) for d in p[3]), a)
        res = {'devices': GLib.Variant('a(sa{sv})', [(d[0], {'writable': GLib.Variant('b', bool(d[2].get('writable', False)))}) for d in p[3]])}
        inv.return_value(GLib.Variant('(ua{sv})', (0 if a == 'yes' else 1, res)))
    conn.register_object(PATH, IMPL, impl, lambda *a: GLib.Variant('u', 1), None)
    name = 'org.freedesktop.impl.portal.desktop.ahltest'
conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName', GLib.Variant('(su)', (name, 0)), None, 0, -1, None)
out('own ' + name)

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
        if a[0] == 'add':
            with open(os.path.join(D, a[1] + '.bin'), 'wb') as f: f.write(bytes.fromhex(a[2]))
            devices[a[1]] = dict(x.split('=', 1) for x in a[3:]); events('add', [a[1]])
        elif a[0] == 'remove': events('remove', [a[1]]); devices.pop(a[1], None)
        elif a[0] == 'answer': answers.extend(a[1:])
        out('done', l.decode())
    return True
GLib.io_add_watch(0, GLib.IO_IN | GLib.IO_HUP, cmd)
for sg in (signal.SIGTERM, signal.SIGINT): GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, sg, lambda: loop.quit() or False)
loop.run()
