#!/usr/bin/python3 -I
"""Phosh's on-screen keyboard on the test's session bus: sm.puri.OSK0 with its property Visible, as panel.py's lines on stdin say what is there ("done bottom ..." open, "done off"
closed), until their end. SET: a file that gets a line for each call of SetVisible (the world has no business with it).
usage: panel.py ... | oskfake.py SET"""
import os, sys
from gi.repository import Gio, GLib

NAME, PATH = "sm.puri.OSK0", "/sm/puri/OSK0"
XML = '<node><interface name="sm.puri.OSK0"><method name="SetVisible"><arg type="b" direction="in"/></method><property name="Visible" type="b" access="read"/></interface></node>'
visible = False
loop = GLib.MainLoop()
bus = Gio.bus_get_sync(Gio.BusType.SESSION)


def call(conn, sender, path, iface, method, args, inv):
    open(sys.argv[1], "a").write(f"{method} {args}\n")
    inv.return_value(None)


def line(source, condition):
    global visible
    got = os.read(0, 65536).decode()
    if not got: loop.quit(); return False
    for l in got.splitlines():
        visible = l.startswith("done bottom")
        bus.emit_signal(None, PATH, "org.freedesktop.DBus.Properties", "PropertiesChanged", GLib.Variant("(sa{sv}as)", (NAME, {"Visible": GLib.Variant("b", visible)}, [])))
        print(l, visible, flush=True)
    return True


bus.register_object(PATH, Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, lambda *a: GLib.Variant("b", visible), None)
Gio.bus_own_name_on_connection(bus, NAME, Gio.BusNameOwnerFlags.NONE, None, None)
GLib.io_add_watch(sys.stdin.fileno(), GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, line)
loop.run()
