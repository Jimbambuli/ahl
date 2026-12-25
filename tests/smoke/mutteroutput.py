# mutteroutput.py N scale:X|rotation:none|left|inverted|right|disable|enable: a monitor of a Mutter test session (the Nth, from 1) as GNOME's display settings change it
# (org.gnome.Mutter.DisplayConfig, temporary); prints the monitors' logical sizes then. KWin's test sessions have kscreen-doctor.
import sys
from gi.repository import Gio, GLib

bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
NAME = 'org.gnome.Mutter.DisplayConfig'


def call(method, args=None):
    return bus.call_sync(NAME, '/org/gnome/Mutter/DisplayConfig', NAME, method, args, None, 0, 5000, None).unpack()


serial, monitors, logical, _ = call('GetCurrentState')
name = monitors[int(sys.argv[1]) - 1][0][0]
what, _, value = sys.argv[2].partition(':')
mode = {m[0][0]: next((q for q in m[1] if q[6].get('is-current')), m[1][0]) for m in monitors}
on = {entry[5][0][0]: [entry[2], entry[3]] for entry in logical}   # its scale and transform
if what == 'disable':
    on.pop(name, None)
elif what == 'enable':
    on.setdefault(name, [1.0, 0])
elif what == 'scale':   # the nearest one Mutter has for the mode
    on[name][0] = min(mode[name][5], key=lambda s: abs(s - float(value)))
else:
    on[name][1] = ['none', 'left', 'inverted', 'right'].index(value)
x, config = 0, []
for connector in (m[0][0] for m in monitors if m[0][0] in on):
    scale, transform = on[connector]
    size = mode[connector][1:3]
    width, height = (round(s / scale) for s in (reversed(size) if transform % 2 else size))
    config.append((x, 0, scale, transform, x == 0, [(connector, mode[connector][0], {})]))
    print(connector, '%dx%d' % (width, height))
    x += width
call('ApplyMonitorsConfig', GLib.Variant('(uua(iiduba(ssa{sv}))a{sv})', (serial, 1, config, {})))
