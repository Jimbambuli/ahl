#!/bin/bash
# titlebars.sh OUT kwin|mutter [FONT]: the desktop's own title bars, for comparing the world's window bars (ahl.DesktopLook,
# round SF1), in a private test session (its own runtime directory and session bus, never the user's):
#   kwin    KCalc with KWin's Breeze decoration in a KDE session's environment, kdeglobals [WM] activeFont FONT (QFont's string,
#           default Noto Sans 10) and windowback.sh's header colours: its frame and client geometry from a KWin script (the title bar: client y - frame y) in
#           OUT/kwin.log ("REFGEO"), a screenshot OUT/shot.png
#   mutter  a libadwaita window (AdwToolbarView with an AdwHeaderBar) and a GTK window with an AdwHeaderBar as its title bar,
#           gtk-font-name FONT (default the desktop's): the header bars' allocated heights in OUT/adw.txt ("REFADW"), a
#           screenshot OUT/shot.png (a frame of Mutter's screen cast, SEAT: tests/smoke/mutterseat.py)
# Needs kwin_wayland, kcalc, spectacle; mutter, PipeWire, WirePlumber, python3 with GTK 4 and libadwaita.
O=$(mkdir -p $1 && readlink -f $1); C=$2; FONT=${3:-Noto Sans,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1}
if [ -z "$REF_IN" ]; then
  rm -rf $O/xdg $O/home; mkdir -p $O/xdg $O/home/.config; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus REF_IN=1
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS
  exec dbus-run-session -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2
if [ $C = kwin ]; then
  # the colours of windowback.sh's look (Breeze light's header)
  printf '[WM]\nactiveFont=%s\n\n[Colors:Header]\nBackgroundNormal=222,224,226\nForegroundNormal=35,38,41\n\n[Colors:Header][Inactive]\nBackgroundNormal=239,240,241\nForegroundNormal=112,125,138\n' "$FONT" > $XDG_CONFIG_HOME/kdeglobals
  XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES="kwin_scripting.debug=true;js.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlref --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
  for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlref ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlref
  XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 kcalc > $O/app.log 2>&1 & AP=$!; sleep 4
  cat > $O/geo.js <<'JS'
for (const w of workspace.windowList()) if (w.normalWindow) print("REFGEO " + w.resourceClass + " frame " + w.frameGeometry.x + " " + w.frameGeometry.y + " " + w.frameGeometry.width + " " + w.frameGeometry.height + " client " + w.clientGeometry.x + " " + w.clientGeometry.y + " " + w.clientGeometry.width + " " + w.clientGeometry.height);
JS
  dbus-send --session --print-reply --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript string:$O/geo.js string:refgeo > $O/load.txt 2>&1
  id=$(awk '/int32/ {print $2}' $O/load.txt)
  dbus-send --session --print-reply --dest=org.kde.KWin /Scripting/Script$id org.kde.kwin.Script.run >> $O/load.txt 2>&1
  sleep 1; spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1
  grep -o 'REFGEO.*' $O/kwin.log | head -3 > $O/geo.txt
  kill $AP; sleep 0.5; kill $KP; wait $KP 2>/dev/null; true
else
  GSETTINGS_BACKEND=memory mutter --headless --wayland --no-x11 --wayland-display ahlref --virtual-monitor 1600x1400@60 > $O/mutter.log 2>&1 & KP=$!
  for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlref ] && break; sleep 0.2; done; export WAYLAND_DISPLAY=ahlref
  cat > $O/adw.py <<'PY'
import sys, gi
gi.require_version('Gtk', '4.0'); gi.require_version('Adw', '1')
from gi.repository import Gtk, Adw, GLib
app = Adw.Application(application_id='io.github.jimbambuli.ahl.ref')
def act(a):
    import os
    if os.environ.get('REF_FONT'): Gtk.Settings.get_default().set_property('gtk-font-name', os.environ['REF_FONT'])
    w = Adw.ApplicationWindow(application=a, title='Hello', default_width=600, default_height=400)
    tv = Adw.ToolbarView(); hb = Adw.HeaderBar(); tv.add_top_bar(hb); tv.set_content(Gtk.Label(label='x')); w.set_content(tv); w.present()
    w2 = Gtk.Window(application=a, title='Hello2', default_width=600, default_height=400); hb2 = Adw.HeaderBar(); w2.set_titlebar(hb2); w2.present()
    def rep():
        s = Gtk.Settings.get_default()
        print('REFADW headerbar height', hb.get_height(), 'width', hb.get_width(), 'font', s.get_property('gtk-font-name'), 'titlebar-variant', hb2.get_height(), flush=True)
        GLib.timeout_add(6000, a.quit); return False
    GLib.timeout_add(2500, rep)
app.connect('activate', act); app.run(None)
PY
  REF_FONT="${3:-}" GTK_A11Y=none python3 -I $O/adw.py > $O/adw.txt 2>&1 & AP=$!; sleep 2
  # its screenshot: a frame of Mutter's screen cast (mutterseat.py of the tree, as windowback.sh)
  mkdir -p $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d
  printf 'wireplumber.profiles = {\n  main = {\n%s  }\n}\n' "$(for m in alsa alsa-midi bluez bluez-midi v4l2 libcamera; do echo "    monitor.$m = disabled"; done)" > $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/no-devices.conf
  pipewire > $O/pipewire.log 2>&1 & PWP=$!; for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  wireplumber > $O/wireplumber.log 2>&1 & WPP=$!
  { sleep 1; echo "shot $O/shot.png"; for i in $(seq 100); do grep -qs '^done shot' $O/seat.txt && break; sleep 0.1; done; } | AHL_SEAT_SCREEN=1 python3 -I ${SEAT:?} > $O/seat.txt 2>&1
  wait $AP; kill $WPP $PWP $KP; wait $KP 2>/dev/null
fi
