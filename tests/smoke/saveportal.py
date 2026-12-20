#!/usr/bin/python3 -I
"""Fake FileChooser portal (xdg-desktop-portal) on the test session's bus for settingsui.sh: SaveFile answers at once with
DIR/CURRENT_NAME (its option current_name), as a user who takes the name offered. Each call a line on stdout.
usage: saveportal.py DIR"""
import os, sys
from gi.repository import Gio, GLib
XML = '''<node><interface name="org.freedesktop.portal.FileChooser"><property name="version" type="u" access="read"/>
<method name="SaveFile"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/>
<arg type="o" direction="out"/></method></interface></node>'''
n = [0]
def call(c, sender, path, itf, m, p, inv):
    parent, title, o = p.unpack()
    n[0] += 1
    req = '/org/freedesktop/portal/desktop/request/%s/%s' % (sender[1:].replace('.', '_'), o.get('handle_token', 't%d' % n[0]))
    f = os.path.join(sys.argv[1], os.path.basename(o.get('current_name', 'file')))
    print(m, title, f, flush=True)
    inv.return_value(GLib.Variant('(o)', (req,)))
    c.emit_signal(sender, req, 'org.freedesktop.portal.Request', 'Response',
                  GLib.Variant('(ua{sv})', (0, {'uris': GLib.Variant('as', ['file://' + f])})))
def prop(c, sender, path, itf, name):
    return GLib.Variant('u', 3)
def acquired(c, name):
    c.register_object('/org/freedesktop/portal/desktop', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, prop, None)
def lost(c, name):
    print('name lost (another owner)', flush=True)
    sys.exit(1)
Gio.bus_own_name(Gio.BusType.SESSION, 'org.freedesktop.portal.Desktop', Gio.BusNameOwnerFlags.NONE, acquired,
                 lambda c, n: print('ready', flush=True), lost)
GLib.MainLoop().run()
