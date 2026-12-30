#!/bin/bash
# Smoke test "screen": Android's display follows the desktop session (ahl.DesktopIdle), on the device world without a desktop, session state from deskfake.py for two desktops: gnome (logind IdleHint/LockedHint) and kde (org.freedesktop.ScreenSaver + LockedHint).
# App screentest plays a video without FLAG_KEEP_SCREEN_ON: the display stays on while active past 60 s, idle/screen saver/lock/sleep put it to sleep, active wakes it; a keep-screen-on app inhibits the desktop's idle; settings upgrade (kde): a stored 60 s becomes the product's timeout once; a world started on an idle desktop.
# usage: screen.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt: both desktops')
if [ "$1" != --desktop ]; then
  T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); r=0; : > $O/summary.txt
  for d in gnome kde; do bash $0 --desktop $d $T $O/$d > $O/$d.txt 2>&1 || r=1; sed "s/^\(ok  \|FAIL\) /\1 $d: /" $O/$d/summary.txt >> $O/summary.txt; done
  cat $O/summary.txt; exit $r
fi
DESK=$2; shift 2
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.screentest
mkfifo $O/desk.ctl
python3 -I $B/deskfake.py $DESK $O/bus < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 7> $O/desk.ctl
for i in $(seq 50); do grep -q '^session ' $O/deskfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
world_start
install_apks $B/screentest.apk
M=$H/apps/$P/ce/files; mkdir -p $M   # the app's getFilesDir
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc=s=640x480:r=30:d=10" -c:v libx264 -pix_fmt yuv420p -an $M/loop.mp4
desk() { echo "$*" >&7; }
cnt() { applog $P | grep -cE "$1"; }
# untilc REGEX N S: N lines of the app's log match, within S seconds
untilc() { for i in $(seq $(( $3 * 10 ))); do [ $(cnt "$1") -ge $2 ] && return 0; sleep 0.1; done; return 1; }
wake() { dumpsys power | sed -n 's/^ *mWakefulness=//p' | head -1; }
OFF='SCREEN broadcast android.intent.action.SCREEN_OFF interactive false' ON='SCREEN broadcast android.intent.action.SCREEN_ON interactive true'
UP='SCREEN broadcast android.intent.action.USER_PRESENT interactive true'
# the boot's USER_PRESENT is sent (to who listens then) before the app is there: what the app gets is of a wake
await 60 grep -q 'desktop idle: boot completed: the user is present' $O/broker.log
start main $P/.Main
untilc 'SCREEN first frame' 1 60
chk "the app plays the video on its SurfaceView" "untilc 'SCREEN playing [0-9]+ s' 1 15"
if [ $DESK = gnome ]; then
  untilc 'SCREEN playing ([7-9][0-9]|[1-9][0-9]{2,}) s' 1 100
  chk "active session: the video plays over 70 s without input, the display on (no SCREEN_OFF, wakefulness Awake)" \
    "untilc 'SCREEN playing ([7-9][0-9]|[1-9][0-9]{2,}) s' 1 1 && [ \$(cnt 'SCREEN (surface destroyed|pause|broadcast)') = 0 ] && [ \"\$(wake)\" = Awake ]"
  away=(idle lock sleep)
else away=(saver lock sleep); fi
n=0
for a in "${away[@]}"; do
  n=$((n + 1)); desk $a true
  chk "$a: the display goes to sleep (SCREEN_OFF to the app, wakefulness Asleep)" "untilc '$OFF' $n 20 && [ \"\$(wake)\" = Asleep ]"
  desk $a false
  chk "$a over: the display wakes up (SCREEN_ON, wakefulness Awake), the video plays again" "untilc '$ON' $n 20 && [ \"\$(wake)\" = Awake ] && untilc 'SCREEN first frame' $((n + 1)) 30"
  chk "... the user is present (USER_PRESENT to the app, as AOSP's keyguard sends it with the lock screen None)" "untilc '$UP' $n 20"
done
dcnt() { grep -cE "$1" $O/deskfake.log; }
untildc() { for i in $(seq $(( $3 * 10 ))); do [ $(dcnt "$1") -ge $2 ] && return 0; sleep 0.1; done; return 1; }   # REGEX N S, in deskfake's log
chk "the machine's sleep under logind's delay inhibitor: it ends once the display sleeps, a new one after" \
  "[ \$(dcnt '^released sleep delay') = 1 ] && [ \$(dcnt '^call Inhibit sleep AHL .* delay') = 2 ]"
if [ $DESK = gnome ]; then
  n=$((n + 1)); desk lock true; untilc "$OFF" $n 20; desk sleep true; desk sleep false; sleep 3
  chk "after the machine's sleep with the session locked: the display stays asleep" "[ \"\$(wake)\" = Asleep ] && [ \$(cnt '$ON') = $((n - 1)) ]"
  desk lock false
  chk "... until the unlock" "untilc '$ON' $n 20 && [ \"\$(wake)\" = Awake ]"
  chk "... no USER_PRESENT while locked, one at the unlock" "untilc '$UP' $n 20 && [ \$(cnt '$UP') = $n ]"
  n=$((n + 1)); desk lock true; untilc "$OFF" $n 20; key WAKEUP; sleep 1
  chk "a wake key on the locked desktop: the display stays asleep" "[ \"\$(wake)\" = Asleep ] && [ \$(cnt '$ON') = $((n - 1)) ]"
  desk lock false; untilc "$UP" $n 20
  n=$((n + 1)); desk idle true; untilc "$OFF" $n 20; key WAKEUP
  chk "a wake key on the idle desktop, before it says that the user is back: the display wakes, the user is present" "untilc '$ON' $n 5 && untilc '$UP' $n 5 && [ \"\$(wake)\" = Awake ]"
  desk idle false; sleep 1
  # a PIN of the user's own (the desktop has no keyring here): Android asks for it once its display is awake
  sh lock_settings set-pin 1234 > $O/pin.txt 2>&1; n=$((n + 1)); U=$(cnt "$UP"); desk lock true; untilc "$OFF" $n 20; desk lock false
  await 30 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*BiometricPrompt'"; sleep 1; U1=$(cnt "$UP"); text 1234; key ENTER
  chk "a PIN of the user's own: the user is present once it is entered, not at the wake before" "[ $U1 = $U ] && untilc '$UP' $((U + 1)) 10 && sleep 1 && [ \$(cnt '$UP') = $((U + 1)) ]"
  sh lock_settings clear --old 1234 >> $O/pin.txt 2>&1
fi
chk "USER_PRESENT only at a wake: one per unlock or end of the screen saver, idle or sleep (the app had $(cnt "$UP"))" "[ \$(cnt '$UP') = $n ]"
chk "the boot: the user present once while the session is active (ahl.DesktopIdle, before the app ran)" "[ \$(grep -c 'desktop idle: boot completed: the user is present (USER_PRESENT, user 0)' $O/broker.log) = 1 ]"
src=logind; [ $DESK = kde ] && src='screen saver'
chk "the state came from the desktop's $src and logind's PrepareForSleep (ahl.DesktopIdle)" \
  "grep -q 'desktop idle: $src.*: display to sleep' $O/broker.log && grep -q 'desktop idle: machine sleep: .*sleep=true: display to sleep' $O/broker.log && grep -q 'system services: step desktopidle ok' $O/broker.log"

# the other direction: a keep-screen-on video app stops the desktop going idle
if [ $DESK = gnome ]; then INH='^call Inhibit portal 8 ' END='^call Close /org/freedesktop/portal/desktop/request/' how="xdg-desktop-portal's Inhibit"
else INH='^call Inhibit /org/freedesktop/ScreenSaver AHL ' END='^call UnInhibit ' how='org.freedesktop.ScreenSaver.Inhibit'; fi
sh activity force-stop $P; start keep $P/.Main --ez keep true
chk "a video app with FLAG_KEEP_SCREEN_ON: the desktop's idle inhibited ($how), only by it" \
  "untilc 'SCREEN keep screen on' 1 30 && untildc '$INH' 1 20 && [ \$(dcnt '$END') = 0 ] && [ \$(dcnt '^call Inhibit (portal|/org/freedesktop/ScreenSaver)') = 1 ]"
n=$((n + 1)); desk lock true
chk "... locked: Android's display asleep, the inhibitor ends" "untilc '$OFF' $n 20 && [ \"\$(wake)\" = Asleep ] && untildc '$END' 1 20"
desk lock false
chk "... unlocked: the display on, the desktop's idle inhibited again" "untilc '$ON' $n 20 && untildc '$INH' 2 20"
pkill -KILL -s $BW -x ahl_desktop; I=3
chk "the desktop helper ended (as if it crashed), its next one runs: the desktop's idle inhibited again" "untildc '$INH' 3 30"
if [ $DESK = gnome ]; then desk portal new; I=4
  chk "another xdg-desktop-portal: the desktop's idle inhibited there" "untildc '$INH' 4 30"; fi
sleep 2; sh activity force-stop $P
chk "the app closed: the inhibitor ends, and there was one at a time" "untildc '$END' 2 20 && [ \$(dcnt '$INH') = $I ]"
dumpsys power > $O/power.txt 2>&1

if [ $DESK = kde ]; then   # the product's settings upgrade (ahl.SettingsUpgrade)
  SV=$H/broker/system/users/0/ahl_settings_version
  tmo() { sh settings get system screen_off_timeout | tr -d '\r '; }
  # put VALUE: written as the shell; returns once SettingsProvider has written its file
  put() { touch $O/put.ref; sh settings put system screen_off_timeout $1
    for i in $(seq 100); do [ $H/broker/system/users/0/settings_system.xml -nt $O/put.ref ] && return 0; sleep 0.1; done; return 1; }
  chk "a new world: the product's screen-off timeout, its settings at the product's version 2" "[ \"\$(tmo)\" = 2147483647 ] && [ \"\$(cat $SV)\" = 2 ]"
  # as a world set up before: AOSP's default of 60 s stored, the download of the list of certificate logs off, no product steps
  CT="network_security CertificateTransparencyLogList__service_enabled"; sh device_config put $CT false; echo "ct $(sh device_config get $CT)" > $O/ct.txt
  chk "60 s stored as the shell (SettingsProvider wrote its file)" "put 60000"; cp $O/broker.log $O/broker-1.log; cp $L $O/logcat-1.txt; WKEEP=1 world_stop; rm -f $SV
  WH=$H world_start
  chk "a world set up before (60 s stored): the product's timeout once" \
    "[ \"\$(tmo)\" = 2147483647 ] && [ \"\$(cat $SV)\" = 2 ] && grep -q 'settings of user 0: screen_off_timeout 60000 -> 2147483647' $O/broker.log"
  echo "ct $(sh device_config get $CT)" >> $O/ct.txt; chk "... and the download of the list of certificate logs on ($(tr '\r\n' '  ' < $O/ct.txt))" "[ \"\$(tr -d '\r' < $O/ct.txt | tr '\n' ' ')\" = 'ct false ct null ' ]"
  chk "60 s chosen as the shell (SettingsProvider wrote its file)" "put 60000"; cp $O/broker.log $O/broker-2.log; cp $L $O/logcat-2.txt; WKEEP=1 world_stop
  WH=$H world_start
  chk "a value chosen after it (60 s) stays" "[ \"\$(tmo)\" = 60000 ] && ! grep -q 'settings of user 0 upgraded' $O/broker.log"
fi
# a world started while the desktop is idle: its display comes up and then sleeps, an app's start does not wait for a window that cannot come
if [ $DESK = gnome ]; then a=idle; else a=saver; fi
cp $O/broker.log $O/broker-active.log; WKEEP=1 world_stop; desk $a true; sleep 1; WH=$H world_start
t=$(date +%s%N); timeout 60 $T/own/bin/ahl ask $H/run/sock/ahl.sock start $P > $O/start-idle.txt 2>&1; r=$?; t=$((($(date +%s%N) - t) / 1000000))
chk "started while the desktop is idle: the display comes up at once ($(grep -m1 -oE 'the display is (not )?on after [0-9]+ ms' $O/broker.log)), then sleeps" \
  "[ \$(sed -n 's/.*the display is on after \([0-9]*\) ms.*/\1/p' $O/broker.log | head -1) -lt 10000 ] && [ \"\$(wake)\" = Asleep ] && grep -q 'desktop idle: the display is on: .*: display to sleep' $O/broker.log"
chk "... an app's start returns ($r, $t ms)" "[ $r = 0 ] && [ $t -lt 15000 ]"
# system processes' statistics go to statsd's socket: without it each tries again every 5 ms, for ever
writers() { for p in $(ps -eo pid=,ppid= | awk -v top=$BW '{up[$1] = $2} END {for (p in up) {q = p; while (q > 1 && q != top) q = up[q]; if (q == top) print p}}'); do for t in /proc/$p/task/*; do [ "$(cat $t/comm 2> /dev/null)" = socket_writer_q ] && sed -n 's/^voluntary_ctxt_switches:\t//p' $t/status; done; done | awk '{n += $1; c++} END {print n + 0, c + 0}'; }
sleep 10; w0=($(writers)); sleep 5; w1=($(writers))
chk "... the idle world's statistics writers sleep (${w1[1]} of them, $((w1[0] - w0[0])) wake-ups in 5 s)" "[ ${w1[1]} -gt 0 ] && [ $((w1[0] - w0[0])) -lt 100 ]"
chk "... no USER_PRESENT before the desktop is active" "! grep -q 'the user is present' $O/broker.log"
desk $a false
chk "... active again: the display wakes, the user is present" "for i in \$(seq 100); do grep -q 'the user is present' $O/broker.log && break; sleep 0.1; done; [ \"\$(wake)\" = Awake ] && grep -q 'the user is present' $O/broker.log"
world_stop
exec 7>&-; kill $DF 2>/dev/null; wait $DF 2>/dev/null
applog $P > $O/app.log
world_end
