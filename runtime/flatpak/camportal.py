#!/usr/bin/python3 -I
"""Fake camera portal (xdg-desktop-portal) for devcase.sh's case camera on the session bus: IsCameraPresent; OpenPipeWireRemote (a
connection to the test's PipeWire) only after AccessCamera was answered with 0. Calls go to stdout.
usage: camportal.py PIPEWIRE_SOCKET ANSWERS (the answers of the calls of AccessCamera in turn, the last one for all further calls:
0 allowed, 1 refused; e.g. 1,0)"""
import socket, sys
from gi.repository import Gio, GLib
XML = '''<node><interface name="org.freedesktop.portal.Camera"><property name="IsCameraPresent" type="b" access="read"/><property name="version" type="u" access="read"/>
<method name="AccessCamera"><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="OpenPipeWireRemote"><arg type="a{sv}" direction="in"/><arg type="h" direction="out"/></method></interface></node>'''
ANSWERS = [int(a) for a in sys.argv[2].split(',')]
st = {'answer': None, 'n': 0}
def call(c, sender, path, itf, m, p, inv):
    if m == 'AccessCamera': st['n'] += 1
    answer = ANSWERS[min(st['n'], len(ANSWERS)) - 1] if m == 'AccessCamera' else st['answer']
    print(m, 'allowed' if answer == 0 else 'not allowed', flush=True)
    if m == 'OpenPipeWireRemote':
        if st['answer'] != 0: return inv.return_dbus_error('org.freedesktop.portal.Error.NotAllowed', 'PipeWire access is not allowed')
        s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1])
        l = Gio.UnixFDList.new_from_array([s.detach()])
        return inv.return_value_with_unix_fd_list(GLib.Variant('(h)', (0,)), l)
    req = '/org/freedesktop/portal/desktop/request/%s/%s' % (sender[1:].replace('.', '_'), p.unpack()[0].get('handle_token', 't%d' % st['n']))
    inv.return_value(GLib.Variant('(o)', (req,)))
    def respond():   # the user reads the question first
        st['answer'] = answer
        c.emit_signal(sender, req, 'org.freedesktop.portal.Request', 'Response', GLib.Variant('(ua{sv})', (answer, {})))
    GLib.timeout_add(1000, respond)
def get(c, sender, path, itf, prop): return GLib.Variant('b', True) if prop == 'IsCameraPresent' else GLib.Variant('u', 1)
c = Gio.bus_get_sync(Gio.BusType.SESSION, None)
c.register_object('/org/freedesktop/portal/desktop', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, get, None)
Gio.bus_own_name_on_connection(c, 'org.freedesktop.portal.Desktop', 0, None, None)
GLib.MainLoop().run()
