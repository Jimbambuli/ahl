#!/usr/bin/python3 -I
"""Fake Print portal (xdg-desktop-portal) on the test session's bus for print.sh. PreparePrint answers by the title: ANSWERS
has the settings and the page setup a desktop's dialog returns (GTK's and KDE's words for yes, KDE's numbers of paper), "no" is
cancelled, a title that begins with "open" is left without an answer (its dialog stays open until the request is closed).
Print keeps the document it gets as DIR/TITLE.pdf; "error" is a D-Bus error, "kde" answers 2 as KDE's backend does, "a4" is
answered after a second. Each call a line on stdout. usage: printfake.py DIR"""
import json, os, sys
from gi.repository import Gio, GLib
XML = '''<node><interface name="org.freedesktop.portal.Print"><property name="version" type="u" access="read"/>
<method name="PreparePrint"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="a{sv}" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method>
<method name="Print"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="h" direction="in"/>
<arg type="a{sv}" direction="in"/><arg type="o" direction="out"/></method></interface>
<interface name="org.freedesktop.portal.Request"><method name="Close"/></interface></node>'''
NODE = Gio.DBusNodeInfo.new_for_xml(XML)
A4 = {'PPDName': 'A4', 'DisplayName': 'A4', 'Width': 210.0, 'Height': 297.0, 'MarginTop': 5.0, 'MarginBottom': 5.0,
      'MarginLeft': 5.0, 'MarginRight': 5.0, 'Orientation': 'portrait'}
KDE = {'n-copies': '1', 'resolution': '96', 'use-color': 'yes', 'duplex': 'simplex', 'collate': 'yes', 'reverse': 'no', 'print-pages': 'all'}
ANSWERS = {
    'a4': ({}, A4),
    'a5': ({'print-pages': 'ranges', 'page-ranges': '1-2,4', 'use-color': 'false', 'duplex': 'vertical', 'n-copies': '3', 'resolution': '600'},
           {**A4, 'PPDName': 'A5', 'Width': 148.0, 'Height': 210.0, 'Orientation': 'landscape'}),
    'every': ({'print-pages': 'ranges', 'page-ranges': '2-3'}, A4),
    'even': ({'page-set': 'even', 'output-uri': 'file:///tmp/x.pdf'}, A4),
    'cups': ({'page-set': 'even'}, A4),
    'beyond': ({'print-pages': 'ranges', 'page-ranges': '20-30'}, A4),
    'kde': (KDE, {**A4, 'PPDName': 'Letter', 'Width': 215.9, 'Height': 279.4}),
    'custom': (KDE, {'Name': 'Card', 'DisplayName': 'Card', 'Width': 100.0, 'Height': 150.0, 'Orientation': 'portrait'}),
}
objects, tokens = {}, {}


def variants(d): return GLib.Variant('a{sv}', {k: GLib.Variant('d' if isinstance(v, float) else 's', v) for k, v in d.items()})


def closed(c, sender, path, itf, m, p, inv):
    print('Close', objects[path][1], flush=True)
    c.unregister_object(objects.pop(path)[0])
    inv.return_value(None)


def call(c, sender, path, itf, m, p, inv):
    a = p.unpack()
    parent, title, o = a[0], a[1], a[-1]
    req = '/org/freedesktop/portal/desktop/request/%s/%s' % (sender[1:].replace('.', '_'), o['handle_token'])
    code, r, wait = 0, {}, 0
    if m == 'PreparePrint':
        print(m, title, 'parent=' + parent, json.dumps(a[2], sort_keys=True), json.dumps(a[3], sort_keys=True),
              json.dumps({k: v for k, v in o.items() if k != 'handle_token'}), flush=True)
        if title.startswith('open'):
            objects[req] = (c.register_object(req, NODE.interfaces[1], closed, None, None), title)
            inv.return_value(GLib.Variant('(o)', (req,)))
            return
        if title == 'no': code = 1
        else:
            settings, page = ANSWERS.get(title, ANSWERS['a4'])
            tokens[len(tokens) + 4000000000] = title   # above 2^31: a uint32
            r = {'settings': variants(settings), 'page-setup': variants(page), 'token': GLib.Variant('u', len(tokens) + 3999999999)}
    else:
        if title == 'error':
            print(m, title, 'error', flush=True)
            inv.return_dbus_error('org.freedesktop.portal.Error.Failed', 'no printer today')
            return
        fd = inv.get_message().get_unix_fd_list().get(a[2])
        with os.fdopen(fd, 'rb') as f: data = f.read()
        with open(os.path.join(sys.argv[1], title + '.pdf'), 'wb') as f: f.write(data)
        print(m, title, 'token=' + str(tokens.pop(o.get('token'), None)), len(data), flush=True)
        if title == 'kde': code = 2
        if title == 'a4': wait = 1000   # as a slow desktop: the test app, which asks every 20 ms, sees the job started
    inv.return_value(GLib.Variant('(o)', (req,)))
    answer = lambda: c.emit_signal(sender, req, 'org.freedesktop.portal.Request', 'Response', GLib.Variant('(ua{sv})', (code, r))) and False
    if wait: GLib.timeout_add(wait, answer)
    else: answer()


def acquired(c, name): c.register_object('/org/freedesktop/portal/desktop', NODE.interfaces[0], call, lambda *a: GLib.Variant('u', 4), None)


Gio.bus_own_name(Gio.BusType.SESSION, 'org.freedesktop.portal.Desktop', Gio.BusNameOwnerFlags.NONE, acquired,
                 lambda c, n: print('ready', flush=True), lambda c, n: sys.exit(1))
GLib.MainLoop().run()
