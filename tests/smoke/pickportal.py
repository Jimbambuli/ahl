#!/usr/bin/python3 -I
"""Fake FileChooser portal (xdg-desktop-portal) on the test session's bus for pickertest.sh: OpenFile and SaveFile answer at
once with the first line of the file ANSWERS, which they take out: file:// Uris (space between them) as the user's pick, or
"cancel" (the user closed the dialog); no line: cancelled. Each call a line on stdout: method, title, its options.
usage: pickportal.py ANSWERS"""
import sys
from gi.repository import Gio, GLib
XML = '''<node><interface name="org.freedesktop.portal.FileChooser"><property name="version" type="u" access="read"/>
<method name="OpenFile"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="SaveFile"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
</interface></node>'''
n = [0]
def answer():
    try:
        with open(sys.argv[1]) as f: lines = f.read().splitlines()
    except FileNotFoundError: lines = []
    with open(sys.argv[1], 'w') as f: f.write(''.join(l + '\n' for l in lines[1:]))
    return lines[0].split() if lines and lines[0] != 'cancel' else None
def show(k, v):
    return bytes(v).rstrip(b'\0').decode() if k == 'current_folder' else v
def call(c, sender, path, itf, m, p, inv):
    parent, title, o = p.unpack()
    n[0] += 1
    req = '/org/freedesktop/portal/desktop/request/%s/%s' % (sender[1:].replace('.', '_'), o.get('handle_token', 't%d' % n[0]))
    print(m, repr(title), {k: show(k, v) for k, v in sorted(o.items()) if k != 'handle_token'}, flush=True)
    inv.return_value(GLib.Variant('(o)', (req,)))
    a = answer()
    c.emit_signal(sender, req, 'org.freedesktop.portal.Request', 'Response',
                  GLib.Variant('(ua{sv})', (1, {}) if a is None else (0, {'uris': GLib.Variant('as', a)})))
def prop(c, sender, path, itf, name):
    return GLib.Variant('u', 4)
def acquired(c, name):
    c.register_object('/org/freedesktop/portal/desktop', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, prop, None)
def lost(c, name):
    print('name lost (another owner)', flush=True)
    sys.exit(1)
Gio.bus_own_name(Gio.BusType.SESSION, 'org.freedesktop.portal.Desktop', Gio.BusNameOwnerFlags.NONE, acquired,
                 lambda c, n: print('ready', flush=True), lost)
GLib.MainLoop().run()
