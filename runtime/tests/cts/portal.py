#!/usr/bin/python3 -I
"""The desktop's ScreenCast and Print portals of a CTS world (desktop.sh): the user who shares the screen whenever asked, and prints on A4. Android's own consent comes
before it, and the picture is Android's display (ahl.DesktopScreenCast), so the stream named here is no real one. Calls go to stdout."""
from gi.repository import Gio, GLib

XML = '''<node><interface name="org.freedesktop.portal.ScreenCast">
<method name="CreateSession"><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="SelectSources"><arg type="o" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="Start"><arg type="o" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<property name="AvailableSourceTypes" type="u" access="read"/><property name="version" type="u" access="read"/></interface>
<interface name="org.freedesktop.portal.Print">
<method name="PreparePrint"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/><arg type="a{sv}" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="Print"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="h" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<property name="version" type="u" access="read"/></interface>
<interface name="org.freedesktop.portal.Session"><method name="Close"/><signal name="Closed"/></interface></node>'''
NODE = Gio.DBusNodeInfo.new_for_xml(XML)
CAST, PRINT, SESSION = NODE.interfaces
BASE = '/org/freedesktop/portal/desktop'
sessions = {}


def close(c, sender, path, itf, method, args, inv):
    print('Close', path, flush=True)
    c.unregister_object(sessions.pop(path))
    inv.return_value(None)


def call(c, sender, path, itf, method, args, inv):
    *_, options = args.unpack()
    print(method, options, flush=True)
    who = sender[1:].replace('.', '_')
    request = f'{BASE}/request/{who}/{options["handle_token"]}'
    results = {}
    if method == 'CreateSession':
        session = f'{BASE}/session/{who}/{options["session_handle_token"]}'
        sessions[session] = c.register_object(session, SESSION, close, None, None)
        results['session_handle'] = GLib.Variant('s', session)
    elif method == 'Start': results['streams'] = GLib.Variant('a(ua{sv})', [(1, {'source_type': GLib.Variant('u', 1)})])
    elif method == 'PreparePrint':
        results['settings'] = GLib.Variant('a{sv}', {'print-pages': GLib.Variant('s', 'all')})
        results['page-setup'] = GLib.Variant('a{sv}', {'PPDName': GLib.Variant('s', 'A4'), 'Width': GLib.Variant('d', 210), 'Height': GLib.Variant('d', 297)})
        results['token'] = GLib.Variant('u', 1)
    inv.return_value(GLib.Variant('(o)', (request,)))
    c.emit_signal(sender, request, 'org.freedesktop.portal.Request', 'Response', GLib.Variant('(ua{sv})', (0, results)))


bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
bus.register_object(BASE, PRINT, call, lambda *a: GLib.Variant('u', 3), None)
bus.register_object(BASE, CAST, call, lambda *a: GLib.Variant('u', 1 if a[4] == 'AvailableSourceTypes' else 5), None)
Gio.bus_own_name_on_connection(bus, 'org.freedesktop.portal.Desktop', 0, None, None)
GLib.MainLoop().run()
