# hostboxportal.py (hostbox.sh): what the desktop's portals make of the world.
#   rtkit: (outside, on the test's system bus) a stand-in for rtkit; prints "asked PID TID" as the portal names a thread
#   thread: (in the world) a thread of its own that asks the Realtime portal; prints "thread PID TID" as the world numbers it, then "granted" or the error; stays for 5 s
#   open: (in the world) the file dialog (FileChooser.OpenFile): prints "uri URI"
import os
import sys
import threading
import time

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib

RT, RTPATH = "org.freedesktop.RealtimeKit1", "/org/freedesktop/RealtimeKit1"
PORTAL, PATH = "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop"


def say(*a):
    print(*a, flush=True)


def rtkit():
    xml = """<node><interface name="org.freedesktop.RealtimeKit1">
      <method name="MakeThreadRealtimeWithPID"><arg type="t" direction="in"/><arg type="t" direction="in"/><arg type="u" direction="in"/></method>
      <method name="MakeThreadHighPriorityWithPID"><arg type="t" direction="in"/><arg type="t" direction="in"/><arg type="i" direction="in"/></method>
      <property name="RTTimeUSecMax" type="x" access="read"/><property name="MaxRealtimePriority" type="i" access="read"/>
      <property name="MinNiceLevel" type="i" access="read"/></interface></node>"""
    values = {"RTTimeUSecMax": GLib.Variant("x", 200000), "MaxRealtimePriority": GLib.Variant("i", 20), "MinNiceLevel": GLib.Variant("i", -15)}
    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM)

    def call(c, sender, path, itf, method, args, inv):
        pid, tid, _ = args.unpack()
        ns = lambda p: next(l.split()[-1] for l in open("/proc/%d/task/%d/status" % (pid, p)) if l.startswith("NSpid:"))
        say("asked", pid, tid, "in-world", ns(pid), ns(tid))
        inv.return_value(None)

    bus.register_object(RTPATH, Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0], call, lambda c, s, p, i, name: values[name], None)
    Gio.bus_own_name_on_connection(bus, RT, 0, None, None)
    GLib.MainLoop().run()


def thread():
    ids, end = [], threading.Event()
    t = threading.Thread(target=lambda: (ids.append(threading.get_native_id()), end.wait()))
    t.start()
    while not ids:
        time.sleep(0.01)
    say("thread", os.getpid(), ids[0])
    try:
        Gio.bus_get_sync(Gio.BusType.SESSION).call_sync(PORTAL, PATH, "org.freedesktop.portal.Realtime", "MakeThreadRealtimeWithPID",
                                                       GLib.Variant("(ttu)", (os.getpid(), ids[0], 10)), None, 0, 5000)
        say("granted")
    except GLib.Error as e:
        say("refused", e.message)
    end.set()


def dialog():
    bus, loop = Gio.bus_get_sync(Gio.BusType.SESSION), GLib.MainLoop()

    def response(c, sender, path, itf, signal, args):
        code, results = args.unpack()
        say("response", code)
        for u in results.get("uris", []):
            say("uri", u)
        loop.quit()

    bus.signal_subscribe(PORTAL, "org.freedesktop.portal.Request", "Response", None, None, 0, response)
    bus.call_sync(PORTAL, PATH, "org.freedesktop.portal.FileChooser", "OpenFile", GLib.Variant("(ssa{sv})", ("", "test", {})), None, 0, 5000)
    GLib.timeout_add(10000, loop.quit)
    loop.run()


{"rtkit": rtkit, "thread": thread, "open": dialog}[sys.argv[1]]()
