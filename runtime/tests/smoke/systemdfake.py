#!/usr/bin/python3 -I
"""The user's systemd as far as AHL's timer of the next alarm goes (rust/host/src/alarm.rs), on the private session bus: org.freedesktop.systemd1 takes timers, lists and stops them, and runs nothing. It refuses all else, a
scope too, as where there is none. Started with CAP_WAKE_ALARM in a user namespace of its own (unshare --map-current-user --keep-caps): AHL asks for that right.
LOG: "START name OnCalendar... wake=BOOL exec=COMMAND ...", "STOP name"
usage: systemdfake.py LOG"""
import fnmatch, sys
from gi.repository import Gio, GLib

XML = """<node><interface name="org.freedesktop.systemd1.Manager">
 <method name="StartTransientUnit"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a(sv)" direction="in"/><arg type="a(sa(sv))" direction="in"/><arg type="o" direction="out"/></method>
 <method name="ListUnitsByPatterns"><arg type="as" direction="in"/><arg type="as" direction="in"/><arg type="a(ssssssouso)" direction="out"/></method>
 <method name="StopUnit"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
</interface></node>"""
LOG = open(sys.argv[1], "a", buffering=1)
units = []
JOB = GLib.Variant("(o)", ("/org/freedesktop/systemd1/job/1",))

def call(conn, sender, path, iface, method, args, inv):
    a = args.unpack()
    if method == "StartTransientUnit" and a[0].endswith(".timer"):
        timer, service = dict(a[2]), dict(a[3][0][1])
        units.append(a[0])
        LOG.write("START %s %s wake=%s exec=%s\n" % (a[0], " ".join(t[1] for t in timer["TimersCalendar"]), timer.get("WakeSystem"), " ".join(service["ExecStart"][0][1])))
        inv.return_value(JOB)
    elif method == "ListUnitsByPatterns":
        found = [u for u in units if any(fnmatch.fnmatchcase(u, p) for p in a[1])]
        inv.return_value(GLib.Variant("(a(ssssssouso))", ([(u, "", "loaded", "active", "waiting", "", "/u", 0, "", "/") for u in found],)))
    elif method == "StopUnit" and a[0] in units:
        units.remove(a[0]); LOG.write("STOP %s\n" % a[0]); inv.return_value(JOB)
    else:
        inv.return_dbus_error("org.freedesktop.DBus.Error.NotSupported", method + " " + str(a[0]))

bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.register_object("/org/freedesktop/systemd1", Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, None, None)
Gio.bus_own_name_on_connection(bus, "org.freedesktop.systemd1", Gio.BusNameOwnerFlags.NONE, lambda *a: LOG.write("READY\n"), lambda *a: sys.exit(1))
GLib.MainLoop().run()
