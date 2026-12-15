#!/usr/bin/python3 -I
"""The other device of the Bluetooth hardware test (bt-hardware.sh), for a Linux phone or any machine with BlueZ: a GATT
server with the attributes the test app reads, writes and subscribes to, advertised as "AHL test peer", and an agent that
accepts a pairing without a question (the dialog is the tested desktop's). Nothing of the machine is changed for good: at
its end (Ctrl-C) the advertisement, the GATT server and the agent are gone, and every pairing made while it ran is removed.
The adapter must be on. Prints the adapter's address: the PEER of bt-hardware.sh.
usage: bt-peer.py [BUS-ADDRESS]    (the system bus by default; an address: a test bus, tests/smoke/btfake.py)"""
import sys
from gi.repository import Gio, GLib

B, PROPS, OM = 'org.bluez', 'org.freedesktop.DBus.Properties', 'org.freedesktop.DBus.ObjectManager'
ROOT = '/io/github/jimbambuli/ahl/peer'
def uuid(x): return '%08x-0000-1000-8000-00805f9b34fb' % x
OWN = '12345678-0000-4000-8000-00000000000%d'
def out(*a): print(*a, flush=True)

if len(sys.argv) > 1:
    conn = Gio.DBusConnection.new_for_address_sync(sys.argv[1], Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
else:
    conn = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
def call(path, itf, meth, args=None): return conn.call_sync(B, path, itf, meth, args, None, 0, 10000, None)
objects = call('/', OM, 'GetManagedObjects').unpack()[0]
adapters = sorted(p for p, d in objects.items() if B + '.Adapter1' in d)
if not adapters: sys.exit('no Bluetooth adapter at BlueZ')
A = adapters[0]
if not objects[A][B + '.Adapter1'].get('Powered'): sys.exit('the adapter %s is off: switch Bluetooth on first' % A)
known = {p for p, d in objects.items() if d.get(B + '.Device1', {}).get('Paired')}
out('adapter', A, 'address', objects[A][B + '.Adapter1']['Address'], '(the PEER of bt-hardware.sh)')

# the GATT server: the heart rate service (a measurement that notifies), a service of the test's own (a value to read and
# write, one that may not be read), and one of the services Android keeps from apps (FIDO)
value = {'own': b'alt'}
notifying = [False]
SERVICES = {
    ROOT + '/service0': {'UUID': uuid(0x180d)},
    ROOT + '/service1': {'UUID': OWN % 1},
    ROOT + '/service2': {'UUID': uuid(0xfffd)},
}
CHARS = {
    ROOT + '/service0/char0': {'UUID': uuid(0x2a37), 'Flags': ['read', 'notify']},
    ROOT + '/service1/char0': {'UUID': OWN % 2, 'Flags': ['read', 'write', 'write-without-response']},
    ROOT + '/service1/char1': {'UUID': OWN % 3, 'Flags': ['read']},
    ROOT + '/service2/char0': {'UUID': uuid(0xfff1), 'Flags': ['read']},
}
RATE, VALUE, SECRET = ROOT + '/service0/char0', ROOT + '/service1/char0', ROOT + '/service1/char1'
def managed():
    r = {p: {B + '.GattService1': {'UUID': GLib.Variant('s', d['UUID']), 'Primary': GLib.Variant('b', True)}} for p, d in SERVICES.items()}
    for p, d in CHARS.items():
        r[p] = {B + '.GattCharacteristic1': {'UUID': GLib.Variant('s', d['UUID']), 'Service': GLib.Variant('o', p.rsplit('/', 1)[0]), 'Flags': GLib.Variant('as', d['Flags'])}}
    return r
def info(xml): return Gio.DBusNodeInfo.new_for_xml('<node>' + xml + '</node>').interfaces[0]
def on_tree(c, sender, path, itf, meth, p, inv): inv.return_value(GLib.Variant('(a{oa{sa{sv}}})', (managed(),)))
def on_char(c, sender, path, itf, meth, p, inv):
    a = p.unpack()
    out('central:', meth, path[len(ROOT):], *(bytes(x) if isinstance(x, list) else '' for x in a[:1]))
    if meth == 'ReadValue':
        if path == SECRET: return inv.return_dbus_error(B + '.Error.NotPermitted', 'Read not permitted')
        return inv.return_value(GLib.Variant('(ay)', (value['own'] if path == VALUE else bytes([0, 70]) if path == RATE else b'x',)))
    if meth == 'WriteValue': value['own'] = bytes(a[0])
    if meth == 'StartNotify': notifying[0] = True
    if meth == 'StopNotify': notifying[0] = False
    inv.return_value(None)
def on_props(c, sender, path, itf, meth, p, inv):
    a = p.unpack()
    d = managed().get(path, {}).get(a[0]) if path != ROOT + '/advertisement' else ADVERTISEMENT
    if d is None: return inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'no such interface')
    if meth == 'GetAll': return inv.return_value(GLib.Variant('(a{sv})', (d,)))
    inv.return_value(GLib.Variant('(v)', (d[a[1]],)))
PX = info('<interface name="%s"><method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>'
          '<method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method></interface>' % PROPS)
CX = info('<interface name="%s.GattCharacteristic1"><method name="ReadValue"><arg type="a{sv}" direction="in"/><arg type="ay" direction="out"/></method>'
          '<method name="WriteValue"><arg type="ay" direction="in"/><arg type="a{sv}" direction="in"/></method><method name="StartNotify"/><method name="StopNotify"/></interface>' % B)
conn.register_object(ROOT, info('<interface name="%s"><method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method></interface>' % OM), on_tree, None, None)
for p in SERVICES: conn.register_object(p, PX, on_props, None, None)
for p in CHARS:
    conn.register_object(p, PX, on_props, None, None)
    conn.register_object(p, CX, on_char, None, None)
beat = [0]
def tick():
    beat[0] += 1
    if notifying[0]:
        conn.emit_signal(None, RATE, PROPS, 'PropertiesChanged', GLib.Variant('(sa{sv}as)', (B + '.GattCharacteristic1', {'Value': GLib.Variant('ay', bytes([0, 70 + beat[0] % 2]))}, [])))
    return True
GLib.timeout_add(300, tick)

# the advertisement: connectable, with the heart rate service the test app's scan filters by
ADVERTISEMENT = {'Type': GLib.Variant('s', 'peripheral'), 'ServiceUUIDs': GLib.Variant('as', [uuid(0x180d)]), 'LocalName': GLib.Variant('s', 'AHL test peer')}
def on_advertisement(c, sender, path, itf, meth, p, inv): out('advertisement released by BlueZ'); inv.return_value(None)
conn.register_object(ROOT + '/advertisement', PX, on_props, None, None)
conn.register_object(ROOT + '/advertisement', info('<interface name="%s.LEAdvertisement1"><method name="Release"/></interface>' % B), on_advertisement, None, None)

# the agent: no keys and no display, so a pairing is accepted here without a question
def on_agent(c, sender, path, itf, meth, p, inv): out('agent:', meth, *p.unpack()); inv.return_value(None)
AX = info('<interface name="%s.Agent1"><method name="Release"/><method name="Cancel"/><method name="RequestAuthorization"><arg type="o" direction="in"/></method>'
          '<method name="AuthorizeService"><arg type="o" direction="in"/><arg type="s" direction="in"/></method>'
          '<method name="RequestConfirmation"><arg type="o" direction="in"/><arg type="u" direction="in"/></method></interface>' % B)
conn.register_object(ROOT + '/agent', AX, on_agent, None, None)

# BlueZ reads the objects above while it registers them: the calls are answered from the main loop, one after the other
done = []
STEPS = [('GATT server', A, B + '.GattManager1', 'RegisterApplication', GLib.Variant('(oa{sv})', (ROOT, {}))),
         ('advertisement', A, B + '.LEAdvertisingManager1', 'RegisterAdvertisement', GLib.Variant('(oa{sv})', (ROOT + '/advertisement', {}))),
         ('agent', '/org/bluez', B + '.AgentManager1', 'RegisterAgent', GLib.Variant('(os)', (ROOT + '/agent', 'NoInputNoOutput'))),
         ('default agent', '/org/bluez', B + '.AgentManager1', 'RequestDefaultAgent', GLib.Variant('(o)', (ROOT + '/agent',)))]
def register(i):
    if i == len(STEPS): out('ready: start bt-hardware.sh on the desktop now; end this with Ctrl-C when it is done'); return
    what, path, itf, meth, args = STEPS[i]
    def answered(c, r):
        try: c.call_finish(r); done.append(what); out(what, 'registered')
        except GLib.Error as e: out(what, 'NOT registered:', e.message)
        register(i + 1)
    conn.call(B, path, itf, meth, args, None, 0, 10000, None, answered)
def on_device(c, sender, path, itf, sig, p):
    name, changed, _ = p.unpack()
    if name == B + '.Device1' and ('Connected' in changed or 'Paired' in changed): out('device', path.rsplit('/', 1)[1], {k: changed[k] for k in ('Connected', 'Paired') if k in changed})
conn.signal_subscribe(B, PROPS, 'PropertiesChanged', None, None, 0, on_device)
register(0)

loop = GLib.MainLoop()
try:
    from gi.repository import GLibUnix
    signal_add = GLibUnix.signal_add
except ImportError:   # PyGObject before 3.50
    signal_add = GLib.unix_signal_add
for s in (2, 15): signal_add(GLib.PRIORITY_DEFAULT, s, loop.quit)
try: loop.run()
finally:
    for what, path, itf, meth, args in (('agent', '/org/bluez', B + '.AgentManager1', 'UnregisterAgent', GLib.Variant('(o)', (ROOT + '/agent',))),
            ('advertisement', A, B + '.LEAdvertisingManager1', 'UnregisterAdvertisement', GLib.Variant('(o)', (ROOT + '/advertisement',))),
            ('GATT server', A, B + '.GattManager1', 'UnregisterApplication', GLib.Variant('(o)', (ROOT,)))):
        if what in done:
            try: call(path, itf, meth, args)
            except GLib.Error as e: out(what, 'not unregistered:', e.message)
    for p, d in call('/', OM, 'GetManagedObjects').unpack()[0].items():
        if d.get(B + '.Device1', {}).get('Paired') and p not in known:
            try: call(A, B + '.Adapter1', 'RemoveDevice', GLib.Variant('(o)', (p,))); out('removed the pairing with', d[B + '.Device1']['Address'])
            except GLib.Error as e: out('pairing with', d[B + '.Device1']['Address'], 'NOT removed:', e.message)
    out('ended')
