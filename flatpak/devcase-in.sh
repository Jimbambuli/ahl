# devcase-in.sh O HOME CASE: runs inside the Flatpak's main sandbox (devcase.sh): the device-ART broker as ahl starts it, then the steps of CASE through the shell (box.sh am); then every process ends
O=$1; export AHL_TREE=/app/ahl AHL_HOME=$2 AHL_LOGS=verbose; C=$3; B=/app/ahl/broker; A=$O/apk   # A: the test apps (devcase.sh)
case $C in splash*) ;; *) export AHL_SPLASH=0;; esac   # ahl's splash screen only in its case
case $C in starter|update*|setup*|dnd|location|splash) ;; *) export AHL_STARTER_APK=$A/ststarter.apk;; esac   # the starter app: its stand-in, as the smoke parts (cases starter, update, setup, dnd, location: the real one; location: its network provider)
case $C in starter|setupneg) [ -f $A/starter.apk ] && export AHL_STARTER_APK=$A/starter.apk;; esac   # another real one (FP_STARTER_APK)
# devall, crash: the world as the user starts it, ahl in the Flatpak with its default data directory (~/.var/app/ID/sandbox)
if [ "$C" = crash ]; then D=$2; unset AHL_HOME   # ahl's default; devcase.sh kills the broker
  bpid() { grep -oE 'broker pid [0-9]+' $D/log/broker.log | tail -1 | cut -d' ' -f3; }   # as it logs its pid (in its instance)
  timeout 120 ahl list > $O/list0.txt 2>&1; echo "list0 rc $?" > $O/crash.txt; P0=$(bpid); S0=$(stat -c %i $D/log/broker.log)
  touch $O/kill-want; for i in $(seq 100); do [ -e $O/kill-done ] && break; sleep 0.1; done
  timeout 120 ahl list > $O/list1.txt 2>&1; echo "list1 rc $?" >> $O/crash.txt
  echo "brokers ${P0:-0} $(bpid) $([ "$S0" != "$(stat -c %i $D/log/broker.log)" ] && echo different || echo same)" >> $O/crash.txt
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
if [ "$C" = sfend ]; then D=$2; unset AHL_HOME; L=$D/log/broker.log   # devcase.sh kills SurfaceFlinger; no command until the next world is there
  timeout 120 ahl list > $O/list0.txt 2>&1; echo "list0 rc $?" > $O/sfend.txt; S0=$(stat -c %i $L)
  touch $O/kill-want; for i in $(seq 100); do [ -e $O/kill-done ] && break; sleep 0.1; done
  for i in $(seq 600); do [ "$(stat -c %i $L 2> /dev/null)" != "$S0" ] && grep -q 'broker: serving /' $L && { echo "next world after $i" >> $O/sfend.txt; break; }; sleep 0.1; done
  timeout 120 ahl list > $O/list1.txt 2>&1; echo "list1 rc $?" >> $O/sfend.txt
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $L $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# splash: the starter as its desktop entry starts it while no world runs, then while it runs (devcase.sh watches the splash screens); quit: the world, then the desktop's «Quit»
if [ "$C" = splash ]; then D=$2; unset AHL_SPLASH AHL_HOME
  touch $O/start-want; for i in $(seq 1800); do [ -e $O/start-done ] && break; sleep 0.1; done
  sleep 1; echo phase2 > $O/phase; timeout 120 ahl --uri io.github.jimbambuli.ahl.settings > $O/start2.txt 2>&1; echo "rc $?" >> $O/start2.txt; sleep 1
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2; touch $O/splash-stop
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; cp /app/ahl/broker/system-services.txt $O/; exit 0
fi
if [ "$C" = tray ]; then D=$2; unset AHL_HOME AHL_SPLASH   # devtray.sh starts and ends the worlds; here only what needs a sandbox of theirs
  sed -n 's/^instance-id=//p' /.flatpak-info > $O/instance; touch $O/tray-want
  for i in $(seq 1800); do [ -e $O/close-want ] && break; [ -e $O/quit-done ] && break; sleep 0.1; done
  export AHL_HOME=$D AHL_B=$B; . $B/layout.sh; ahl_layout $D
  timeout 60 bash $B/box.sh am cmd cmd activity force-stop io.github.jimbambuli.ahl.settings > $O/close.txt 2>&1; touch $O/close-done
  for i in $(seq 1200); do [ -e $O/quit-done ] && break; sleep 0.1; done
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
if [ "$C" = quit ]; then D=$2; unset AHL_HOME
  t0=$(date +%s); timeout 120 ahl boot > $O/boot.txt 2>&1; echo "boot rc $? $(( $(date +%s)-t0 )) s" >> $O/boot.txt
  touch $O/quit-want; for i in $(seq 600); do [ -e $O/quit-done ] && break; sleep 0.1; done
  for i in $(seq 300); do flock -n $D/broker.lock true && break; sleep 0.1; done
  flock -n $D/broker.lock true && echo ended > $O/quit-end.txt || echo "still running" > $O/quit-end.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
if [ "$C" = devall ]; then D=$2; unset AHL_HOME   # ahl's default
  t0=$(date +%s); timeout 120 ahl boot > $O/boot.txt 2>&1; echo "boot rc $? $(( $(date +%s)-t0 )) s" >> $O/boot.txt
  timeout 60 ahl list > $O/list.txt 2>&1; echo "list rc $?" >> $O/list.txt
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# docfile: the world as the user starts it, app st installed; then the desktop entry's command in a second Flatpak instance opens a file of the desktop with it
if [ "$C" = docfile ]; then unset AHL_HOME; D=$2
  t0=$(date +%s); timeout 120 ahl boot > $O/boot.txt 2>&1; echo "boot rc $? $(( $(date +%s)-t0 )) s" >> $O/boot.txt
  timeout 120 ahl install $A/st.apk > $O/install-st.txt 2>&1
  touch $O/docfile-want; for i in $(seq 1200); do [ -e $O/docfile-done ] && break; sleep 0.1; done
  for i in $(seq 100); do grep -qs 'ST file other' $D/log/io.github.jimbambuli.ahl.st.log && break; sleep 0.1; done
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# open: app open installed (its entry offered to the portal); then the portal's command in a second instance opens a PDF and a text with it; then it is uninstalled
if [ "$C" = open ]; then unset AHL_HOME; D=$2; L=$D/log/io.github.jimbambuli.ahl.open.log
  t0=$(date +%s); timeout 120 ahl boot > $O/boot.txt 2>&1; echo "boot rc $? $(( $(date +%s)-t0 )) s" >> $O/boot.txt
  timeout 120 ahl install $A/open.apk > $O/install-open.txt 2>&1
  for i in $(seq 200); do grep -qs '^Install ' $O/launcher.log && break; sleep 0.1; done
  touch $O/open-want; for i in $(seq 2400); do [ -e $O/open-done ] && break; sleep 0.1; done
  for i in $(seq 100); do grep -qs 'OT edit written\|OT edit error' $L && break; sleep 0.1; done
  # a shortcut pinned by an app, its id and label of several lines (the stand-in of the starter confirms it), then started by its entry's argument
  P=io.github.jimbambuli.ahl.st; timeout 120 ahl install $A/st.apk > $O/install-st.txt 2>&1; ID=$'two "$HOME"\nExec=/usr/bin/false\nX-Rest=ü'; HEX=x$(printf %s "$ID" | od -An -v -tx1 | tr -d ' \n'); echo $HEX > $O/pin-hex
  timeout 60 ahl $P -- --es cmd pin --es id "$ID" > $O/pin.txt 2>&1
  for i in $(seq 200); do grep -qs "^Install .*shortcut\.$HEX" $O/launcher.log && break; sleep 0.1; done
  timeout 60 ahl shortcut $P $HEX > $O/shortcut.txt 2>&1; for i in $(seq 100); do grep -qs 'ST intent android.intent.action.VIEW data ahlst://pinned' $D/log/$P.log && break; sleep 0.1; done
  timeout 60 ahl uninstall io.github.jimbambuli.ahl.open > $O/uninstall.txt 2>&1
  for i in $(seq 100); do grep -qs '^Uninstall ' $O/launcher.log && break; sleep 0.1; done
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# jdwp: ahl --debug of a debuggable app (st_dbg) and of one that is not (st), JDWP handshake and VirtualMachine.Version through the socket it names
if [ "$C" = jdwp ]; then unset AHL_HOME; D=$2
  t0=$(date +%s); timeout 120 ahl boot > $O/boot.txt 2>&1; echo "boot rc $? $(( $(date +%s)-t0 )) s" >> $O/boot.txt
  timeout 120 ahl install $A/st.apk > $O/install-st.txt 2>&1; timeout 120 ahl install $A/st_dbg.apk >> $O/install-st.txt 2>&1
  timeout 60 ahl --debug io.github.jimbambuli.ahl.st > $O/nodebug.txt 2>&1; echo "rc $?" >> $O/nodebug.txt
  timeout 60 ahl --debug io.github.jimbambuli.ahl.stdbg > $O/debug.txt 2>&1; echo "rc $?" >> $O/debug.txt
  S=$(sed -n 's/^JDWP of io.github.jimbambuli.ahl.stdbg (it waits for a debugger): //p' $O/debug.txt)
  timeout 60 python3 -I -c 'import socket, struct, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(20); s.connect(sys.argv[1]); s.sendall(b"JDWP-Handshake")
h = b""
while len(h) < 14: h += s.recv(14 - len(h))
def get(k):
    b = b""
    while len(b) < k: b += s.recv(k - len(b))
    return b
def reply(i):   # packets of the VM (its events: flags 0) before the reply to command i
    while True:
        n, j, f, e = struct.unpack(">IIBH", get(11)); get(n - 11)
        if f == 0x80 and j == i: return f, e
s.sendall(struct.pack(">IIBBB", 11, 1, 0, 1, 1)); f, e = reply(1)
print("handshake", h.decode(), "version reply", 1, hex(f), e); s.sendall(struct.pack(">IIBBB", 11, 2, 0, 1, 9)); reply(2)
import time; time.sleep(5)' "$S" > $O/jdwp.txt 2>&1
  for i in $(seq 200); do grep -qs 'ST create' $D/log/io.github.jimbambuli.ahl.stdbg.log && break; sleep 0.1; done
  ls $D/run/sock/ > $O/sock.txt 2>&1
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# home: AHL_HOME outside the sandbox directory, one below it, and the sandbox directory itself through a link: the first two are refused at once, the third is ahl's own
if [ "$C" = home ]; then D=$2
  for h in out in; do x=$O/home-$h; [ $h = in ] && x=$D/home-in; mkdir -p $x
    AHL_HOME=$x timeout 60 ahl list > $O/home-$h.txt 2>&1; echo "rc $?" >> $O/home-$h.txt; echo "made $(ls -A $x | wc -l)" >> $O/home-$h.txt; done
  rmdir $D/home-in; ln -sfn $D $O/home-link
  AHL_HOME=$O/home-link timeout 120 ahl list > $O/home-link.txt 2>&1; echo "rc $?" >> $O/home-link.txt
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $D/log/broker.log $O/broker.log 2>/dev/null; cp -r $D/log $O/ 2>/dev/null; exit 0
fi
# setup, setupneg: the starter app's setups of Aurora Store and microG (tests/probes/setup/setupcheck.sh); ahl stop ends it
if [ "$C" = setup ] || [ "$C" = setupneg ]; then
  VD=$O/viewdump.py SDATA=$AHL_HOME/apps/io.github.jimbambuli.ahl.settings/ce BLOG=$AHL_HOME/log/broker.log GPKG=$(cat $O/gpkg) SETUP_AURORA_UI=$(cat $O/auroraui 2>/dev/null) GAPP=; [ -f $A/gapp.apk ] && GAPP=$A/gapp.apk
  cli() { timeout 120 ahl "$@"; }; sh() { cli shell cmd "$@"; }; dsys() { timeout 60 ahl shell dumpsys "$@"; }
  alog() { cat $AHL_HOME/log/$1.log $AHL_HOME/log/$1.*.log 2>/dev/null; }
  sshot() { echo $1 > $O/shot-name; mv $O/shot-name $O/shot-want; for i in $(seq 100); do [ -e $O/shot-want ] || break; sleep 0.1; done; }
  . $O/setupcheck.sh; cli > $O/cli-start.txt 2>&1
  if [ $C = setup ]; then setup_steps; else setup_neg_steps; fi
  timeout 60 ahl stop > $O/stop.txt 2>&1; echo "stop rc $?" >> $O/stop.txt; sleep 2
  cp $AHL_HOME/log/broker.log $O/broker.log 2>/dev/null; cp -r $AHL_HOME/log $O/ 2>/dev/null; exit 0
fi
world() {   # world [N]: the broker as ahl starts it, its log and the world's log (N: their suffix), until it serves
  local t0=$(date +%s%N)
  # as ahl's run_broker: the sound server Flatpak shares, which it names in PULSE_SERVER
  [ $C != pulse ] || { v=${PULSE_SERVER#unix:}; { [ -S "$v" ] && echo "socket yes $v" || echo "socket no $v"; echo "sound devices $(ls /dev/snd 2> /dev/null | wc -l)"; } > $O/pulse-in.txt; unset AHL_PIPEWIRE; export AHL_PULSE=$v; }
  bash $B/device-world.sh > $O/broker$1.log 2>&1 & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > $O/logcat$1.txt 2>&1 &
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker$1.log $w
  echo "world$1 serving after $(( ($(date +%s%N) - t0) / 1000000 )) ms, load $(cut -d' ' -f1 /proc/loadavg), niceness $(awk '{print $19}' /proc/$$/stat)" >> $O/world-times.txt
}
world_end() {   # the world's processes: the broker ends, device-world.sh ends the sandbox as with ahl
  # a world whose data the next start reads ends as ahl stop ends it: AOSP's shutdown writes what its services keep in memory (e.g. runtime permissions, written up to 2 s after a change)
  case $C in bt|gamepad|sensors|phone|fprint|nfc|deskkey|keep|entries|camdialog|update|update2)
    timeout 30 bash $B/box.sh am shutdown > $O/shutdown$WS.txt 2>&1; echo "shutdown rc $?" >> $O/shutdown$WS.txt
    for i in $(seq 250); do kill -0 $w 2> /dev/null || break; sleep 0.1; done;; esac
  kill $(cat /proc/$w/task/$w/children) 2> /dev/null
  for i in $(seq 100); do kill -0 $w 2> /dev/null || break; sleep 0.1; done
}
# keep2: second start of case keep (the world's end ends this shell); update2, update3: the starts of case update after the Flatpak's update
WS=; case $C in keep2|update2|entries2|gamepad2|sensors2|magnet2|phone2|fprint2|nfc2|deskkey2|bt2|camdialog2|idleend2|session2) WS=2;; update3) WS=3;; esac
case $C in magnet*) export SENSORFW_SOCKET_PATH=$O/sensord.sock;; esac   # the fake SensorFW's data socket (devcase.sh), not the machine's /run/sensord.sock
case $C in entries*) export AHL_DESKTOP_DATA=portal;; esac   # as ahl in a Flatpak: the DynamicLauncher portal (devcase.sh: a fake one)
{ [ "$C" = fds ] || [ "$C" = folders ]; } && export AHL_BOX_TRACE=1   # fds, folders: every portal call of box.sh in the roles' logs (devcase.sh counts them)
[ $C = idleend2 ] && ( . $B/layout.sh; ahl_layout $AHL_HOME; ls -A $AHL_RUN/sock $AHL_SHELL ) > $O/sockets.txt 2>&1   # what the world before left
world $WS
. $B/layout.sh; ahl_layout $AHL_HOME   # the shell finds the layout as ahl gives it
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
app() {   # app APK PACKAGE: installed through PackageManagerService, started through ActivityManagerService
  sh package install -S $(stat -c %s $1) < $1 >> $O/install.txt 2>&1
  sh activity start-activity -W -n $2/.Main >> $O/start.txt 2>&1
}
case $C in
  zyg)
    app $A/hello.apk io.github.jimbambuli.ahl.hello
    for i in $(seq 300); do grep -qs 'HELLO onResume' $O/logcat.txt && break; sleep 0.1; done
    sleep 2; timeout 60 bash $B/box.sh am cmd dumpsys SurfaceFlinger > $O/sf.txt 2>&1
    ls -la $AHL_HOME/run/sock/ > $O/sock.txt 2>&1; ls -la $AHL_HOME/run/sock/*.dev >> $O/sock.txt 2>&1
    for p in /proc/[0-9]*; do tr '\0' ' ' < $p/cmdline | grep -q '^zygote64' && grep -E '^(Uid|NSpid|CapEff)' $p/status > $O/zygote-status.txt; done;;
  events)   # the desktop's battery and time zone from evfake.py (devcase.sh) through the manifest's rights
    sh package install -S $(stat -c %s $A/evtest.apk) < $A/evtest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.evtest/.Main --ez io.github.jimbambuli.ahl.headless true > $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'EV alarm set' $O/logcat.txt && break; sleep 0.1; done
    # one change of the desktop after the other, the zone only once the app has the battery's level: both at once raced in ActivityManager, delivering TIMEZONE_CHANGED before UPDATE_TIME_ZONE so the app saw the old zone
    echo 'set /org/freedesktop/UPower/devices/DisplayDevice org.freedesktop.UPower.Device Percentage 15.0' > $O/ev.ctl
    for i in $(seq 300); do grep -qs 'EV registered android.intent.action.BATTERY_CHANGED level 15' $O/logcat.txt && break; sleep 0.1; done
    echo 'set /org/freedesktop/timedate1 org.freedesktop.timedate1 Timezone "Asia/Tokyo"' > $O/ev.ctl
    for i in $(seq 300); do grep -qs 'EV registered android.intent.action.TIMEZONE_CHANGED' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'EV ' $O/logcat.txt > $O/app.txt;;
  net)
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps net > $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'SYS net https' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'SYS ' $O/logcat.txt > $O/app.txt;;
  keep)   # systest's step keep: a media file in the app's own storage and in its directory of the shared storage; then
    # (keep2, the next start on the same data) the app finds and opens both (tests/smoke/keep.sh)
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps keep > $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'SYS done' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'SYS ' $O/logcat.txt > $O/app.txt;;
  gamepad)   # without /dev/input (devcase.sh: --nodevice=input): the devices the app lists
    [ -d /dev/input ] && ls /dev/input > $O/devinput.txt 2>&1 || echo "no /dev/input" > $O/devinput.txt
    app $A/gamepad.apk io.github.jimbambuli.ahl.gamepad
    for i in $(seq 300); do grep -qs 'PAD system vibrator' $O/logcat.txt && break; sleep 0.1; done; sleep 1
    grep -ah 'PAD ' $O/logcat.txt | sed 's/.*\(PAD .*\)/\1/' > $O/app.txt;;
  gamepad2)   # the next start, with the manifest's rights: /dev/input (the test pads' control OUTDIR/pad.ctl)
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $3 * 10 ))); do [ $(grep -acE "$1" $L) -ge $2 ] && return 0; sleep 0.1; done; return 1; }
    c() { echo "$*" > $O/pad.ctl; sleep 0.15; }
    sh activity start-activity -W -n io.github.jimbambuli.ahl.gamepad/.Main > $O/start2.txt 2>&1
    lwait 'PAD cancelled' 1 30; lwait "event hub source: the seat's keyboard focus on a window" 1 20
    c 0 key 304 1; c 0 key 304 0; c 0 abs 0 32767; c 0 abs 0 0; lwait 'PAD motion ACTION_MOVE dev [0-9]+ source 0x1000010 X=1.000' 1 10
    c add "ahl test gamepad late $(sed -n 's/.*"ahl test gamepad \(fp[0-9]*\)".*/\1/p' $L | head -1):1209:7a7d"; lwait 'PAD added id' 1 10
    c 2 key 304 1; c 2 key 304 0; lwait 'PAD key up KEYCODE_BUTTON_A' 2 10
    c del 2; lwait 'PAD removed id' 1 10
    grep -ah 'PAD ' $L | sed 's/.*\(PAD .*\)/\1/' > $O/app2.txt;;
  bt)   # without the right to talk to BlueZ (devcase.sh: --system-no-talk-name): what an app has of Bluetooth
    sh package install -g -S $(stat -c %s $A/bt.apk) < $A/bt.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url state >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -aqs 'BT done state' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'BT ' $O/logcat.txt | sed 's/.*\(BT .*\)/\1/' > $O/app.txt; timeout 60 bash $B/box.sh am cmd dumpsys bluetooth_manager > $O/manager.txt 2>&1;;
  bt2)   # the next start, with the manifest's rights
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    timeout 60 bash $B/box.sh am cmd dumpsys bluetooth_manager > $O/manager2.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url state > $O/start2.txt 2>&1; lwait 'BT done state' 40
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url scan,3000,scanstop >> $O/start2.txt 2>&1; lwait 'BT done scanstop' 30
    # pairing by BlueZ (the fake's agent); a GATT client on the world's own link (before the calls below, which pair and connect too)
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url recv,bond >> $O/start2.txt 2>&1; lwait 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 11 12' 30
    cp $AHL_HOME/broker/misc/ahl_bluetooth/bonds $O/bonds.txt 2> /dev/null
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url gatt >> $O/start2.txt 2>&1; lwait 'BT done gatt' 60
    # what BlueZ calls the world for (via the Flatpak's bus proxy): RFCOMM as client and server, an advertisement, a GATT service (fake's commands: OUTDIR/bt.ctl)
    c() { echo "$*" > $O/bt.ctl; sleep 0.4; }
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url spp >> $O/start2.txt 2>&1; lwait 'BT done spp' 30
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url adv,server,srv >> $O/start2.txt 2>&1; lwait 'BT srv listening' 30; lwait 'BT server added' 10; lwait 'BT adv started' 10
    c incoming 12345678-0000-4000-8000-000000000001 one; lwait 'BT srv .* one' 10; c incoming 12345678-0000-4000-8000-000000000001 two; lwait 'BT srv closed' 10
    c link /org/bluez/hci0/dev_C0_00_00_00_00_01 true; lwait 'BT server state C0:00:00:00:00:01 2' 10; c central read; c central notify; lwait 'BT server sent 0' 10
    c state; c link /org/bluez/hci0/dev_C0_00_00_00_00_01 false; sleep 0.5
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url advstop,serverclose >> $O/start2.txt 2>&1; lwait 'BT done serverclose' 20; sleep 0.5; c state
    # a headset the desktop connects (BlueZ's A2DP transport): an audio device of Android's, gone with it
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url audiowatch >> $O/start2.txt 2>&1; lwait 'BT audio watching' 20
    c link /org/bluez/hci0/dev_00_00_00_00_00_02 true; lwait 'BT devcb added .*\[8 sink' 20
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url audio >> $O/start2.txt 2>&1; lwait 'BT done audio$' 30
    c link /org/bluez/hci0/dev_00_00_00_00_00_02 false; lwait 'BT devcb removed .*\[8 sink' 20
    sh activity start-activity -W -n io.github.jimbambuli.ahl.bt/.Main --es url reach,perm --es paths "$O/sysbus:/run/dbus/system_bus_socket:/var/run/dbus/system_bus_socket" >> $O/start2.txt 2>&1; lwait 'BT done perm' 30
    grep -ah 'BT ' $L | sed 's/.*\(BT .*\)/\1/' > $O/app2.txt; sleep 1;;
  usb)   # usbtest: the devices the portal enumerates for the Flatpak; a request of the first: the desktop's dialog (devcase.sh: the fake's says no)
    K=io.github.jimbambuli.ahl.usbtest
    sh package install -S $(stat -c %s $A/usbtest.apk) < $A/usbtest.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n $K/.Main --es url list >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'USB done list' $O/logcat.txt && break; sleep 0.1; done
    d=$(grep -a 'USB device ' $O/logcat.txt | head -1 | sed 's/.*USB device \([0-9a-f]*:[0-9a-f]*\) .*/\1/'); echo "$d" > $O/usb-asked.txt
    [ -n "$d" ] && sh activity start-activity -n $K/.Main --es url request:$d,open:$d >> $O/start.txt 2>&1
    for i in $(seq 900); do grep -qs "USB done open:$d" $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'USB ' $O/logcat.txt | sed 's/.*\(USB .*\)/\1/' > $O/app.txt;;
  cast)   # casttest's screen capture: Android's dialog (its buttons where WindowManager's dump has them, pressed by the shell's
    # input: the desktop's side), then the session's ScreenCast portal (devcase.sh, portalimpl.py's magenta stream): yes in both; then no in the desktop's (OUTDIR/deny)
    K=io.github.jimbambuli.ahl.casttest; R='casttest *: '
    sh package install -S $(stat -c %s $A/casttest.apk) < $A/casttest.apk >> $O/install.txt 2>&1
    press() {   # N BUTTON: the dialog's button (id/button1 yes) by the shell's tap on the display
      local end=$(( $(date +%s) + 30 )) v=
      while [ $(date +%s) -lt $end ]; do sh window dump-visible-window-views > $O/views-$1.zip 2> /dev/null
        v=$(python3 -I $O/viewdump.py $O/views-$1.zip 2> /dev/null | tee $O/views-$1.txt | python3 -I $O/viewdump.py --pick id/$2) && break; sleep 0.3; done
      [ -n "$v" ] && sh input tap $v >> $O/input.txt 2>&1; }
    for n in 1 2; do [ $n = 2 ] && touch $O/deny
      sh activity force-stop $K > /dev/null 2>&1; sh activity start-activity -n $K/.Main >> $O/start.txt 2>&1
      press $n button1; for i in $(seq 600); do [ $(grep -acE "${R}done" $O/logcat.txt) -ge $n ] && break; sleep 0.1; done; sleep 2
    done
    rm -f $O/deny; grep -aE "${R}|AhlDesktop|screen cast" $O/logcat.txt $O/broker.log | sed 's/^[^:]*://' | cut -c1-240 > $O/app.txt;;
  location)   # loctest's requests (AHL Settings' network provider, mode desktop): the portal asks (devcase.sh: the fake's dialog says no), asked no more, the answer taken back, yes (OUTDIR/loc.ctl: the fake's commands)
    K=io.github.jimbambuli.ahl.loctest; c() { echo "$*" > $O/loc.ctl; sleep 0.3; }; : > $O/steps.txt
    sh package install -S $(stat -c %s $A/loctest.apk) < $A/loctest.apk >> $O/install.txt 2>&1
    sh package grant $K android.permission.ACCESS_FINE_LOCATION >> $O/install.txt 2>&1
    sh activity start-activity -W -n $K/.Main --es mode list >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'LOC done' $O/logcat.txt && break; sleep 0.1; done
    sh activity force-stop $K >> $O/start.txt 2>&1
    lstep() {   # NAME REGEX S: a new line of the app within S seconds, or none
      for i in $(seq $(( $3 * 10 ))); do tail -n +$((n0 + 1)) $O/logcat.txt | grep -aqE "$2" && { echo "$1 came" >> $O/steps.txt; return; }; sleep 0.1; done
      echo "$1 none" >> $O/steps.txt; }
    for r in 1 2; do   # the first use (the dialog: no), the next (the desktop keeps the no)
      n0=$(grep -c . $O/logcat.txt); sh activity start-activity -W -n $K/.Main --es do listen >> $O/start.txt 2>&1
      for i in $(seq 200); do [ $(grep -c '^access ' $O/geocluefake.log) -ge $r ] && break; sleep 0.1; done; sleep 1
      c fix 47.3769 8.5417 30; lstep listen$r 'LOC location network' 5
      sh activity start-activity -n $K/.Main --es do stop >> $O/start.txt 2>&1; sleep 1; done
    : > $O/reset-want; for i in $(seq 300); do [ -e $O/reset-done ] && break; sleep 0.1; done
    n0=$(grep -c . $O/logcat.txt); sh activity start-activity -n $K/.Main --es do listen >> $O/start.txt 2>&1
    for i in $(seq 200); do grep -q '^call Start client' $O/geocluefake.log && break; sleep 0.1; done; sleep 0.5
    c fix 47.3769 8.5417 30; lstep listen3 'LOC location network 47.3769' 20
    s0=$(grep -c '^call Stop client' $O/geocluefake.log); sh activity start-activity -n $K/.Main --es do stop >> $O/start.txt 2>&1
    for i in $(seq 200); do [ $(grep -c '^call Stop client' $O/geocluefake.log) -gt $s0 ] && { echo "stopped ok" >> $O/steps.txt; break; }; sleep 0.1; done
    # a place set by hand and AHL Settings' mode "place set by hand": the network provider reports it
    timeout 60 bash $B/box.sh am config location put latitude 46.948 longitude 7.4474 accuracy 1000 mode manual > $O/put.txt 2>&1
    n0=$(grep -c . $O/logcat.txt); sh activity start-activity -n $K/.Main --es do listen >> $O/start.txt 2>&1
    lstep listen4 'LOC location network 46.9480 7.4474 acc 1000' 20
    sh activity start-activity -n $K/.Main --es do stop >> $O/start.txt 2>&1; sleep 1
    grep -ah 'LOC ' $O/logcat.txt | sed 's/.*\(LOC .*\)/\1/' > $O/app.txt;;
  sensors)   # without the right to talk to the service (devcase.sh: --system-no-talk-name): the sensors the app lists
    sh package install -S $(stat -c %s $A/senstest.apk) < $A/senstest.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main --es mode list >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'SENS done' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'SENS ' $O/logcat.txt | sed 's/.*\(SENS .*\)/\1/' > $O/app.txt; cp $O/sensorfake.log $O/sensorfake-1.log;;
  phone)   # without the right to talk to ModemManager (devcase.sh: --system-no-talk-name): the app's telephony
    sh package install -S $(stat -c %s $A/dev.apk) < $A/dev.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.dev/.Main --es url telstate >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'DEV done telstate' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'DEV ' $O/logcat.txt | sed 's/.*\(DEV .*\)/\1/' > $O/app.txt; cp $O/mmfake.log $O/mmfake-1.log
    timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/processes.txt 2>&1; sh package list packages -U > $O/installed.txt 2>&1; sh package list packages -u -U > $O/all.txt 2>&1;;
  phone2)   # the next start, with the manifest's rights: the SIM's records and the network, then the app's telephony
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    P=io.github.jimbambuli.ahl.dev
    for p in READ_PHONE_STATE READ_PHONE_NUMBERS ACCESS_FINE_LOCATION; do sh package grant $P android.permission.$p >> $O/start2.txt 2>&1; done
    sh location set-location-enabled true >> $O/start2.txt 2>&1
    sh activity start-activity -W -n $P/.Main --es url telwatch > $O/start2.txt 2>&1; lwait 'DEV tel cb service 0 ' 90; lwait 'DEV tel subs changed' 60; sleep 2
    sh activity start-activity -W -f 0x18000000 -n $P/.Main --es url telstate >> $O/start2.txt 2>&1; lwait 'DEV done telstate' 30   # a task of its own (the watching one stays)
    # SMS (part sms): one sent, one received (OUTDIR/phone.ctl)
    for p in SEND_SMS RECEIVE_SMS; do sh package grant $P android.permission.$p >> $O/start2.txt 2>&1; done
    sh activity start-activity -W -f 0x18000000 -n $P/.Main --es url telsend >> $O/start2.txt 2>&1; lwait 'DEV tel answer one result' 60
    echo 'sms +41790000009 from the network' > $O/phone.ctl; lwait 'DEV tel received .* text from the network' 60
    grep -ah 'DEV ' $L | sed 's/.*\(DEV .*\)/\1/' > $O/app2.txt
    timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/processes2.txt 2>&1; sh package list packages -U > $O/installed2.txt 2>&1;;
  fprint)   # without the right to talk to fprintd (devcase.sh: --system-no-talk-name): what the app has of a fingerprint reader
    sh package install -S $(stat -c %s $A/dev.apk) < $A/dev.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.dev/.Main --es url biocaps,1000,bioweak >> $O/start.txt 2>&1   # BiometricPrompt after 1 s: the app on top
    for i in $(seq 300); do grep -qs 'DEV bio error ' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'DEV ' $O/logcat.txt | sed 's/.*\(DEV .*\)/\1/' > $O/app.txt; cp $O/fprintfake.log $O/fprintfake-1.log;;
  nfc)   # without the right to pcscd's socket (devcase.sh: --nosocket=pcsc)
    sh package install -S $(stat -c %s $A/dev.apk) < $A/dev.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.dev/.Main --es url nfcstate >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -aqs 'DEV done nfcstate' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'DEV ' $O/logcat.txt | sed 's/.*\(DEV .*\)/\1/' > $O/app.txt;;
  nfc2)   # the next start, with the manifest's rights: a tag in reader mode (the fake's control OUTDIR/nfc.ctl)
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    P=io.github.jimbambuli.ahl.dev
    for i in $(seq 200); do sh nfc status 2>/dev/null | grep -qw enabled && break; sleep 0.1; done
    sh activity start-activity -W -n $P/.Main --es url nfcstate,reach,nfcreaderall > $O/start2.txt 2>&1; lwait 'DEV done nfcreaderall' 30
    echo "tag ntag" > $O/nfc.ctl; lwait 'DEV nfc techs done' 20; echo "text" > $O/nfc.ctl; sleep 0.5
    sh activity force-stop $P >> $O/start2.txt 2>&1; sleep 3; echo alone > $O/nfc.ctl; sleep 1
    grep -ah 'DEV ' $L | sed 's/.*\(DEV .*\)/\1/' > $O/app2.txt;;
  deskkey)   # the lock as the desktop's key (devcase.sh: the fakes); BiometricPrompt's device credential: polkit's check, the fake agent's yes (OUTDIR/key.ctl)
    P=io.github.jimbambuli.ahl.dev; L=$O/logcat.txt
    for i in $(seq 300); do grep -aq 'desktop key: the screen lock of user 0' $O/broker.log && break; sleep 0.1; done
    sh package install -S $(stat -c %s $A/dev.apk) < $A/dev.apk >> $O/install.txt 2>&1
    n=$(grep -c '^polkit CheckAuthorization' $O/keyfake.log)
    sh activity start-activity -W -f 0x18000000 -n $P/.Main --es url keystate,keymake,keyprompt >> $O/start.txt 2>&1
    for i in $(seq 300); do [ $(grep -c '^polkit CheckAuthorization' $O/keyfake.log) -gt $n ] && break; sleep 0.1; done
    echo "pkreply yes" > $O/key.ctl
    for i in $(seq 300); do grep -aqE 'DEV key prompt (op|error)' $L && break; sleep 0.1; done
    timeout 60 bash $B/box.sh am config desktopkey - 2>&1 | grep -E '^(state|code)=' > $O/key1.txt
    grep -ah 'DEV ' $L | sed 's/.*\(DEV .*\)/\1/' > $O/app.txt;;
  deskkey2)   # the same data, another keyring's secret: the recovery code (key1.txt) in its window at the app's start
    P=io.github.jimbambuli.ahl.dev; CODE=$(sed -n 's/^code=//p' $O/key1.txt)
    timeout 200 bash $B/box.sh am cmd start $P -- --es url keystate > $O/start2.txt 2>&1 & SS=$!
    for i in $(seq 600); do timeout 30 bash $B/box.sh am cmd dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*DesktopKeyguardRecovery' && { echo "recovery ok" >> $O/steps2.txt; break; }; sleep 0.1; done
    sleep 1; sh input text "$CODE" >> $O/drive2.txt 2>&1; sh input keyevent ENTER >> $O/drive2.txt 2>&1
    wait $SS; echo "rc=$?" >> $O/start2.txt
    timeout 60 bash $B/box.sh am config desktopkey - 2>&1 | grep -E '^(state|code)=' > $O/key2.txt;;
  fprint2)   # the next start, with the manifest's rights: the desktop's fingers, then FingerprintManager: a match (the fake's control OUTDIR/fprint.ctl)
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    P=io.github.jimbambuli.ahl.dev
    for i in $(seq 300); do timeout 60 bash $B/box.sh am cmd dumpsys fingerprint 2>&1 | grep -q '"count":2' && break; sleep 0.1; done
    sh activity start-activity -W -n $P/.Main --es url biocaps > $O/start2.txt 2>&1; lwait 'DEV done biocaps' 30
    n=$(grep -c '^fprint VerifyStart' $O/fprintfake.log)
    sh activity start-activity -W -f 0x18000000 -n $P/.Main --es url 1000,biofp >> $O/start2.txt 2>&1   # a task of its own, which waits for the result; after 1 s: FingerprintService takes a request of the app on top only (Utils.isForeground), not from its activity before it resumed
    for i in $(seq 100); do [ $(grep -c '^fprint VerifyStart' $O/fprintfake.log) -gt $n ] && break; sleep 0.1; done
    echo "finger verify-match" > $O/fprint.ctl; lwait 'DEV bio fp succeeded' 10; sleep 0.5; echo state > $O/fprint.ctl; sleep 0.5
    # BiometricPrompt: its dialog, the sensor once it shows, a match
    n=$(grep -c '^fprint VerifyStart' $O/fprintfake.log)
    sh activity start-activity -W -f 0x18000000 -n $P/.Main --es url 1000,bioweak >> $O/start2.txt 2>&1
    for i in $(seq 150); do [ $(grep -c '^fprint VerifyStart' $O/fprintfake.log) -gt $n ] && break; sleep 0.1; done
    echo "finger verify-match" > $O/fprint.ctl; lwait 'DEV bio succeeded ' 10; sleep 0.5; echo state > $O/fprint.ctl; sleep 0.5
    grep -ah 'DEV ' $L | sed 's/.*\(DEV .*\)/\1/' > $O/app2.txt
    timeout 60 bash $B/box.sh am cmd dumpsys fingerprint > $O/dumpsys2.txt 2>&1;;
  magnet)   # without the right to talk to SensorFW (devcase.sh: --system-no-talk-name): the sensors the app lists
    sh package install -S $(stat -c %s $A/senstest.apk) < $A/senstest.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main --es mode list >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'SENS done' $O/logcat.txt && break; sleep 0.1; done
    grep -ah 'SENS ' $O/logcat.txt | sed 's/.*\(SENS .*\)/\1/' > $O/app.txt; cp $O/sensorfwfake.log $O/sensorfwfake-1.log;;
  magnet2)   # the next start, with the manifest's rights
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main --es mode list > $O/start2.txt 2>&1; lwait 'SENS done' 30
    sh activity force-stop io.github.jimbambuli.ahl.senstest >> $O/start2.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main --es mode mag >> $O/start2.txt 2>&1
    lwait 'SENS mag 2 ' 30; lwait 'SENS mag 14 ' 10
    grep -ah 'SENS ' $L | sed 's/.*\(SENS .*\)/\1/' > $O/app2.txt;;
  sensors2)   # the next start, with the manifest's rights (the fake service's control OUTDIR/sensors.ctl)
    L=$O/logcat2.txt; lwait() { for i in $(seq $(( $2 * 10 ))); do grep -aqE "$1" $L && return 0; sleep 0.1; done; return 1; }
    c() { echo "$*" > $O/sensors.ctl; sleep 0.3; }
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main --es mode list > $O/start2.txt 2>&1; lwait 'SENS done' 30
    sh activity force-stop io.github.jimbambuli.ahl.senstest >> $O/start2.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.senstest/.Main >> $O/start2.txt 2>&1
    lwait 'SENS event 5 120.0' 30; lwait 'SENS event 8 5.0' 10; lwait 'SENS event 27 0.0' 10
    c set LightLevel 300.5; lwait 'SENS event 5 300.5' 10; c set ProximityNear true; lwait 'SENS event 8 0.0' 10
    c set AccelerometerOrientation '"left-up"'; lwait 'SENS event 27 3.0' 10
    grep -ah 'SENS ' $L | sed 's/.*\(SENS .*\)/\1/' > $O/app2.txt;;
  idleend|idleend2)   # what the world was told (idleend), the world's end by itself with nothing to do (ahl.DeviceLife: a shutdown
    # as a device's); what the next start on the same data has of it (idleend2, tests/smoke/idleend.sh)
    P=io.github.jimbambuli.ahl.hello
    if [ $C = idleend ]; then
      sh package install -S $(stat -c %s $A/hello.apk) < $A/hello.apk > $O/install.txt 2>&1
      { sh package grant $P android.permission.CAMERA; sh appops set $P RUN_ANY_IN_BACKGROUND ignore; sh settings put global ahl_idleend 7
        sh appops note $P VIBRATE; } > $O/set.txt 2>&1
      timeout 60 bash $B/box.sh am config put io.github.jimbambuli.ahl.settings background 30 > /dev/null 2>&1   # the shortest time without an open app
      sh activity start-activity -W -n $P/.Main > $O/start.txt 2>&1
      for i in $(seq 300); do grep -qs 'HELLO onResume' $O/logcat.txt && break; sleep 0.1; done
      sh activity force-stop $P >> $O/set.txt 2>&1; fi   # its use (UsageStatsService)
    { timeout 60 bash $B/box.sh am cmd dumpsys package $P | grep -m1 'android.permission.CAMERA: granted='; sh appops get $P RUN_ANY_IN_BACKGROUND
      echo "setting $(sh settings get global ahl_idleend)"; sh appops get $P VIBRATE
      echo "usage $(timeout 60 bash $B/box.sh am cmd dumpsys usagestats | grep -c "package=$P ")"; } > $O/state$WS.txt 2>&1
    # the world's end by itself ends this shell too; idleend2 looks at what it left
    [ $C = idleend ] && for i in $(seq 1800); do kill -0 $w 2> /dev/null || break; sleep 0.1; done;;
  keep2)
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps keep > $O/start2.txt 2>&1
    for i in $(seq 600); do grep -qs 'SYS done' $O/logcat2.txt && break; sleep 0.1; done
    grep -h 'SYS ' $O/logcat2.txt > $O/app2.txt;;
  camera|camdialog|camdialog2)   # camtest (tests/smoke/cam.sh). camera: no camera listed, then the camera listed, a stream refused by the
    # portal, a stream allowed (devcase.sh: fake portal). camdialog: the desktop's own portal and dialog (denied, refused again, reset, allowed), camdialog2: the next start
    K=io.github.jimbambuli.ahl.camtest
    camrun() {   # camrun NAME [INTENT-ARGS]: the app started anew, its lines of this run in OUTDIR/app-NAME.txt when it is done, the portal's calls or dialogs so far
      local n=$1 b=$(grep -c . $O/logcat$WS.txt); shift
      sh activity force-stop $K >> $O/start.txt 2>&1; sh activity start-activity -W -n $K/.Main "$@" >> $O/start.txt 2>&1
      for i in $(seq 600); do tail -n +$((b + 1)) $O/logcat$WS.txt | grep -qs 'CAM done' && break; sleep 0.1; done
      tail -n +$((b + 1)) $O/logcat$WS.txt | grep 'CAM ' > $O/app-$n.txt; for f in camportal camdialog notifications; do [ -e $O/$f.log ] && cp $O/$f.log $O/$f-$n.log; done
    }
    if [ $C = camdialog2 ]; then camrun next
      # another app asks for a photo: AOSP's Camera2 (a system package's sandbox) takes it; its shutter, then "done", twice
      tap() { local v; for i in $(seq 100); do sh window dump-visible-window-views > $O/views.zip 2>/dev/null; v=$(python3 -I $O/viewdump.py $O/views.zip camera2 | python3 -I $O/viewdump.py --pick $1) && break; sleep 0.2; done; [ -n "$v" ] && sh input tap $v; }
      ( for n in 1 2; do for i in $(seq 200); do [ $(grep -c 'CAM asks for' $O/logcat$WS.txt) -ge $n ] && break; sleep 0.1; done; sleep 4; tap id/shutter_button; sleep 2; tap id/done_button; done ) > $O/taps.txt 2>&1 &
      camrun photo --es mode photo
    else
      sh package install -S $(stat -c %s $A/camtest.apk) < $A/camtest.apk > $O/install.txt 2>&1
      sh package grant $K android.permission.CAMERA > $O/grant.txt 2>&1   # the user's decision in the Android world
      if [ $C = camera ]; then camrun ph-list --es mode list
        : > $O/cam-want; for i in $(seq 150); do [ -e $O/cam-done ] && break; sleep 0.1; done; sleep 1   # the test camera (devcase.sh)
        camrun list --es mode list; camrun refused; camrun refused2; camrun allowed
        # the pids of cameraserver's clients (tests/smoke/campid.sh): camtest2, another uid
        sh package install -S $(stat -c %s $A/camtest2.apk) < $A/camtest2.apk >> $O/install.txt 2>&1; sh package grant ${K}2 android.permission.CAMERA >> $O/grant.txt 2>&1
        b=$(grep -c . $O/logcat$WS.txt); . $O/campid.sh; campid_steps $O; tail -n +$((b + 1)) $O/logcat$WS.txt | grep 'CAM ' | sed 's/.*\(CAM .*\)/\1/' > $O/campid-app.txt
      else camrun list --es mode list; camrun denied; camrun again
        : > $O/reset-want; for i in $(seq 100); do [ -e $O/reset-done ] && break; sleep 0.1; done
        camrun allowed; camrun on; fi
    fi;;
  audio|pulse)   # systest's step audio: an AudioTrack plays 1.5 s; the PipeWire graph while it plays (devcase.sh)
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps audio > $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'SYS audio track state' $O/logcat.txt && break; sleep 0.1; done; sleep 0.5; : > $O/audio-now
    for i in $(seq 300); do grep -qs 'SYS audio track wrote' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'SYS audio' $O/logcat.txt > $O/app.txt   # the PipeWire graph now (devcase.sh)
    # an alarm with the default sound; canonical paths of the partitions and the sizes of an app's files, which differ in a portal sub-sandbox
    for i in $(seq 300); do grep -qE 'Scanned internal .*, found [1-9]' $O/logcat.txt && break; sleep 0.1; done
    for a in audtest contract; do sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk >> $O/install.txt 2>&1; done
    sh activity start-activity -W -n io.github.jimbambuli.ahl.audtest/.Main --es cases alarm:none --ei seconds 2 >> $O/start.txt 2>&1
    for i in $(seq 200); do grep -q 'AUD done' $O/logcat.txt && break; sleep 0.1; done
    sh activity start-activity -W -n io.github.jimbambuli.ahl.contract/.Main >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -q 'CONTRACT details started' $O/logcat.txt && break; sleep 0.1; done;;
  clock)   # a timer an app asks for (devcase.sh); "NAME start end" of each step for the recording
    P=io.github.jimbambuli.ahl.clock; sh package install -S $(stat -c %s $A/clocktest.apk) < $A/clocktest.apk > $O/install.txt 2>&1; : > $O/mute-now; sleep 1
    step() { local e=$(date +%s%3N); echo "$1 $T $e" >> $O/times-note.txt; T=$e; }
    timer() { sed -n "s/^AddNotification \([^ ]*\) .*'body': 'Tea'.*/\1/p" $O/notify-portal.log | sed -n $1p; }   # 1: it runs, 2: it rings
    T=$(date +%s%3N); E=android.intent.extra.alarm
    for c in "SET_TIMER,$E.LENGTH=45,$E.MESSAGE=Tea,$E.SKIP_UI=true" finish; do sh activity start-activity -W -n $P/.Main --es do "$c" >> $O/start.txt 2>&1; sleep 1; done
    for i in $(seq 380); do sleep 0.1; done; step runs
    for i in $(seq 200); do [ -n "$(timer 2)" ] && break; sleep 0.1; done; sleep 4; step rings
    echo "$(timer 2) action0" > $O/pf.click.new; mv $O/pf.click.new $O/pf.click; sleep 2; T=$(date +%s%3N); sleep 2; step stopped;;
  midi)   # the MIDI devices of the desktop (devcase.sh)
    P=io.github.jimbambuli.ahl.music; sh package install -S $(stat -c %s $A/musictest.apk) < $A/musictest.apk > $O/install.txt 2>&1
    for c in list 'open,Test Keys;sleep,300;echo,200;exclusive,700' 'close;sleep,300;native,Test Keys'; do
      [ $c = list ] || : > $O/audio-now
      sh activity start-activity -W -n $P/.Main --es do "$c" >> $O/start.txt 2>&1
      for i in $(seq 400); do grep -qF "MUSIC done $c" $O/logcat.txt && break; sleep 0.1; done; done
    grep -h 'MUSIC ' $O/logcat.txt > $O/app.txt;;
  mpris)   # systest's step mediasession: the app's session as a player on the session bus (devcase.sh); the desktop's calls from here
    N=org.mpris.MediaPlayer2.io.github.Jimbambuli.AHL.io.github.jimbambuli.ahl.systest
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps mediasession > $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs 'SYS mediasession active' $O/logcat.txt && break; sleep 0.1; done
    names() { gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.ListNames; }
    for i in $(seq 100); do names | grep -q "'$N'" && break; sleep 0.1; done
    names > $O/names.txt 2>&1
    gdbus call --session --dest $N --object-path /org/mpris/MediaPlayer2 --method org.freedesktop.DBus.Properties.GetAll org.mpris.MediaPlayer2.Player > $O/player.txt 2>&1
    gdbus call --session --dest $N --object-path /org/mpris/MediaPlayer2 --method org.mpris.MediaPlayer2.Player.PlayPause > $O/calls.txt 2>&1
    for i in $(seq 100); do grep -qs 'SYS mediasession onPlay' $O/logcat.txt && break; sleep 0.1; done
    gdbus call --session --dest $N --object-path /org/mpris/MediaPlayer2 --method org.mpris.MediaPlayer2.Player.Stop >> $O/calls.txt 2>&1
    for i in $(seq 100); do grep -qs 'SYS mediasession released' $O/logcat.txt && break; sleep 0.1; done
    for i in $(seq 100); do names | grep -q "'$N'" || break; sleep 0.1; done
    names > $O/names-after.txt 2>&1
    grep -h 'SYS mediasession' $O/logcat.txt > $O/app.txt;;
  media)   # systest's steps codec (the first H.264 encoder and decoder through MediaCodec) , tenbit (a P010 picture on the screen) and clearkey (devcase.sh)
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps clearkey,codec,tenbit > $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'SYS tenbit' $O/logcat.txt && break; sleep 0.1; done; sleep 1
    grep -h 'SYS clearkey\|SYS codec\|SYS tenbit' $O/logcat.txt > $O/app.txt;;
  web)
    sh package list packages -f com.android.webview > $O/provider.txt 2>&1
    app $A/web.apk io.github.jimbambuli.ahl.web
    for i in $(seq 600); do grep -qs 'WEB pixels' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'WEB ' $O/logcat.txt > $O/web.txt
    ls /dev/socket/zygote_child > $O/zygote-child.txt 2>&1; grep -o '@com.android.internal.os.WebViewZygoteInit/[^ ]*' /proc/net/unix > $O/abstract.txt;;
  fds)   # the sandboxes of every kind on the standard session bus (16 descriptors per message): the shell's, the native
    # services', the system's packages' (WebView provider), an app's with an isolated process (WebView renderer), a shared user id's two packages (isoshare, isoshare2)
    app $A/web.apk io.github.jimbambuli.ahl.web
    for i in $(seq 600); do grep -qs 'WEB pixels' $O/logcat.txt && break; sleep 0.1; done
    for p in isoshare isoshare2; do sh package install -S $(stat -c %s $A/$p.apk) < $A/$p.apk >> $O/install.txt 2>&1; done
    for p in isoshare isoshare2; do sh activity start-activity -W -n io.github.jimbambuli.ahl.$p/io.github.jimbambuli.ahl.isotest.NsProbe --es step mark >> $O/start.txt 2>&1; done
    ns() { cat $AHL_LOG/io.github.jimbambuli.ahl.isoshare*.log 2> /dev/null | grep -a 'NSP ' | sed 's/.*NSP /NSP /'; }   # their lines (their logs)
    for i in $(seq 300); do [ $(ns | grep -c '^NSP done mark') -ge 2 ] && break; sleep 0.1; done
    { grep -h 'WEB ' $O/logcat.txt; ns; } > $O/app.txt
    # where the shared user id's packages have their data (in the root of their sandbox, ce, de, prof links there)
    for p in isoshare isoshare2; do for k in ce de prof; do f=$AHL_APPS/io.github.jimbambuli.ahl.$p/$k; r=$(readlink -f $f)
      echo "$p $k $([ -L $f ] && echo link || echo none) ${r#$AHL_APPS/} $([ -d $r ] && [ ! -L $r ] && echo dir || echo none)"; done; done > $O/shared-data.txt
    sh package list packages > /dev/null 2> $O/shell-trace.txt   # the shell's sandbox, its call traced (devcase.sh)
    # idmap2d's sandbox (/data/resource-cache): an overlay of hello installed
    for p in hello hellooverlay; do sh package install -S $(stat -c %s $A/$p.apk) < $A/$p.apk >> $O/install.txt 2>&1; done
    for i in $(seq 100); do grep -qs 'hals: started idmap2d' $O/broker.log && break; sleep 0.1; done; sleep 2
    # the longest socket path of this sandbox's network namespace in the data directory (/proc/net/unix) and by how much it exceeds the data directory's (devcase.sh)
    awk -v h=$AHL_HOME 'index($8, h "/") == 1 {print length($8), length($8) - length(h), $8}' /proc/net/unix | sort -n | tail -1 > $O/sockmax.txt;;
  session)   # the session ends as KDE ends it: its services stop, flatpak-portal among them (devcase.sh on portal-end-now)
    app $A/hello.apk io.github.jimbambuli.ahl.hello
    for i in $(seq 300); do grep -qs 'HELLO onResume' $O/logcat.txt && break; sleep 0.1; done
    . $O/persistlib.sh; dumpsys() { timeout 60 bash $B/box.sh am cmd dumpsys "$@"; }; change 1 > $O/change.txt 2>&1   # a moment before
    : > $O/portal-end-now; for i in $(seq 300); do sleep 0.1; done;;   # the world's end ends this shell too (device-world.sh: kill -1)
  session2)   # the next start on the same data
    . $O/persistlib.sh; dumpsys() { timeout 60 bash $B/box.sh am cmd dumpsys "$@"; }; state > $O/state2.txt 2> $O/state2.err;;
  win)   # hello's window on the test session's desktop (devcase.sh: KWin); the screenshot while it is shown
    # gamepad first, then hello (newest, top window); then gamepad's task is resized over hello's place: each window shows only its task's layers
    task() { grep -oE "hwc3-wayland: task [0-9]+: app $1 " $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :; }
    shown() { for i in $(seq 300); do t=$(task $1); [ -n "$t" ] && grep -qsE "hwc3-wayland: -> broker: shown $t\$" $O/logcat.txt && break; sleep 0.1; done; }
    app $A/gamepad.apk io.github.jimbambuli.ahl.gamepad; shown io.github.jimbambuli.ahl.gamepad
    # hello with the window bar back (the user's choice): the world's caption; gamepad has the default (system)
    sh package install -S $(stat -c %s $A/hello.apk) < $A/hello.apk >> $O/install.txt 2>&1
    timeout 60 bash $B/box.sh am cmd config put io.github.jimbambuli.ahl.hello bar back > $O/bar.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main >> $O/start.txt 2>&1; shown io.github.jimbambuli.ahl.hello
    t=$(task io.github.jimbambuli.ahl.gamepad)
    sh activity task resize $t 0 0 600 700 > $O/resize.txt 2>&1
    for i in $(seq 100); do grep -qsE "hwc3-wayland: task $t at 0,0 600x700" $O/logcat.txt && break; sleep 0.1; done
    sleep 2; : > $O/shot-now; for i in $(seq 150); do [ -e $O/shot-done ] && break; sleep 0.1; done
    grep -oE "/run/host/[^ ]+[.](ttf|otf|ttc)$" /proc/$(cat /proc/$w/task/$w/children | tr ' ' '\n' | while read c; do tr '\0' ' ' < /proc/$c/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo $c; done | head -1)/maps \
      | LC_ALL=C sort -u > $O/broker-fonts.txt   # the host's fonts the broker (it draws the bars) has mapped
    # hello crashes: its dialog is active, then the next app's window beside it (contract: also what /system's files give an app)
    foc() { timeout 60 bash $B/box.sh am cmd dumpsys window > $O/focus-$1.txt 2>&1; }
    sh settings put global show_first_crash_dialog 1 > /dev/null 2>&1
    sh activity broadcast -a io.github.jimbambuli.ahl.hello.CRASH -p io.github.jimbambuli.ahl.hello > $O/crash.txt 2>&1
    for i in $(seq 200); do grep -qE 'hwc3-wayland: task -[0-9]+: first frame' $O/logcat.txt && break; sleep 0.1; done; sleep 2; foc dialog
    app $A/contract.apk io.github.jimbambuli.ahl.contract
    for i in $(seq 300); do grep -qs 'CONTRACT details started' $O/logcat.txt && break; sleep 0.1; done; sleep 3; foc beside;;
  zygend)   # an app's zygote and portal sub-sandbox end with its last process, the next start starts them anew
    zc() { for p in /proc/[0-9]*; do tr '\0' ' ' < $p/cmdline 2> /dev/null | grep -q '^zygote64' && echo $p; done | wc -l; }   # zygotes
    app $A/hello.apk io.github.jimbambuli.ahl.hello; zc > $O/zc1.txt
    sh activity force-stop io.github.jimbambuli.ahl.hello
    for i in $(seq 300); do grep -qs 'ended: no process of its app left' $O/broker.log && break; sleep 0.1; done; sleep 2; zc > $O/zc2.txt
    sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main > $O/start2.txt 2>&1
    app $A/web.apk io.github.jimbambuli.ahl.web; for i in $(seq 600); do grep -qs 'WEB pixels' $O/logcat.txt && break; sleep 0.1; done
    sh activity force-stop io.github.jimbambuli.ahl.web
    for i in $(seq 300); do [ $(grep -c 'ended: no process of its app left' $O/broker.log) -ge 2 ] && break; sleep 0.1; done
    sh package install -S $(stat -c %s $A/hellooverlay.apk) < $A/hellooverlay.apk >> $O/install.txt 2>&1   # idmap2d makes its idmap
    sh overlay list io.github.jimbambuli.ahl.hello > $O/overlays.txt 2>&1
    # the overlay enabled: hello's next sandbox applies it
    n=$(grep -c 'ended: no process of its app left' $O/broker.log); sh activity force-stop io.github.jimbambuli.ahl.hello
    sh overlay enable io.github.jimbambuli.ahl.hello.overlay >> $O/overlays.txt 2>&1; sh overlay list io.github.jimbambuli.ahl.hello >> $O/overlays.txt 2>&1
    for i in $(seq 300); do [ $(grep -c 'ended: no process of its app left' $O/broker.log) -gt $n ] && break; sleep 0.1; done
    sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main > $O/start3.txt 2>&1
    for i in $(seq 300); do grep -qs 'HELLO resource overlaid=hello overlaid' $AHL_LOG/io.github.jimbambuli.ahl.hello.log && break; sleep 0.1; done
    sed -n 's/.*\(HELLO resource overlaid=.*\)/\1/p' $AHL_LOG/io.github.jimbambuli.ahl.hello*.log > $O/overlaid.txt;;
  download)   # systest's step download: the local server's file (devcase.sh) into Download/ through DownloadProvider
    sh package install -S $(stat -c %s $A/systest.apk) < $A/systest.apk > $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps download \
      --es io.github.jimbambuli.ahl.url http://127.0.0.1:$(cat $O/port)/file.txt > $O/start.txt 2>&1
    for i in $(seq 1200); do grep -qsE 'SYS download (content|FAILED|row)' $O/logcat.txt && break; sleep 0.1; done
    grep -h 'SYS ' $O/logcat.txt > $O/app.txt; cat $AHL_STORE/0/Download/ahl-download.txt > $O/dl-file.txt 2>&1;;
  folders)   # the desktop's Download, Documents, Pictures, Music and Videos (the case's own, devcase.sh: user-dirs.dirs of its home) as the world's
    for f in Download Documents Pictures Music Movies; do readlink $AHL_STORE/0/$f; done > $O/links.txt 2>&1
    for a in systest files files2; do sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk >> $O/install.txt 2>&1; done
    for r in IMAGES AUDIO; do sh package grant io.github.jimbambuli.ahl.files2 android.permission.READ_MEDIA_$r >> $O/install.txt 2>&1; done
    sh activity start-activity -W -n io.github.jimbambuli.ahl.systest/.Main --es io.github.jimbambuli.ahl.steps download \
      --es io.github.jimbambuli.ahl.url http://127.0.0.1:$(cat $O/port)/file.txt > $O/start.txt 2>&1
    for i in $(seq 1200); do grep -qsE 'SYS download (content|FAILED|row)' $O/logcat.txt && break; sleep 0.1; done
    for i in $(seq 300); do grep -qs "desktop folders: Documents is the desktop's" $O/broker.log && break; sleep 0.1; done
    cp $HOME/Docs/desk-before.png $HOME/Docs/desk-live.png   # while the world runs
    sh activity start-activity -W -n io.github.jimbambuli.ahl.files2/io.github.jimbambuli.ahl.files.Main --es url "seek:desk-before.png:60,st:list:/storage/emulated/0/Documents,st:open:/storage/emulated/0/Documents/desk-before.png,seek:desk-live.png:60,seek:desk-song.wav:60" >> $O/start.txt 2>&1
    for i in $(seq 1500); do grep -qs 'FILES seek desk-song.wav' $O/logcat.txt && break; sleep 0.1; done
    sh activity start-activity -W -n io.github.jimbambuli.ahl.files/.Main --es url "ex:sh:/storage/emulated/0/Download/ahl-script.txt,seek:desk-before.png:5,seek:ahl-download.txt:5,seek:desk-song.wav:5" >> $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'FILES seek desk-song.wav visible 0' $O/logcat.txt && break; sleep 0.1; done
    # another app's obb directory: not an app's, but one's that installs packages (its app op); never the other's data
    F=io.github.jimbambuli.ahl.files; D=/storage/emulated/0/Android
    for m in deny allow; do sh appops set ${F}2 REQUEST_INSTALL_PACKAGES $m >> $O/start.txt 2>&1
      sh activity start-activity -W -S -n ${F}2/$F.Main --es url "pa:write:$D/obb/$F/$m.obb,pa:write:$D/data/$F/$m.obb" >> $O/start.txt 2>&1
      for i in $(seq 300); do grep -qs "FILES pa write $D/data/$F/$m.obb" $O/logcat.txt && break; sleep 0.1; done; done
    sh activity start-activity -W -S -n $F/.Main --es url "pa:list:$D/obb/$F" >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs "FILES pa list $D/obb/$F" $O/logcat.txt && break; sleep 0.1; done
    # with MANAGE_EXTERNAL_STORAGE: the directories whose names tell the apps' own, moved, replaced or removed by nobody (tests/smoke/fuse.sh)
    sh appops set ${F}2 MANAGE_EXTERNAL_STORAGE allow >> $O/start.txt 2>&1; V=/storage/emulated/0
    sh activity start-activity -W -S -n ${F}2/$F.Main --es url "st:rename:$D/data:$V/Download/moved,st:rename:$V/Android/./media:$V/Download/moved,st:rename:$V/Download/../Android/obb:$V/Download/moved,st:mkdir:$V/Download/new,st:rename:$V/Download/new:$D/obb,st:rmdir:$D/data,st:rename:$D:$V/Moved,pa:rename:$D:$V/Moved,st:mkdir:$D/other,st:rename:$D/other:$V/Download/other,st:rmdir:$V/Download/other,st:rmdir:$V/Download/new" >> $O/start.txt 2>&1
    for i in $(seq 300); do grep -qs "FILES st rmdir $V/Download/new" $O/logcat.txt && break; sleep 0.1; done
    grep -h 'SYS \|FILES ' $O/logcat.txt > $O/app.txt; cat $HOME/Dl/ahl-download.txt > $O/dl-file.txt 2>&1; stat -c %u $HOME/Dl/ahl-download.txt > $O/dl-owner.txt 2>&1
    rm $HOME/Docs/desk-live.png;;   # the case's own file
  iso)   # isotest's isolated processes try every way to what is the app's (tests/smoke/iso.sh, its run with the kernel's Landlock)
    app $A/isotest.apk io.github.jimbambuli.ahl.isotest
    for i in $(seq 1200); do grep -qs 'System.err: ISO done' $AHL_LOG/io.github.jimbambuli.ahl.isotest*.log && break; sleep 0.1; done
    cat $AHL_LOG/io.github.jimbambuli.ahl.isotest*.log | sed -n 's/.*System.err: \(ISO .*\)/\1/p' > $O/kernel-iso.txt;;
  pidns) PIDNS_APKS=$A bash $O/pidns.sh in $O;;
  links) LINKS_APKS=$A bash $O/links.sh in $O;;
  datapath) DATAPATH_APKS=$A bash $O/datapath.sh in $O;;
  anr) ANR_APKS=$A bash $O/anr.sh in $O;;
  nativecrash) CRASH_APKS=$A bash $O/nativecrash.sh in $O;;
  nativecrasharm64) CRASH_ABI=arm64-v8a CRASH_APKS=$A bash $O/nativecrash.sh in $O;;
  lazyend) LAZYEND_APKS=$A bash $O/lazyend.sh in $O;;
  lmkd) LMKD_APKS=$A bash $O/lmkd.sh in $O;;
  rpcrace) bash $O/rpcrace.sh in $O;;
  arm64)   # arm64 code through the native bridge (tests/smoke/arm64.sh, iso.sh's run arm64)
    L=$O/logcat.txt; . $O/arm64check.sh; arm64_nb $A
    sh package install --abi arm64-v8a -S $(stat -c %s $A/hello.apk) < $A/hello.apk > $O/install-hello.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main > $O/start-hello.txt 2>&1
    lwait 'HELLO native ' 1 30; sh activity force-stop io.github.jimbambuli.ahl.hello > /dev/null 2>&1
    sh package install --abi arm64-v8a -S $(stat -c %s $A/isotest.apk) < $A/isotest.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.isotest/.Main >> $O/start.txt 2>&1
    for i in $(seq 1200); do grep -qs 'System.err: ISO done' $AHL_LOG/io.github.jimbambuli.ahl.isotest*.log && break; sleep 0.1; done
    cat $AHL_LOG/io.github.jimbambuli.ahl.isotest*.log | sed -n 's/.*System.err: \(ISO .*\)/\1/p' > $O/arm64-iso.txt;;
  nblibs)   # libraries of an app kept in its APK (tests/smoke/nblibs.sh): libdirx (x86_64), libdir's base, its arm64 split
    # added by a session that inherits it, then its version 2; each started (line LIBDIR), the code directories listed
    sess() { local n=$1 a t=0 sid x=(); shift; [ "$1" = -p ] && { x=(-p $2); shift 2; }
      for a; do t=$((t + $(stat -c %s $a))); done
      sid=$(sh package install-create "${x[@]}" -S $t 2>&1 | tee $O/install-$n.txt | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
      for a; do sh package install-write -S $(stat -c %s $a) $sid $(basename $a) - < $a; done >> $O/install-$n.txt 2>&1
      sh package install-commit $sid >> $O/install-$n.txt 2>&1; }
    run() { local k=$(cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -ac 'LIBDIR ')
      sh activity start-activity -W -n $2/io.github.jimbambuli.ahl.libdir.Main --ez io.github.jimbambuli.ahl.libdir.data true ${3:+--es io.github.jimbambuli.ahl.libdir.other $3} > $O/start-$1.txt 2>&1
      for i in $(seq 300); do [ $(cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -ac 'LIBDIR ') -gt $k ] && break; sleep 0.1; done
      cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -a 'LIBDIR ' | tail -1 | sed 's/.*LIBDIR //' > $O/$1.txt
      cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -a 'LIBLOAD ' | tail -1 | sed 's/.*LIBLOAD //' > $O/$1.load
      cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -a 'DATADIR ' | tail -1 | sed 's/.*DATADIR //' > $O/$1.data
      cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -a 'OTHER ' | tail -1 | sed 's/.*OTHER //' > $O/$1.other
      cat $AHL_LOG/$2.log $AHL_LOG/$2.*.log 2>/dev/null | grep -a 'Failed to open APK\|failed to add asset path' > $O/$1-apkfail.txt
      d=$(sh package path $2 | sed -n 's#^package:/data/app/\(.*\)/base.apk$#\1#p'); ls -lR $AHL_REG/$d/lib > $O/$1-lib.txt 2>&1; }
    P=io.github.jimbambuli.ahl.libdir
    sess x86 $A/libdirx.apk; run x86 io.github.jimbambuli.ahl.libdirx
    sess xe $A/libdirxe.apk; run xe io.github.jimbambuli.ahl.libdirxe io.github.jimbambuli.ahl.libdirx
    sess base $A/libdir_base.apk; sess split -p $P $A/libdir_arm64.apk; run v1 $P
    sess update $A/libdir2_base.apk $A/libdir2_arm64.apk; run v2 $P;;
  microg)   # microG installed by the user, signature spoofing for it alone, its self-check page (tests/smoke/microgcheck.sh)
    VD=$O/viewdump.py MG=$O/microg MG_NET=false; . $O/microgcheck.sh   # the starter's stand-in: no network location provider
    mglog() { cat $AHL_LOG/$P.log $AHL_LOG/$P.*.log 2>/dev/null; }
    mgshot() { : > $O/shot-now; for i in $(seq 150); do [ -e $O/shot-done ] && break; sleep 0.1; done; }
    microg_steps;;
  arm64win)   # windows of arm64 code on the test session's desktop: a native app's EGL window, hello's Vulkan on a SurfaceView
    L=$O/logcat.txt; . $O/arm64check.sh; NT=io.github.jimbambuli.ahl.nattest; P=io.github.jimbambuli.ahl.hello
    sh package install --abi arm64-v8a -S $(stat -c %s $A/nattest.apk) < $A/nattest.apk > $O/install-nattest.txt 2>&1
    sh activity start-activity -W -n $NT/android.app.NativeActivity > $O/start-nattest.txt 2>&1; lwait 'nattest *: NAT frames 120' 1 60
    sh input keyevent 29 >> $O/drive.txt 2>&1; lwait 'nattest *: NAT key up code 29' 1 10
    : > $O/shot-now; for i in $(seq 150); do [ -e $O/shot-done ] && break; sleep 0.1; done
    sh activity force-stop $NT >> $O/drive.txt 2>&1
    sh package install --abi arm64-v8a -S $(stat -c %s $A/hello.apk) < $A/hello.apk > $O/install-hello.txt 2>&1
    sh activity start-activity -W -n $P/.Main > $O/start-hello.txt 2>&1; lwait 'HELLO onResume' 1 30
    # the button "Vulkan": the fourth of hello's window (tests/smoke/world.sh tap)
    for i in $(seq 50); do sh window dump-visible-window-views > $O/views.zip 2>/dev/null
      v=$(python3 -I $O/viewdump.py $O/views.zip "$P/" | python3 -I $O/viewdump.py --pick "Button#4") && break; sleep 0.2; done
    echo "tap Button#4 at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1; lwait 'HELLO vulkan ' 1 60;;
  shell)   # a test's shell commands through its UiAutomation, another app's (tests/smoke/shell.sh)
    for a in shell shell2; do sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk >> $O/install.txt 2>&1; done
    timeout 120 bash $B/box.sh am cmd instrument -w --no-hidden-api-checks io.github.jimbambuli.ahl.shell/.Shell > $O/instrument.txt 2>&1
    sh activity start-activity -W -n io.github.jimbambuli.ahl.shell2/io.github.jimbambuli.ahl.shell.Main >> $O/start.txt 2>&1
    for i in $(seq 600); do grep -qs 'SHELLTEST app done' $O/logcat.txt && break; sleep 0.1; done
    sh settings get global ahl_shell_test > $O/set.txt;;   # the process view of two apps (tests/smoke/pidns.sh)
  dnd)   # SA5: the starter app's window on the test session's desktop (devcase.sh: KWin or Mutter); outside the Flatpak devdnd.sh
    # drags an APK onto it as a file manager does (OUTDIR/dnd-want: window shown; OUTDIR/dnd-done: drag ended)
    P=io.github.jimbambuli.ahl.settings
    task() { grep -oE "hwc3-wayland: task [0-9]+: app $1 " $O/logcat.txt | head -1 | awk '{print $3}' | tr -d :; }
    sh activity start-activity -W -n $P/.MainActivity > $O/start.txt 2>&1
    for i in $(seq 300); do t=$(task $P); [ -n "$t" ] && grep -qsE "hwc3-wayland: -> broker: shown $t\$" $O/logcat.txt && break; sleep 0.1; done
    sleep 3; : > $O/dnd-want; for i in $(seq 1200); do [ -e $O/dnd-done ] && break; sleep 0.1; done
    for i in $(seq 900); do grep -qs 'broker: installed io.github.jimbambuli.ahl.hello uid' $O/broker.log && break; sleep 0.1; done
    # then the app win's file (block #33aa77) out of its window onto the desktop's program (OUTDIR/dnd-want2, dnd-done2)
    W=io.github.jimbambuli.ahl.win
    sh package install -S $(stat -c %s $A/win.apk) < $A/win.apk >> $O/install.txt 2>&1
    sh activity start-activity -W -n $W/.Main >> $O/start.txt 2>&1
    for i in $(seq 300); do t=$(task $W); [ -n "$t" ] && grep -qsE "hwc3-wayland: -> broker: shown $t\$" $O/logcat.txt && break; sleep 0.1; done
    sleep 3; : > $O/dnd-want2; for i in $(seq 1200); do [ -e $O/dnd-done2 ] && break; sleep 0.1; done
    sleep 2; : > $O/dnd-end;;
  starter) sleep 10   # the system services' steps (broker.log), the roles (logcat)
    timeout 60 bash $B/box.sh am cmd dumpsys appwidget > $O/widgets.txt 2>&1
    # AHL's version in each place (build: VERSION)
    { echo "tree $(cat /app/ahl/data/version)"; echo "ahl $(ahl --version)"
      echo "metainfo $(grep -o '<release version="[^"]*"' /app/share/metainfo/io.github.Jimbambuli.AHL.metainfo.xml | cut -d'"' -f2)"
      echo "settings $(timeout 60 bash $B/box.sh am cmd dumpsys package io.github.jimbambuli.ahl.settings | grep -m1 -o 'versionName=.*' | cut -d= -f2)"; } > $O/versions.txt;;
  update|update2|update3)   # the starter app of the world's /product before the Flatpak's update, after it and at the next start
    P=io.github.jimbambuli.ahl.settings
    grep -E '^ro\.(product\.)?build\.(fingerprint|version\.incremental)=' $AHL_RUN/device/props.txt > $O/props$WS.txt   # what the property service serves
    timeout 60 bash $B/box.sh am cmd dumpsys package $P > $O/pkg$WS.txt 2>&1
    ls $AHL_SYS/system/package_cache > $O/cache$WS.txt 2>&1
    [ $C = update ] && echo kept > $AHL_APPS/$P/ce/update-marker   # a file of the app's own data
    cat $AHL_APPS/$P/ce/update-marker > $O/marker$WS.txt 2>&1
    # an app's and a shared user id's packages' data written before the update, their sandboxes started after it and at the next start; where it is then and what it holds. Each step again until the booting world takes it; the world before the update stays meanwhile (a first boot may take longer than the 30 s an idle world stays: ahl.DeviceLife)
    [ $C = update ] && timeout 60 bash $B/box.sh am cmd config put $P background 1 > $O/background.txt 2>&1
    ns() { cat $AHL_LOG/io.github.jimbambuli.ahl.iso*.log 2> /dev/null | grep -a "NSP done $1 " | wc -l; }
    k=$(ns fds); ns_step=fds; [ $C = update ] && ns_step=mark
    for p in isoapp isoshare isoshare2; do
      [ $C = update ] && for i in $(seq 120); do sh package install -S $(stat -c %s $A/$p.apk) < $A/$p.apk > $O/install-$p.txt 2>&1; grep -q '^Success' $O/install-$p.txt && break; sleep 1; done
      for i in $(seq 120); do sh activity start-activity -W -n io.github.jimbambuli.ahl.$p/io.github.jimbambuli.ahl.isotest.NsProbe --es step $ns_step > $O/start-$p$WS.txt 2>&1; grep -q '^Status: ok' $O/start-$p$WS.txt && break; sleep 1; done; done
    for i in $(seq 300); do [ $(ns $ns_step) -ge $([ $C = update ] && echo 3 || echo $((k + 3))) ] && break; sleep 0.1; done
    for p in isoapp isoshare isoshare2; do g=$AHL_APPS/io.github.jimbambuli.ahl.$p/ce; r=$(readlink -f $g)
      echo "$p $([ -L $g ] && echo link || echo dir) ${r#$AHL_APPS/} $(cat $g/files/ns-marker 2>&1)"; done > $O/moved$WS.txt
    g=$AHL_APPS/$P/ce; r=$(readlink -f $g); echo "settings $([ -L $g ] && echo link || echo dir) ${r#$AHL_APPS/} $(cat $g/update-marker 2>&1)" >> $O/moved$WS.txt
    [ $C = update ] && timeout 60 bash $B/box.sh am cmd config put $P background >> $O/background.txt 2>&1
    # the world runs until UserManagerService has written the user's state (its fingerprint, written 2 s after BOOT_COMPLETED); a world that ended before takes AOSP's update path again at its next start
    for i in $(seq 600); do grep -aq 'UserController: Posting BOOT_COMPLETED user #0' $O/logcat$WS.txt && break; sleep 0.1; done
    for i in $(seq 30); do f=$(timeout 60 bash $B/box.sh am cmd dumpsys user 2>/dev/null | sed -n 's/^ *Last logged in fingerprint: //p' | head -1)
      [ -n "$f" ] && [ "$f" != null ] && break; sleep 0.2; done
    for i in $(seq 100); do grep -aqF "${f:-none}" $AHL_SYS/system/users/0.xml 2>/dev/null && break; sleep 0.1; done
    echo "fingerprint $f written $(grep -acF "${f:-none}" $AHL_SYS/system/users/0.xml 2>/dev/null)" > $O/user$WS.txt;;
  notify)   # notifications through the session's Notification portal (devcase.sh: tests/smoke/portalfake.py; a click there: a
    # line in OUTDIR/pf.click): hello's two (its broadcast NOTIFY: no desktop to tap on)
    app $A/hello.apk io.github.jimbambuli.ahl.hello; sh package grant io.github.jimbambuli.ahl.hello android.permission.POST_NOTIFICATIONS >> $O/post.txt 2>&1
    sh activity broadcast -a io.github.jimbambuli.ahl.hello.NOTIFY >> $O/post.txt 2>&1
    click() { echo "$1 $2" > $O/pf.click.new; mv $O/pf.click.new $O/pf.click; }
    pid() { sed -n "s/^AddNotification \([^ ]*\) .*'$1'.*/\1/p" $O/notify-portal.log | head -1; }
    for i in $(seq 100); do [ -n "$(pid 'Hello note')" ] && [ -n "$(pid 'Hello action')" ] && break; sleep 0.1; done
    NI=$(pid 'Hello note'); NA=$(pid 'Hello action'); echo "$NI $NA" > $O/notify-id
    click nope default; for i in $(seq 50); do grep -qs 'notification nope: action' $O/broker.log && break; sleep 0.1; done
    click "$NA" action0; for i in $(seq 100); do grep -qs 'HELLO notification action ping' $O/logcat.txt $AHL_HOME/log/*.log && break; sleep 0.1; done
    click "$NI" default; for i in $(seq 100); do grep -qs "^RemoveNotification $NI " $O/notify-portal.log && break; sleep 0.1; done
    for i in $(seq 50); do grep -qs 'HELLO Hidden onCreate' $O/logcat.txt $AHL_HOME/log/*.log && break; sleep 0.1; done
    # sounds (tests/smoke/notesound.sh): "NAME start end" of each notification's
    N=io.github.jimbambuli.ahl.audtest; app $A/audtest.apk $N; sh package grant $N android.permission.POST_NOTIFICATIONS >> $O/post.txt 2>&1
    sh activity start-activity -W -n $N/.Main --ez notes true >> $O/start.txt 2>&1; sleep 1
    sh settings put system notification_cooldown_enabled 0 >> $O/post.txt 2>&1
    note() { local s=$(date +%s%3N); sh activity broadcast -a $N.NOTE -p $N --es note $2 >> $O/post.txt 2>&1; sleep 3; echo "$1 $s $(date +%s%3N)" >> $O/times-note.txt; }
    note own own; note silent silent; : > $O/mute-now; sleep 1; note muted again;;
  print)   # printtest's jobs on the session's Print portal (devcase.sh: tests/smoke/printfake.py)
    N=io.github.jimbambuli.ahl.print; sh package install -S $(stat -c %s $A/printtest.apk) < $A/printtest.apk >> $O/install.txt 2>&1
    for j in "a5 completed" "no cancelled"; do set -- $j
      sh activity start-activity -W -n $N/.Main --es go text --es title $1 >> $O/start.txt 2>&1
      for i in $(seq 300); do grep -qs "PR $1 state . $2" $AHL_HOME/log/$N.log && break; sleep 0.1; done; done;;
  calls)   # a messenger's call through the session's Notification portal (devcase.sh; tests/smoke/calls.sh)
    P=io.github.jimbambuli.ahl.call; sh package install -S $(stat -c %s $A/call.apk) < $A/call.apk > $O/install.txt 2>&1
    for p in POST_NOTIFICATIONS RECORD_AUDIO; do sh package grant $P android.permission.$p; done > $O/post.txt 2>&1
    c() { sh activity broadcast --include-stopped-packages -n $P/.Cmd --es do $1 >> $O/post.txt 2>&1; }
    seen() { for i in $(seq 150); do [ $(grep -acE "CALL $1" $O/logcat.txt) -ge ${2:-1} ] && return; sleep 0.1; done; }
    click() { echo "$(sed -n "s/^AddNotification \([^ ]*\) .*Anna.*/\1/p" $O/notify-portal.log | tail -1) $1" > $O/pf.click.new; mv $O/pf.click.new $O/pf.click; }
    now() { date +%s%3N; }
    s=$(now); c ring; seen ringing; seen 'window opened'; sleep 4; echo "ring $s $(now)" >> $O/times-calls.txt
    click action1; seen 'window answer'; sleep 1; s=$(now); seen 'microphone .*'; c state; sleep 3; echo "talk $s $(now)" >> $O/times-calls.txt
    click action0; seen ended; sleep 1; c state; seen 'state .*' 2;;
  entries)   # desktop entries through the session's DynamicLauncher portal (devcase.sh: tests/smoke/portalfake.py): hello and prov
    # (no launcher activity) installed; the portal hangs on Gamepad's PrepareInstall (15 s) while systest is installed; then it has no DynamicLauncher while web is installed
    for a in hello prov; do sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk >> $O/install.txt 2>&1; done
    for i in $(seq 100); do grep -qs '^Install ' $O/launcher.log && break; sleep 0.1; done; sleep 1
    touch $O/pf.menu-hang
    for a in gamepad systest; do sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk >> $O/install.txt 2>&1; done
    for i in $(seq 300); do grep -qs 'desktop portal answers again' $O/broker.log && break; sleep 0.1; done; rm -f $O/pf.menu-hang
    for i in $(seq 200); do grep -qs 'desktop entry of io.github.jimbambuli.ahl.systest' $O/broker.log && break; sleep 0.1; done
    touch $O/pf.menu-gone; sh package install -S $(stat -c %s $A/web.apk) < $A/web.apk >> $O/install.txt 2>&1
    for i in $(seq 200); do grep -qs 'desktop entry of io.github.jimbambuli.ahl.web not written' $O/broker.log && break; sleep 0.1; done; rm -f $O/pf.menu-gone
    grep '^PrepareInstall [^ ]' $O/launcher.log > $O/prepare1.txt;;
  entries2) sleep 8;;   # the next start (devcase.sh): what is offered then
  dex)
    for a in hello work; do p=io.github.jimbambuli.ahl.$a
      sh package install -S $(stat -c %s $A/$a.apk) < $A/$a.apk > $O/install-$a.txt 2>&1
      sh package art dump $p > $O/status-$a.txt 2>&1
      find $AHL_HOME -path '*/oat/x86_64/base.*' -printf '%p %s\n' > $O/oat-$a.txt 2>&1
      sh activity start-activity -W -n $p/.Main > $O/start-$a.txt 2>&1
      # its profile, saved now (ART: SIGUSR1), then ART Service's background dexopt job (as tests/smoke/dexopt.sh)
      sleep 2; for q in /proc/[0-9]*; do [ "$(tr '\0' '\n' < $q/cmdline 2>/dev/null | head -1)" = "$p" ] && kill -USR1 ${q#/proc/}; done
      for i in $(seq 100); do [ -s $AHL_APPS/$p/prof/primary.prof ] && break; sleep 0.1; done
      stat -c '%n %s' $AHL_APPS/$p/prof/* > $O/prof-$a.txt 2>&1
      sh activity force-stop $p > /dev/null 2>&1; done
    sh jobscheduler run -f android 27873780 > $O/bgjob.txt 2>&1
    for i in $(seq 900); do grep -aq 'ArtService: jobExecution took to complete' $O/logcat$WS.txt && break; sleep 0.1; done
    for a in hello work; do sh package art dump io.github.jimbambuli.ahl.$a > $O/status-bg-$a.txt 2>&1; done
    stat -c '%n %s' $AHL_SYS/misc/profiles/ref/io.github.jimbambuli.ahl.work/* > $O/ref-work.txt 2>&1;;
esac
grep -h 'HELLO on' $O/logcat$WS.txt > $O/hello$WS.txt
cp -r $AHL_HOME/log $O/ 2>/dev/null; ps -eo pid,args > $O/ps.txt 2>&1
world_end; kill -KILL -1
