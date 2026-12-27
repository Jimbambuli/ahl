#!/usr/bin/python3 -I
"""Fake NetworkManager for the broker's system smoke test (sys.sh): its own bus (dbus-daemon, printed as "bus ADDRESS"),
the NetworkManager objects ConnectivityService reads (manager, active connection, device, IP4Config, IP6Config) and
PropertiesChanged on the manager when the state named in the control file changes: ethernet | wifi-metered | both
(ethernet the primary connection, wifi-metered active beside it) | none | wifi (the CTS setup's Wi-Fi alone). Its devices
(GetDevices, GetDeviceByIpIface) with type and state; wlan0 a Wi-Fi device (WifiService: its wireless properties, an access
point "ahl-test" and an open one, "ahl-open"; RequestScan: a scan that ends after 0.5 s, LastScan anew); a saved
connection for each device (Settings), ActivateConnection; the radio switch WirelessEnabled (Set): off, the Wi-Fi
connection ends, on again, it is active again. A state may carry "+portal" (NetworkManager's connectivity check finds a
captive portal: Connectivity 2), "+metered" (the active devices metered: Metered 1) and "+radiooff" (WirelessEnabled off
from the desktop's switch; a state without it turns it on again) and "+nowifi" (a desktop without a Wi-Fi device: GetDevices
without wlan0, its saved connection stays, as NetworkManager keeps one; with "ethernet" only), "+gone" (the first of the
active connections it names ended meanwhile: no such object) and "+silent" (the manager's properties are not answered). An active connection has a DHCPv4 lease (DHCP4Config).
usage: nmfake.py CONTROLFILE [host]"""
import ctypes, os, signal, socket, subprocess, sys
from gi.repository import Gio, GLib

ctl = sys.argv[1]
open(ctl, 'w').write('ethernet\n')
# AHL_FAKE_BUS: on that bus (the system bus of another fake), else on a bus of its own
addr = os.environ.get('AHL_FAKE_BUS')
ctypes.CDLL(None).prctl(1, signal.SIGTERM)   # PR_SET_PDEATHSIG: with the script that started it, whatever its end, and its bus with it (below)
bus = None if addr else subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address=1', '--address=unix:path=' + ctl + '.bus'],
                                         stdout=subprocess.PIPE, text=True)
addr = addr or bus.stdout.readline().strip()
conn = Gio.DBusConnection.new_for_address_sync(addr, Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT
                                               | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
conn.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
               GLib.Variant('(su)', ('org.freedesktop.NetworkManager', 0)), None, 0, -1, None)
print('bus', addr, flush=True)

NM = 'org.freedesktop.NetworkManager'
P = '/org/freedesktop/NetworkManager'
STATES = {
    'ethernet': dict(ac=P + '/ActiveConnection/1', type='802-3-ethernet', iface='eth0', addr='192.0.2.10', gw='192.0.2.1',
                     dns='192.0.2.53', metered=4, n=1),
    'wifi-metered': dict(ac=P + '/ActiveConnection/2', type='802-11-wireless', iface='wlan0', addr='198.51.100.20',
                         gw='198.51.100.1', dns='198.51.100.53', metered=1, n=2),
    # the CTS setup's Wi-Fi (tests/cts/session.sh): interface and addresses pasta gives the namespace, IPv6 2001:db8::3/64 via fe80::1, DNS only over IPv4
    'wifi': dict(ac=P + '/ActiveConnection/3', type='802-11-wireless', iface='wlan0', addr='10.0.2.15', gw='10.0.2.2', dns='10.0.2.3',
                 metered=4, n=3, dns6=False),
}
cur = ['ethernet']
# host: in the machine's own network namespace the networks are on interfaces that are not there (ifindex 0: nothing bound), never on a real one; their DNS server is the machine's resolver (first IPv4 nameserver of /etc/resolv.conf)
if sys.argv[2:] == ['host']:
    have = {n for _, n in socket.if_nameindex()}
    ns = [l.split()[1] for l in open('/etc/resolv.conf') if l.split()[:1] == ['nameserver'] and '.' in l.split()[1]]
    for s in STATES.values():
        s['iface'] = 'fake-' + s['iface']
        if s['iface'] in have:
            sys.exit('nmfake: ' + s['iface'] + ' is an interface of the machine')
        if ns:
            s['dns'], s['dns6'] = ns[0], False
ACTIVE = {'ethernet': ['ethernet'], 'wifi-metered': ['wifi-metered'], 'both': ['ethernet', 'wifi-metered'], 'wifi': ['wifi']}
radio = [True]   # WirelessEnabled: off, no Wi-Fi connection is active; on again, NetworkManager connects the saved one (autoconnect)

def flags():
    return cur[0].split('+')[1:]

def active():
    return [k for k in ACTIVE.get(cur[0].split('+')[0], []) if radio[0] or STATES[k]['type'] != '802-11-wireless']

def st():
    a = active()
    return STATES[a[0]] if a else None

def mgr_props():
    s = st()
    return {'WirelessEnabled': GLib.Variant('b', radio[0]), 'WirelessHardwareEnabled': GLib.Variant('b', True), 'State': GLib.Variant('u', 70 if s else 20), 'Connectivity': GLib.Variant('u', (2 if 'portal' in flags() else 4) if s else 1),
            'Metered': GLib.Variant('u', (1 if 'metered' in flags() else s['metered']) if s else 0), 'PrimaryConnection': GLib.Variant('o', s['ac'] if s else '/'),
            'PrimaryConnectionType': GLib.Variant('s', s['type'] if s else ''),
            'ConnectivityCheckUri': GLib.Variant('s', 'http://nmcheck.example.test/check_network_status.txt'),
            'ActiveConnections': GLib.Variant('ao', [P + '/ActiveConnection/9'] * ('gone' in flags()) + [STATES[k]['ac'] for k in active()])}

def saved(s):   # its saved connection (Settings.Connection)
    return P + '/Settings/%d' % s['n']

def props(path, iface):
    if path == P:
        return mgr_props()
    for s in STATES.values():
        n = s['n']
        if path == s['ac']:
            return {'Type': GLib.Variant('s', s['type']), 'Devices': GLib.Variant('ao', [P + '/Devices/%d' % n]),
                    'Connection': GLib.Variant('o', saved(s)), 'Dhcp4Config': GLib.Variant('o', P + '/DHCP4Config/%d' % n),
                    'Ip4Config': GLib.Variant('o', P + '/IP4Config/%d' % n), 'Ip6Config': GLib.Variant('o', P + '/IP6Config/%d' % n)}
        if path == P + '/Devices/%d' % n:
            on = any(STATES[k] is s for k in active())
            wifi = s['type'] == '802-11-wireless'
            d = {'Interface': GLib.Variant('s', s['iface']), 'IpInterface': GLib.Variant('s', s['iface']), 'Mtu': GLib.Variant('u', 1500),
                 'Metered': GLib.Variant('u', 1 if on and 'metered' in flags() else s['metered']), 'State': GLib.Variant('u', 100 if on else 20 if wifi and not radio[0] else 30),
                 'ActiveConnection': GLib.Variant('o', s['ac'] if on else '/'),
                 'DeviceType': GLib.Variant('u', 2 if wifi else 1)}
            if s['type'] == '802-11-wireless':   # the wireless properties too (one dictionary for all interfaces of the object)
                d.update({'HwAddress': GLib.Variant('s', '02:00:00:00:00:%02d' % n), 'Bitrate': GLib.Variant('u', 433300),
                          'ActiveAccessPoint': GLib.Variant('o', AP if on else '/'), 'WirelessCapabilities': GLib.Variant('u', 1792),
                          'AccessPoints': GLib.Variant('ao', [AP, AP2]), 'LastScan': GLib.Variant('x', last_scan[0])})
            return d
        if path == P + '/IP4Config/%d' % n:
            return {'AddressData': GLib.Variant('aa{sv}', [{'address': GLib.Variant('s', s['addr']), 'prefix': GLib.Variant('u', 24)}]),
                    'Gateway': GLib.Variant('s', s['gw']),
                    'NameserverData': GLib.Variant('aa{sv}', [{'address': GLib.Variant('s', s['dns'])}]),
                    'Domains': GLib.Variant('as', ['example.test']), 'Searches': GLib.Variant('as', [])}
        if path == P + '/DHCP4Config/%d' % n:   # NetworkManager's option names, string values
            return {'Options': GLib.Variant('a{sv}', {'ip_address': GLib.Variant('s', s['addr']), 'dhcp_server_identifier': GLib.Variant('s', s['gw']),
                                                      'dhcp_lease_time': GLib.Variant('s', '86400')})}
        if path == P + '/IP6Config/%d' % n:
            return {'AddressData': GLib.Variant('aa{sv}', [{'address': GLib.Variant('s', '2001:db8::%d' % n), 'prefix': GLib.Variant('u', 64)}]),
                    'Gateway': GLib.Variant('s', 'fe80::1'),
                    'Nameservers': GLib.Variant('aay', [bytes([0x20, 0x01, 0x0d, 0xb8] + [0] * 11 + [0x53])] if s.get('dns6', True) else []),
                    'Domains': GLib.Variant('as', []), 'Searches': GLib.Variant('as', [])}
    if path == AP:
        return {'Ssid': GLib.Variant('ay', b'ahl-test'), 'HwAddress': GLib.Variant('s', '02:00:00:00:01:01'), 'Strength': GLib.Variant('y', 80),
                'Frequency': GLib.Variant('u', 5180), 'Flags': GLib.Variant('u', 1), 'WpaFlags': GLib.Variant('u', 0),
                'RsnFlags': GLib.Variant('u', 0x188), 'LastSeen': GLib.Variant('i', 1000), 'Mode': GLib.Variant('u', 2), 'MaxBitrate': GLib.Variant('u', 866000),
                'Bandwidth': GLib.Variant('u', 80)}
    if path == AP2:
        return {'Ssid': GLib.Variant('ay', b'ahl-open'), 'HwAddress': GLib.Variant('s', '02:00:00:00:01:02'), 'Strength': GLib.Variant('y', 40),
                'Frequency': GLib.Variant('u', 2437), 'Flags': GLib.Variant('u', 0), 'WpaFlags': GLib.Variant('u', 0),
                'RsnFlags': GLib.Variant('u', 0), 'LastSeen': GLib.Variant('i', 1000), 'Mode': GLib.Variant('u', 2), 'MaxBitrate': GLib.Variant('u', 144000),
                'Bandwidth': GLib.Variant('u', 20)}
    return {}
AP = P + '/AccessPoint/1'
AP2 = P + '/AccessPoint/2'
last_scan = [1000]   # Device.Wireless LastScan (ms, CLOCK_BOOTTIME)

PROPS_XML = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.DBus.Properties">
<method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
<method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
<method name="Set"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/></method>
<signal name="PropertiesChanged"><arg type="s"/><arg type="a{sv}"/><arg type="as"/></signal></interface></node>''').interfaces[0]

def changed():   # the manager's and the devices' properties
    conn.emit_signal(None, P, 'org.freedesktop.DBus.Properties', 'PropertiesChanged', GLib.Variant('(sa{sv}as)', (NM, mgr_props(), [])))
    for s in STATES.values():
        d = P + '/Devices/%d' % s['n']
        conn.emit_signal(None, d, 'org.freedesktop.DBus.Properties', 'PropertiesChanged',
                         GLib.Variant('(sa{sv}as)', (NM + '.Device', {k: props(d, '')[k] for k in ('State', 'ActiveConnection', 'Metered')}, [])))

unanswered = []   # kept: an invocation that goes without an answer is one
def call(c, sender, path, iface, method, params, inv):
    if method == 'Set':   # only the radio switch (polkit would ask; here it is allowed)
        if path != P or params.unpack()[1] != 'WirelessEnabled':
            return inv.return_dbus_error('org.freedesktop.DBus.Error.PropertyReadOnly', 'read only')
        radio[0] = bool(params.unpack()[2])
        print('radio', radio[0], flush=True)
        inv.return_value(None)
        return changed()
    if path == P and 'silent' in flags():
        print('not answered: silent', flush=True)
        return unanswered.append(inv)
    p = props(path, params.unpack()[0])
    if method == 'GetAll':
        inv.return_value(GLib.Variant('(a{sv})', (p,)))
    elif params.unpack()[1] in p:
        inv.return_value(GLib.Variant('(v)', (p[params.unpack()[1]],)))
    else:
        inv.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs', 'no such property')

paths = [P] + [x for s in STATES.values() for x in (s['ac'], P + '/Devices/%d' % s['n'], P + '/IP4Config/%d' % s['n'], P + '/IP6Config/%d' % s['n'],
                                                     P + '/DHCP4Config/%d' % s['n'])]
for path in paths + [AP, AP2]:
    conn.register_object(path, PROPS_XML, call, None, None)

# Device.Wireless RequestScan (polkit would ask; here allowed): the scan ends after 0.5 s with a new LastScan
WIRELESS_XML = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.NetworkManager.Device.Wireless">
<method name="RequestScan"><arg type="a{sv}" direction="in"/></method></interface></node>''').interfaces[0]
def scanned(d):
    last_scan[0] += 1000
    conn.emit_signal(None, d, 'org.freedesktop.DBus.Properties', 'PropertiesChanged',
                     GLib.Variant('(sa{sv}as)', (NM + '.Device.Wireless', {'LastScan': GLib.Variant('x', last_scan[0])}, [])))
    return False
def wireless_call(c, sender, path, iface, method, params, inv):
    print('scan requested', path, flush=True)
    inv.return_value(None)
    GLib.timeout_add(500, scanned, path)
for s in STATES.values():
    if s['type'] == '802-11-wireless':
        conn.register_object(P + '/Devices/%d' % s['n'], WIRELESS_XML, wireless_call, None, None)

def setup():   # the state's setup: its devices and their saved connections
    return [STATES[k] for k in (['wifi'] if cur[0] == 'wifi' else ['ethernet', 'wifi-metered'])]
def devices():   # the devices of the state's setup ("+nowifi": no Wi-Fi device)
    return [s for s in setup() if not ('nowifi' in flags() and s['type'] == '802-11-wireless')]
NM_XML = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.NetworkManager">
<method name="GetDevices"><arg type="ao" direction="out"/></method>
<method name="GetDeviceByIpIface"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
<method name="ActivateConnection"><arg type="o" direction="in"/><arg type="o" direction="in"/><arg type="o" direction="in"/><arg type="o" direction="out"/></method>
</interface></node>''').interfaces[0]
def nm_call(c, sender, path, iface, method, params, inv):
    if method == 'GetDevices':
        return inv.return_value(GLib.Variant('(ao)', ([P + '/Devices/%d' % s['n'] for s in devices()],)))
    if method == 'ActivateConnection':   # the saved connection of an active one: active already (no other is saved)
        for k in active():
            if saved(STATES[k]) == params.unpack()[0]:
                return inv.return_value(GLib.Variant('(o)', (STATES[k]['ac'],)))
        return inv.return_dbus_error('org.freedesktop.NetworkManager.UnknownConnection', 'not available')
    for s in devices():
        if s['iface'] == params.unpack()[0]:
            return inv.return_value(GLib.Variant('(o)', (P + '/Devices/%d' % s['n'],)))
    inv.return_dbus_error('org.freedesktop.NetworkManager.UnknownDevice', 'no device')
conn.register_object(P, NM_XML, nm_call, None, None)

# the saved connections: one per device of the setup, without secrets (GetSettings does not give them)
SET_XML = Gio.DBusNodeInfo.new_for_xml('''<node><interface name="org.freedesktop.NetworkManager.Settings">
<method name="ListConnections"><arg type="ao" direction="out"/></method></interface>
<interface name="org.freedesktop.NetworkManager.Settings.Connection">
<method name="GetSettings"><arg type="a{sa{sv}}" direction="out"/></method></interface></node>''').interfaces
def settings_call(c, sender, path, iface, method, params, inv):
    if method == 'ListConnections':
        return inv.return_value(GLib.Variant('(ao)', ([saved(s) for s in setup()],)))
    s = next(s for s in STATES.values() if saved(s) == path)
    d = {'connection': {'id': GLib.Variant('s', s['iface'] + '-' + str(s['n'])), 'type': GLib.Variant('s', s['type']),
                        'uuid': GLib.Variant('s', '00000000-0000-4000-8000-%012d' % s['n']), 'interface-name': GLib.Variant('s', s['iface'])}}
    if s['type'] == '802-11-wireless':
        d['802-11-wireless'] = {'ssid': GLib.Variant('ay', b'ahl-test'), 'mode': GLib.Variant('s', 'infrastructure')}
        d['802-11-wireless-security'] = {'key-mgmt': GLib.Variant('s', 'wpa-psk')}
    inv.return_value(GLib.Variant('(a{sa{sv}})', (d,)))
conn.register_object(P + '/Settings', SET_XML[0], settings_call, None, None)
for s in STATES.values():
    conn.register_object(saved(s), SET_XML[1], settings_call, None, None)

def poll():
    try:
        want = open(ctl).read().strip()
    except OSError:
        return True
    if want and want != cur[0]:
        cur[0] = want
        radio[0] = 'radiooff' not in flags()
        changed()
        print('state', want, flush=True)
    return True

GLib.timeout_add(200, poll)
loop = GLib.MainLoop()
GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, 15, loop.quit)   # SIGTERM: stop the bus too
try:
    loop.run()
finally:
    if bus: bus.terminate()
