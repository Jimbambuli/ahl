#!/bin/bash
# Smoke test "location": the desktop's location in the device world (AHL 8.3 §8: GeoClue), on the driver world.sh in a
# desktop session of the test's own. The desktop's location portal is the machine's xdg-desktop-portal (unchanged) on the
# test's session bus; its GeoClue is a fake one (geocluefake.py) on a bus of the test's own as the portal's system bus, never
# the machine's system bus; its access dialog the fake's backend (a host program is never asked).
#  - LocationManagerService (unchanged) has its GNSS provider on AHL's GNSS HAL (aosp/vendor/ahl/hal/gnss), which gets the
#    locations from the location helper (native/location.c) through the portal; AOSP's FusedLocation fuses them;
#  - the app loctest (public SDK) sees the features, the providers and the GNSS's model; its requests of the GNSS and the
#    fused provider start a portal session (GeoClue's client starts), every location of GeoClue reaches it with its accuracy,
#    altitude, speed and bearing as far as GeoClue has them, and as fresh; no satellites are reported;
#  - the requests removed: the session ends (GeoClue's client stops), no location after; Android's location switch off and
#    on: the same; no GeoClue: no location (the HAL's log says the desktop failed), GeoClue back: the next request has one;
#  - the HAL's and the helper's logs never name the place;
#  - a world without a location portal: no feature, no GNSS provider.
# usage: loc.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.loctest; HL=vendor.gnss-ahl.log
rm -rf $O/steps.txt $O/fake*.log $O/[ab]-*.txt $O/a-log $O/b-log $O/portals
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'LOC '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
none() { sleep ${3:-3}; if since | grep -qE "$2"; then echo "$1 came" >> $O/steps.txt; else echo "$1 ok" >> $O/steps.txt; fi; }   # NAME REGEX [S]: no such line
calls() { grep -c "^call $1" $FL; }
fstep() {   # NAME REGEX N [S]: N lines of the fake's log matching
  for i in $(seq $(( ${4:-10} * 10 ))); do [ $(grep -cE "$2" $FL) -ge $3 ] && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
c() { local n=$(grep -c '^done ' $FL); echo "$*" >&7; for i in $(seq 50); do [ $(grep -c '^done ' $FL) -gt $n ] && break; sleep 0.1; done; }   # a command, done
app() { sh activity start-activity -n $P/.Main "$@" >> $O/drive.txt 2>&1; }   # the running app's commands (a new intent)
stepped() { grep -qx "$1 ok" $O/steps.txt; }

# ---- world 1: the location portal of the test session, GeoClue there
# the test's session bus as world_bus makes it, without service activation (data/bus.conf): nothing but the portal and the fake
dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
for i in $(seq 50); do [ -s $O/bus.txt ] && break; sleep 0.1; done
export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
rm -f $O/ctl; mkfifo $O/ctl; FL=$O/fake.log
python3 -I $B/geocluefake.py $O/sysbus session < $O/ctl > $FL 2>&1 & FP=$!
exec 7> $O/ctl
for i in $(seq 100); do grep -q '^system ' $FL && break; sleep 0.1; done
mkdir -p $O/portals
printf '[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahltest\nInterfaces=org.freedesktop.impl.portal.Access\n' > $O/portals/ahltest.portal
printf '[preferred]\ndefault=ahltest\n' > $O/portals/portals.conf
DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $FL) XDG_DESKTOP_PORTAL_DIR=$O/portals /usr/libexec/xdg-desktop-portal -v > $O/portal.log 2>&1 & XP=$!
for i in $(seq 100); do gdbus call --session -d org.freedesktop.DBus -o /org/freedesktop/DBus -m org.freedesktop.DBus.NameHasOwner org.freedesktop.portal.Desktop 2>/dev/null | grep -q true && break; sleep 0.1; done
world_start
install_apks $B/loctest.apk
sh package grant $P android.permission.ACCESS_FINE_LOCATION >> $O/drive.txt 2>&1
mark; start list $P/.Main --es mode list; step list 'LOC done' 30; since > $O/a-list.txt
sh activity force-stop $P >> $O/drive.txt 2>&1
dumpsys location > $O/a-dumpsys-location.txt 2>&1
# requests of the GNSS and the fused provider: a portal session, GeoClue's client starts
mark; start listen $P/.Main; step listening 'LOC listening' 30; step gnss-started 'LOC gnss started'
fstep geoclue-started '^call Start client' 1 20
c fix 47.3769 8.5417 30; step gps-first 'LOC location gps 47.3769 8.5417 acc 30 alt - speed - bearing - age ok' 20
step fused-first 'LOC location fused 47.3769 8.5417 acc 30 .* age ok' 20
sleep 1.5; c fix 47.3770 8.5420 12 410 1.5 90;   # after the request's interval (1 s): AOSP drops what comes sooner
 step gps-full 'LOC location gps 47.3770 8.5420 acc 12 alt 410 speed 1.5 bearing 90 age ok' 20
none no-satellites 'LOC gnss satellites' 1
since > $O/a-listen.txt
# the requests removed: the session ends, GeoClue's client stops, no location after
s0=$(calls Stop); mark; app --es do stop; step stopped 'LOC stopped'
fstep geoclue-stopped '^call Stop client' $((s0 + 1)) 20
c fix 46.0 7.0 50; none silent-after-stop 'LOC location'
# Android's location switch off: the GNSS provider stops; on: it starts again
mark; app --es do listen; step relistened 'LOC listening'; c fix 46.1 7.1 40; step again 'LOC location gps 46.1000 7.1000 acc 40' 20
s0=$(calls Stop); sh location set-location-enabled false >> $O/drive.txt 2>&1
fstep switch-off-stops '^call Stop client' $((s0 + 1)) 20
mark; c fix 46.2 7.2 40; none switch-off-silent 'LOC location gps' 3
sh location set-location-enabled true >> $O/drive.txt 2>&1
c fix 46.3 7.3 40; step switch-on 'LOC location gps 46.3000 7.3000 acc 40' 20
mark; app --es do stop; step stopped2 'LOC stopped'
# no GeoClue: the portal's start fails, no location; GeoClue back: the next request has one
c drop; mark; app --es do listen; step listen-nogeoclue 'LOC listening'
for i in $(seq 100); do grep -q "ahl_location: start failed" $WL/$HL 2>/dev/null && break; sleep 0.1; done
grep -c "ahl_location: start failed" $WL/$HL > $O/a-failed.txt 2>&1
c fix 45.0 6.0 50; none silent-nogeoclue 'LOC location gps' 3
app --es do stop; sleep 1; c own; mark; app --es do listen; c fix 45.1 6.1 50; step back-geoclue 'LOC location gps 45.1000 6.1000 acc 50' 20
app --es do stop
sh location set-location-enabled true >> $O/drive.txt 2>&1
world_stop
cp $WL/$HL $O/a-hal.log 2>/dev/null; cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
kill $XP 2>/dev/null; wait $XP 2>/dev/null

# ---- world 2: no location portal (the test's session bus ended with world 1): no feature, no GNSS provider
world_start
install_apks $B/loctest.apk
mark; start list2 $P/.Main --es mode list; step list2 'LOC done' 30; since > $O/b-list.txt
world_stop
cp $O/logcat.txt $O/b-logcat.txt; mv $O/log $O/b-log
exec 7>&-; for i in $(seq 50); do kill -0 $FP 2>/dev/null || break; sleep 0.1; done; kill $FP 2>/dev/null; wait $FP 2>/dev/null

chk "world 1: features location and gps" "grep -q 'LOC feature location true gps true network false' $O/a-list.txt"
chk "world 1: providers gps, fused, passive (no network)" "grep -q 'LOC providers .*gps' $O/a-list.txt && grep -q 'LOC providers .*fused' $O/a-list.txt && ! grep -q 'LOC providers .*network' $O/a-list.txt"
chk "world 1: the GNSS is the desktop's location, no measurements" "grep -q 'LOC model \"AHL: the desktop.s location (GeoClue)\" .* measurements false navigation false antenna false' $O/a-list.txt"
for s in listening gnss-started geoclue-started gps-first fused-first gps-full no-satellites stopped geoclue-stopped silent-after-stop relistened again switch-off-stops switch-off-silent switch-on stopped2 listen-nogeoclue silent-nogeoclue back-geoclue list2; do
  chk "step $s" "stepped $s"
done
chk "the portal session asked for exact accuracy and the interval as GeoClue's threshold" "grep -q '^set RequestedAccuracyLevel 8$' $FL && grep -qE '^set TimeThreshold [01]$' $FL"
chk "the portal's client is xdg-desktop-portal's (no access dialog for a host program)" "grep -q \"^set DesktopId 'xdg-desktop-portal'\" $FL && ! grep -q '^access ' $FL"
chk "no GeoClue: the helper logs that the portal's start failed" "[ \$(cat $O/a-failed.txt) -ge 1 ]"
chk "the HAL's and the helper's logs never name the place" "[ -s $O/a-hal.log ] && grep -aq ' ahl_gnss: location (accuracy 30 m)' $O/a-logcat.txt && ! grep -aE 'ahl_gnss|ahl_location' $O/a-hal.log $O/a-logcat.txt | grep -qE '47\\.37|8\\.54|46\\.[0-3]|45\\.[01]'"
chk "world 2: no location portal, no feature" "grep -q 'LOC feature location false gps false network false' $O/b-list.txt"
chk "world 2: no GNSS provider" "grep -q 'LOC providers ' $O/b-list.txt && ! grep -q 'LOC providers .*gps' $O/b-list.txt"
world_end
