#!/usr/bin/python3 -I
"""Test notification service on a private session bus (gui.sh): org.freedesktop.Notifications that logs every Notify /
CloseNotification as one line to LOG ("NOTIFY id app|summary|body|icon|actions|hints": the hints as name=value, image-data as
WxH), plus the user's side in io.github.jimbambuli.ahl.TestNotify: Click(id) emits ActionInvoked(id, "default") as a click on
the desktop would (appdrive.py notify-click), ClickToken(id, token) the same after ActivationToken(id, token), Action(id, name) ActionInvoked(id, name) as a button, Dismiss(id)
NotificationClosed(id, 2) as the user's dismissal; Mode(sound, inhibited) the capability "sound" and the property Inhibited
(Do Not Disturb), both off at the start; Unknown() a service without that property, as GNOME Shell's.
usage: notifyd.py LOG"""
import sys
from gi.repository import Gio, GLib

XML = """<node>
 <interface name="org.freedesktop.Notifications">
  <method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
   <arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/>
   <arg type="i" direction="in"/><arg type="u" direction="out"/></method>
  <method name="CloseNotification"><arg type="u" direction="in"/></method>
  <method name="GetCapabilities"><arg type="as" direction="out"/></method>
  <property name="Inhibited" type="b" access="read"/>
  <method name="GetServerInformation"><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/><arg type="s" direction="out"/></method>
  <signal name="ActivationToken"><arg type="u"/><arg type="s"/></signal>
  <signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
  <signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
 </interface>
 <interface name="io.github.jimbambuli.ahl.TestNotify"><method name="Click"><arg type="u" direction="in"/></method>
  <method name="ClickToken"><arg type="u" direction="in"/><arg type="s" direction="in"/></method>
  <method name="Action"><arg type="u" direction="in"/><arg type="s" direction="in"/></method>
  <method name="Dismiss"><arg type="u" direction="in"/></method>
  <method name="Mode"><arg type="b" direction="in"/><arg type="b" direction="in"/></method><method name="Unknown"/></interface>
</node>"""
LOG = open(sys.argv[1], "a", buffering=1)
state = {"next": 1, "sound": False, "inhibited": False}

def call(conn, sender, path, iface, method, args, inv):
    if method == "Notify":
        app, rep, icon, summary, body, actions, hints, _ = args.unpack()
        nid = rep or state["next"]; state["next"] = max(state["next"], nid + 1)
        hv = ["%s=%s" % (k, "%dx%d" % (v[0], v[1]) if k == "image-data" else v) for k, v in sorted(hints.items())]
        LOG.write("NOTIFY %d %s|%s|%s|%s|%s|%s\n" % (nid, app, summary, body, icon, ",".join(actions), ",".join(hv)))
        inv.return_value(GLib.Variant("(u)", (nid,)))
    elif method == "CloseNotification":
        nid = args.unpack()[0]; LOG.write("CLOSE %d\n" % nid)
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "NotificationClosed", GLib.Variant("(uu)", (nid, 3)))
        inv.return_value(None)
    elif method == "GetCapabilities": inv.return_value(GLib.Variant("(as)", (["actions", "body", "body-markup", "icon-static"] + (["sound"] if state["sound"] else []),)))
    elif method == "GetServerInformation": inv.return_value(GLib.Variant("(ssss)", ("ahl-test", "ahl", "1", "1.2")))
    elif method == "Click":
        nid = args.unpack()[0]; LOG.write("CLICK %d\n" % nid)
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "ActionInvoked", GLib.Variant("(us)", (nid, "default")))
        inv.return_value(None)
    elif method == "ClickToken":
        nid, token = args.unpack(); LOG.write("CLICK %d token\n" % nid)
        for signal, value in (("ActivationToken", token), ("ActionInvoked", "default")):
            conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", signal, GLib.Variant("(us)", (nid, value)))
        inv.return_value(None)
    elif method == "Action":
        nid, name = args.unpack(); LOG.write("ACTION %d %s\n" % (nid, name))
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "ActionInvoked", GLib.Variant("(us)", (nid, name)))
        inv.return_value(None)
    elif method == "Dismiss":
        nid = args.unpack()[0]; LOG.write("DISMISS %d\n" % nid)
        conn.emit_signal(None, "/org/freedesktop/Notifications", "org.freedesktop.Notifications", "NotificationClosed", GLib.Variant("(uu)", (nid, 2)))
        inv.return_value(None)

    elif method == "Mode":
        state["sound"], state["inhibited"] = args.unpack(); LOG.write("MODE sound %s inhibited %s\n" % (state["sound"], state["inhibited"]))
        inv.return_value(None)
    elif method == "Unknown": state["inhibited"] = None; inv.return_value(None)

def prop(conn, sender, path, iface, name): return None if state["inhibited"] is None else GLib.Variant("b", state["inhibited"])
def acquired(conn, name):
    for i in Gio.DBusNodeInfo.new_for_xml(XML).interfaces:
        conn.register_object("/org/freedesktop/Notifications", i, call, prop, None)

Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.Notifications", Gio.BusNameOwnerFlags.NONE, acquired, None, None)
GLib.MainLoop().run()
