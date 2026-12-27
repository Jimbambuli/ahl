#!/usr/bin/python3 -I
"""A desktop's system tray for the smoke tests, on their own session bus: org.kde.StatusNotifierWatcher with a host, which reads each item as Plasma does.
Printed: "item SENDER PATH", "icon NAME found|missing" (looked for below the item's IconThemePath), "gone SENDER", as it signals them "title TEXT", "tooltip TEXT", "layout updated"; commands on stdin, for the last item:
  menu           AboutToShow, GetLayout: "entry DEPTH enabled|disabled|separator|submenu LABEL" each, then "end"
  token TOKEN    ProvideXdgActivationToken
  click LABEL    the menu's Event "clicked"; "clicked LABEL" or "no entry LABEL"
usage: trayhost.py [APP [FILE]]    (ends with stdin)
APP: also "plasma SECONDS shown N" and "plasma SECONDS hidden": Plasma's own icon for the Flatpak APP: it is among the Background portal's
BackgroundApps (N instances) and no item comes from one of these instances; an instance named in FILE (the test's own) does not count"""
import configparser, glob, os, sys, time
from gi.repository import Gio, GLib

W = 'org.kde.StatusNotifierWatcher'
XML = """<node><interface name="org.kde.StatusNotifierWatcher">
 <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method><method name="RegisterStatusNotifierHost"><arg type="s" direction="in"/></method>
 <property name="RegisteredStatusNotifierItems" type="as" access="read"/><property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
 <property name="ProtocolVersion" type="i" access="read"/>
 <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal><signal name="StatusNotifierHostRegistered"/></interface></node>"""
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
loop = GLib.MainLoop()
item, entries = [], {}
def out(*a): print(*a, flush=True)
APP = sys.argv[1] if len(sys.argv) > 1 else None
listed, own, last = [], None, None
def plasma():   # BackgroundAppsFilteredModel of plasma-workspace: an item's instance is that of its sender when it registers
    global last
    if not APP: return
    skip = open(sys.argv[2]).read().split() if len(sys.argv) > 2 and os.path.exists(sys.argv[2]) else []
    n = 0 if own in listed else len([i for i in listed if i not in skip])
    if bool(n) != last: out('plasma', '%.1f' % (time.time() - T0), 'shown ' + str(n) if n else 'hidden')
    last = bool(n)
def background(p):
    global listed
    if 'BackgroundApps' not in p: return
    listed = [a['instance'] for a in p['BackgroundApps'] if a['app_id'] == APP]
    out('listed', '%.1f' % (time.time() - T0), len(listed)); plasma()
def instance(sender):
    try:
        pid = bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetConnectionUnixProcessID', GLib.Variant('(s)', (sender,)), None, 0, -1, None).unpack()[0]
        c = configparser.ConfigParser(interpolation=None, strict=False); c.read('/proc/%d/root/.flatpak-info' % pid)
        return c.get('Instance', 'instance-id', fallback=None)
    except GLib.Error: return None
def ask(path, itf, method, args, then):
    def done(c, r):
        try: then(c.call_finish(r).unpack())
        except GLib.Error as e: out('error', method, e.message)
    bus.call(item[0], path, itf, method, args, None, 0, 20000, None, done)

def shown(p):
    p = p[0]
    item[2:] = [p['Menu']]
    d, n = p['IconThemePath'], p['IconName']
    out('icon', n, 'found' if d and glob.glob(d + '/hicolor/*/apps/' + n + '.svg') else 'missing', 'menu only' if p['ItemIsMenu'] else '')

def gone(c, n):
    global own
    out('gone', n)
    if APP and n == item[0]: own = None; out('left', '%.1f' % (time.time() - T0)); plasma()

def call(c, sender, path, itf, method, args, inv):
    global own
    inv.return_value(None)
    if method != 'RegisterStatusNotifierItem': return
    item[:] = [sender, args.unpack()[0]]
    out('item', *item)
    if APP: own = instance(sender); out('registered', '%.1f' % (time.time() - T0), own); plasma()
    def told(c, n, path, itf, sig, args):
        what = {'NewTitle': 'Title', 'NewToolTip': 'ToolTip'}.get(sig)
        if sig == 'LayoutUpdated': out('layout updated')
        elif what: ask(path, 'org.freedesktop.DBus.Properties', 'Get', GLib.Variant('(ss)', ('org.kde.StatusNotifierItem', what)), lambda r: out(what.lower(), r[0] if what == 'Title' else r[0][2]))
    bus.signal_subscribe(sender, None, None, None, None, 0, told)
    Gio.bus_watch_name_on_connection(bus, sender, 0, None, gone)
    ask(item[1], 'org.freedesktop.DBus.Properties', 'GetAll', GLib.Variant('(s)', ('org.kde.StatusNotifierItem',)), shown)

def get(c, sender, path, itf, name):
    return {'RegisteredStatusNotifierItems': GLib.Variant('as', item[:1]), 'IsStatusNotifierHostRegistered': GLib.Variant('b', True),
            'ProtocolVersion': GLib.Variant('i', 0)}[name]

def layout(r):
    entries.clear()
    def walk(e, depth):
        i, p, below = e
        if depth:
            label = p.get('label', '').replace('__', '_')
            entries[label] = i
            out('entry', depth, 'separator' if p.get('type') == 'separator' else 'submenu' if below else 'enabled' if p.get('enabled', True) else 'disabled', label)
        for b in below: walk(b, depth + 1)
    walk(r[1], 0)
    out('end')

MENU = 'com.canonical.dbusmenu'
def command(src, cond):
    l = sys.stdin.readline()
    if not l: loop.quit(); return False
    what, _, arg = l.rstrip('\n').partition(' ')
    if what == 'menu':
        ask(item[2], MENU, 'AboutToShow', GLib.Variant('(i)', (0,)), lambda r: ask(item[2], MENU, 'GetLayout', GLib.Variant('(iias)', (0, -1, [])), layout))
    elif what == 'token': ask(item[1], 'org.kde.StatusNotifierItem', 'ProvideXdgActivationToken', GLib.Variant('(s)', (arg,)), lambda r: out('token given'))
    elif what == 'click':
        if arg not in entries: out('no entry', arg)
        else: ask(item[2], MENU, 'Event', GLib.Variant('(isvu)', (entries[arg], 'clicked', GLib.Variant('s', ''), 0)), lambda r: out('clicked', arg))
    return True

bus.register_object('/StatusNotifierWatcher', Gio.DBusNodeInfo.new_for_xml(XML).interfaces[0], call, get, None)
Gio.bus_own_name_on_connection(bus, W, 0, lambda c, n: out('tray'), None)
T0 = time.time()
if APP:
    M = 'org.freedesktop.background.Monitor'
    bus.signal_subscribe(M, 'org.freedesktop.DBus.Properties', 'PropertiesChanged', None, None, 0, lambda c, n, p, i, s, a: background(a.unpack()[1]))
GLib.io_add_watch(sys.stdin, GLib.PRIORITY_DEFAULT, GLib.IO_IN | GLib.IO_HUP, command)
loop.run()
