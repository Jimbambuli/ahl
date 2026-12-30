#!/bin/bash
# Smoke test "location": the location in the device world (GeoClue) on world.sh in a desktop session with AHL Settings (AHL_SETTINGS_APK), the machine's xdg-desktop-portal and a fake GeoClue (geocluefake.py), never the machine's system bus.
# AHL Settings' three modes (/data/misc/ahl_location/place, ahl.HostLocation: desktop, manual, gps) are set through `config location put` or written before a world starts; worlds 1-4 vary mode, portal and receiver.
# The logs (broker, HAL, helper) never name a place.
# usage: loc.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.loctest; HL=vendor.gnss-ahl.log; S=${AHL_SETTINGS_APK:-}
rm -rf $O/steps.txt $O/fake*.log $O/w[1-4]-* $O/portals
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing: the network provider is its" >> $O/summary.txt; ok=1; world_end; fi
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'LOC '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 15); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-15} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
none() { sleep ${3:-4}; if since | grep -qE "$2"; then echo "$1 came" >> $O/steps.txt; else echo "$1 ok" >> $O/steps.txt; fi; }   # NAME REGEX [S]: no such line
stepped() { grep -qx "$1 ok" $O/steps.txt; }
calls() { grep -c "^call $1" $FL; }
fstep() {   # NAME REGEX N [S]: N lines of the fake's log matching
  for i in $(seq $(( ${4:-15} * 10 ))); do [ $(grep -cE "$2" $FL) -ge $3 ] && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
c() { local n=$(grep -c '^done ' $FL); echo "$*" >&7; for i in $(seq 50); do [ $(grep -c '^done ' $FL) -gt $n ] && break; sleep 0.1; done; }   # a command, done
app() { sh activity start-activity -n $P/.Main "$@" >> $O/drive.txt 2>&1; }   # the running app's commands (a new intent)
put() { timeout 60 $T/own/bin/ahl sandbox am config location put "$@" >> $O/put.txt 2>&1; }   # KEY VALUE...: as AHL Settings' page
get() { timeout 60 $T/own/bin/ahl sandbox am config location get 2>&1; }
conf() { mkdir -p $WH/broker/misc/ahl_location; printf '%s\n' "$@" > $WH/broker/misc/ahl_location/place; }   # LINE...: the broker's file before a world
PL='lat 55.676 lon 12.5683 alt 540 acc 1000'   # the place set by hand (Copenhagen), as the page keeps it
place() { conf "lat 55.676" "lon 12.5683" "alt 540" "acc 1000" "$@"; }

portal_up() {   # the test's session bus with the machine's location portal and the fake GeoClue
  rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
  await 30 test -s $O/bus.txt
  export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
  rm -f $O/ctl; mkfifo $O/ctl; FL=$O/fake-$1.log
  python3 -I $B/geocluefake.py $O/sysbus-$1 session < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  for i in $(seq 100); do grep -q '^system ' $FL && break; sleep 0.1; done
  mkdir -p $O/portals
  printf '[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahltest\nInterfaces=org.freedesktop.impl.portal.Access\n' > $O/portals/ahltest.portal
  printf '[preferred]\ndefault=ahltest\n' > $O/portals/portals.conf
  DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $FL) XDG_DESKTOP_PORTAL_DIR=$O/portals /usr/libexec/xdg-desktop-portal -v > $O/portal-$1.log 2>&1 & XP=$!
  for i in $(seq 100); do gdbus call --session -d org.freedesktop.DBus -o /org/freedesktop/DBus -m org.freedesktop.DBus.NameHasOwner org.freedesktop.portal.Desktop 2>/dev/null | grep -q true && break; sleep 0.1; done
}
portal_down() {
  kill $XP 2>/dev/null; wait $XP 2>/dev/null
  exec 7>&-; for i in $(seq 50); do kill -0 $FP 2>/dev/null || break; sleep 0.1; done; kill $FP 2>/dev/null; wait $FP 2>/dev/null
  kill $WBD 2>/dev/null; wait $WBD 2>/dev/null
}
wstart() {   # NAME
  world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
  W0=$(applog $P | wc -l)   # the app's lines of the worlds before (one data directory: its log goes on)
  install_apks $B/loctest.apk
  sh package grant $P android.permission.ACCESS_FINE_LOCATION >> $O/drive.txt 2>&1
  mark; start $1-list $P/.Main --es mode list; step $1-list 'LOC done' 30; since > $O/$1-list.txt
  sh activity force-stop $P >> $O/drive.txt 2>&1
  get > $O/$1-get0.txt
}
wstop() {   # NAME
  helper_box ahl_location > $O/$1-box.txt
  app --es do stop; applog $P | tail -n +$((W0 + 1)) | grep -a 'LOC ' > $O/$1-app.txt; get > $O/$1-get.txt; cp $WH/broker/misc/ahl_location/place $O/$1-file.txt 2>/dev/null
  dumpsys location > $O/$1-dumpsys-location.txt 2>&1
  world_stop
  cp $WL/$HL $O/$1-hal.log 2>/dev/null; cp $O/logcat.txt $O/$1-logcat.txt; cp $O/broker.log $O/$1-broker.log; mv $O/log $O/$1-log
}
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for all worlds: the broker's file goes on

portal_up 1; wstart w1
mark; start w1-listen $P/.Main; step w1-listening 'LOC listening' 30; step w1-nogps 'LOC no gps provider' 5
fstep w1-geoclue-started '^call Start client' 1 30
c fix 55.6050 13.0038 30; step w1-desktop 'LOC location network 55.6050 13.0038 acc 30 alt - speed - bearing - age ok' 30
# the desktop helper ends (as if it crashed): the portal's session of its connection too, and there is a new one
pkill -KILL -s $BW -x ahl_desktop; fstep w1-helper-session '^call Start client' 2 40; sleep 1
c fix 55.7 13.1 30; step w1-helper-place 'LOC location network 55.7000 13.1000 acc 30' 30
sleep 1.5; c gpsfix 55.6052 13.0040 8 420; step w1-receiver-network 'LOC location network 55.6052 13.0040 acc 8 alt 420' 20
for i in $(seq 50); do grep -qx 'gnss 1' $WH/broker/misc/ahl_location/place 2>/dev/null && break; sleep 0.1; done
cp $WH/broker/misc/ahl_location/place $O/w1-gnss-file.txt 2>/dev/null
put latitude 55.676 longitude 12.5683 accuracy 1000 altitude 540; get > $O/w1-get-place.txt
s0=$(calls Stop); put mode manual; get > $O/w1-get-manual.txt
fstep w1-manual-session-ends '^call Stop client' $((s0 + 1)) 20
mark; step w1-manual-place 'LOC location network 55.6760 12.5683 acc 1000 alt - ' 20
c fix 45.0 6.0 50; none w1-manual-no-desktop 'LOC location network 45\.0000'
put mode gps; get > $O/w1-get-gps.txt
mark; step w1-gps-place 'LOC location network 55.6760 12.5683 acc 1000' 20; none w1-gps-no-gps 'LOC location gps' 2
wstop w1; portal_down

portal_up 2; wstart w2
mark; start w2-listen $P/.Main; step w2-listening 'LOC listening' 30
step w2-gps 'LOC location gps 55.6760 12.5683 acc 5 alt 540 ' 30
step w2-network 'LOC location network 55.6760 12.5683 acc 1000 ' 30
mark; c fix 44.0 5.0 30; sleep 1.5; c gpsfix 44.1 5.1 6 300; none w2-no-desktop 'LOC location (gps|network) 44\.' 4
step w2-still-gps 'LOC location gps 55.6760 12.5683' 5; step w2-still-network 'LOC location network 55.6760 12.5683' 5
put mode manual; sleep 3; mark; none w2-manual-no-gps 'LOC location gps' 4
step w2-manual-network 'LOC location network 55.6760 12.5683 acc 1000' 10
wstop w2; portal_down

place "gnss 1"; portal_up 3; wstart w3
mark; start w3-listen $P/.Main; step w3-listening 'LOC listening' 30
fstep w3-geoclue-started '^call Start client' 1 30
mark; c fix 43.0 4.0 30; step w3-wifi-network 'LOC location network 43.0000 4.0000 acc 30' 20; none w3-wifi-no-gps 'LOC location gps 43\.0000' 3
sleep 1.5; mark; c gpsfix 43.1 4.1 6 380; step w3-receiver-gps 'LOC location gps 43.1000 4.1000 acc 6 alt 380' 20
step w3-receiver-network 'LOC location network 43.1000 4.1000 acc 6' 20
put mode manual; sleep 3; mark; c gpsfix 43.2 4.2 6; none w3-manual-no-gps 'LOC location gps' 4
step w3-manual-network 'LOC location network 55.6760 12.5683 acc 1000' 10; none w3-manual-no-desktop 'LOC location network 43\.2' 1
# asked for every 20 s first, then every second: the portal's session is made anew, with that threshold (below 30 s: with a location that
# is fresh, as here, LocationProviderManager puts a longer request off until that is as old as the interval)
app --es do stop; put mode desktop; sleep 1; app --es do slow; fstep w3-slow '^set TimeThreshold 20$' 1 20
NT=$(grep -cE '^set TimeThreshold [01]$' $FL); app --es do listen; fstep w3-faster '^set TimeThreshold [01]$' $((NT + 1)) 20
wstop w3; portal_down

place "mode gps"; wstart w4   # the session bus of world 3 ended with it: no portal
mark; start w4-listen $P/.Main; step w4-listening 'LOC listening' 30
step w4-gps 'LOC location gps 55.6760 12.5683 acc 5 alt 540 ' 30; step w4-network 'LOC location network 55.6760 12.5683 acc 1000 ' 30
put mode desktop; sleep 3; mark; step w4-desktop-network 'LOC location network 55.6760 12.5683 acc 1000' 15; none w4-desktop-no-gps 'LOC location gps' 3
get > $O/w4-get-desktop.txt
put clear true; sleep 3; mark; none w4-cleared 'LOC location' 5
put mode manual > /dev/null; get > $O/w4-get-cleared.txt
wstop w4
rm -rf $WH

for w in 1 2 3 4; do chk "world $w: features location and network" "grep -q 'LOC feature location true gps .* network true' $O/w$w-list.txt"
  chk "world $w: providers network, fused, passive" "grep -q 'LOC providers .*network' $O/w$w-list.txt && grep -q 'LOC providers .*fused' $O/w$w-list.txt"; done
chk "world 2: the location helper's sandbox: no privilege, no network, of the desktop its bus alone, and the place set by hand, no file of the user's or the world's ($(cat $O/w2-box.txt))" \
  "grep -qE '^CapPrm=0+ CapBnd=0+ NoNewPrivs=1 Seccomp=2 net=lo, mounts ($O/bus \S*/broker/misc/ahl_location|\S*/broker/misc/ahl_location $O/bus) +strays usr *$' $O/w2-box.txt"
chk "world 1 (mode desktop, no receiver): no GPS feature, no GPS provider" "grep -q 'LOC feature location true gps false' $O/w1-list.txt && ! grep -q 'LOC providers .*gps' $O/w1-list.txt"
chk "world 2 (mode gps): the GPS feature and provider, AHL's GNSS" "grep -q 'LOC feature location true gps true' $O/w2-list.txt && grep -q 'LOC providers .*gps' $O/w2-list.txt && grep -q 'LOC model \"AHL: the place set by hand or the desktop.s receiver\" .* measurements false' $O/w2-list.txt"
chk "world 3 (mode desktop, the desktop's receiver noted): the GPS feature and provider" "grep -q 'LOC feature location true gps true' $O/w3-list.txt && grep -q 'LOC providers .*gps' $O/w3-list.txt"
chk "world 4 (no portal, mode gps): the GPS feature and provider" "grep -q 'LOC feature location true gps true' $O/w4-list.txt && grep -q 'LOC providers .*gps' $O/w4-list.txt"
for s in w1-listening w1-nogps w1-geoclue-started w1-desktop w1-helper-session w1-helper-place w1-receiver-network w1-manual-session-ends w1-manual-place w1-manual-no-desktop w1-gps-place w1-gps-no-gps \
         w2-listening w2-gps w2-network w2-no-desktop w2-still-gps w2-still-network w2-manual-no-gps w2-manual-network \
         w3-listening w3-geoclue-started w3-wifi-network w3-wifi-no-gps w3-receiver-gps w3-receiver-network w3-manual-no-gps w3-manual-network w3-manual-no-desktop w3-slow w3-faster \
         w4-listening w4-gps w4-network w4-desktop-network w4-desktop-no-gps w4-cleared; do chk "step $s" "stepped $s"; done
chk "world 1: a receiver's location noted (gnss 1), not before" "grep -qx 'gnss 1' $O/w1-gnss-file.txt && grep -q 'gnss=false' $O/w1-get0.txt"
chk "world 1: mode gps without a restart: no GPS yet (gps_world false), mode gps kept" "grep -q 'mode=gps' $O/w1-get-gps.txt && grep -q 'gps_world=false' $O/w1-get-gps.txt"
chk "world 2: mode gps from the start: gps_world true" "grep -q 'gps_world=true' $O/w2-get0.txt && grep -q 'mode=gps' $O/w2-get0.txt"
chk "with mode gps both providers report the same place (world 2, world 4)" "( for w in 2 4; do grep -a 'LOC location gps' $O/w\$w-app.txt | head -1 | grep -q '55.6760 12.5683' && grep -a 'LOC location network' $O/w\$w-app.txt | head -1 | grep -q '55.6760 12.5683' || exit 1; done )"
chk "world 2: the GPS provider never reported a location of GeoClue" "[ -s $O/w2-app.txt ] && ! grep -a 'LOC location gps' $O/w2-app.txt | grep -vq '55.6760 12.5683'"
chk "world 4: no portal: the desktop's location none (get desktop=none)" "grep -q 'desktop=none' $O/w4-get-desktop.txt"
chk "world 4: the place removed: mode desktop; mode manual without a place refused" "grep -q 'set=false' $O/w4-get-cleared.txt && grep -q 'mode=desktop' $O/w4-get-cleared.txt && grep -q 'without a place' $O/put.txt"
chk "world 3: the helper drops GeoClue's locations not of a receiver" "grep -aq 'ahl_location: a location of the desktop not of a satellite receiver' $O/w3-hal.log"
chk "the portal's sessions asked for exact accuracy; the client is xdg-desktop-portal's (no access dialog for a host program)" "grep -q '^set RequestedAccuracyLevel 8$' $O/fake-1.log && grep -q \"^set DesktopId 'xdg-desktop-portal'\" $O/fake-1.log && ! grep -q '^access ' $O/fake-[123].log"
chk "no process of the worlds crashed (no tombstone; without the GPS the GNSS HAL is not started, also not as a lazy service)" "! grep -aq ' F DEBUG ' $O/w[1-4]-logcat.txt"
chk "the logs never name a place" "[ -s $O/w2-hal.log ] && ! cat $O/w[1-4]-hal.log $O/w[1-4]-broker.log | grep -aE 'location|ahl_gnss' | grep -qE '47\\.37|8\\.54|46\\.94|7\\.44|43\\.[012]|44\\.[01]|45\\.0'"
world_end
