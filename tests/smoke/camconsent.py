#!/usr/bin/python3 -I
"""camconsent.py hal: the camera HAL's side of its helper's socket (ahl_camera.h), run as `ahl_camera 9 python3 -I camconsent.py hal`
(tests/smoke/helpers.sh): asks for camera 2 while the portal's dialog stays open, stops camera 3, then ends the portal.
camconsent.py portal: the camera portal of that test, which takes a request and never answers it."""
import socket, struct, subprocess, sys

F = struct.Struct('<IiIIIIIIIIQ32s')   # struct ahl_camera_msg
DONE, START, STOP = 6, 16, 18

if sys.argv[1] == 'portal':
    from gi.repository import Gio, GLib
    XML = '''<node><interface name="org.freedesktop.portal.Camera"><method name="AccessCamera"><arg type="a{sv}"/>
<arg type="o" direction="out"/></method></interface></node>'''

    def call(bus, sender, path, interface, method, args, invocation):
        invocation.return_value(GLib.Variant('(o)', ('/org/freedesktop/portal/desktop/request/1/camera',)))
        print('asked', flush=True)

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    bus.register_object('/org/freedesktop/portal/desktop', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, None, None)
    bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                  GLib.Variant('(su)', ('org.freedesktop.portal.Desktop', 4)), None, 0, -1, None)
    print('owned', flush=True)
    GLib.MainLoop().run()

s = socket.socket(fileno=9)
s.settimeout(5)


def send(kind, camera):
    s.send(F.pack(kind, 0, camera, 1, 640, 480, 30, 1, 4096, 0, 0, b''))


def done():
    try:
        while True:
            m = F.unpack(s.recv(F.size))
            if m[0] == DONE:
                return f'{m[2]} {m[1]}'
    except socket.timeout:
        return 'no answer'


portal = subprocess.Popen([sys.executable, '-I', sys.argv[0], 'portal'], stdout=subprocess.PIPE, text=True)
portal.stdout.readline()
send(START, 2)
print('asked:', 'yes' if portal.stdout.readline() == 'asked\n' else 'no', flush=True)
send(STOP, 3)
print('other:', done(), flush=True)
portal.kill()
portal.wait()
print('ended:', done(), flush=True)
