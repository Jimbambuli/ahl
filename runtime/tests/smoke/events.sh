#!/bin/bash
# Smoke test "events": the desktop's state as a device's hardware and user, on the device world (world.sh) with fakes of the
# desktop's services on buses of the test's own, never the machine's (evfake.py: UPower, systemd-timedated, systemd-logind;
# nmfake.py: NetworkManager; portalfake.py: the Settings portal). io.github.jimbambuli.ahl.evtest (headless) logs what its
# receivers, jobs and alarms get ("EV ..."); everything is AOSP's, from its interfaces:
#   battery    the health HAL on UPower (ahl.HealthHal): BatteryService's sticky BATTERY_CHANGED, POWER_CONNECTED/
#              DISCONNECTED, BATTERY_LOW/OKAY (20 %, +5 %); POWER_CONNECTED not to a manifest receiver (targetSdk 36)
#   jobs       JobScheduler's constraints from the desktop's state: charging and battery not low (UPower), an unmetered
#              network (NetworkManager's Metered), storage not low, the device idle (the session locked: screen off, then
#              the idle maintenance trigger), any network; each job runs when its constraint becomes true
#   doze       DeviceIdleController's inputs: the screen off (session locked) on battery; doze itself is off as in AOSP's
#              default configuration (config_enableAutoPowerModes false), as on a device that does not enable it
#   alarms     exact with a wake-up clock (the named deviation of alarm_device.c: no CAP_WAKE_ALARM), inexact, an alarm
#              clock (NEXT_ALARM_CLOCK_CHANGED), exact with a listener
#   time zone  timedated's change: TIMEZONE_CHANGED with the new zone (TimeZoneDetectorService's manual zone, ahl.DesktopState),
#              which the app's default time zone is already; also to its manifest receiver
#   screen     SCREEN_OFF/ON from the session's lock and the machine's sleep (ahl.DesktopIdle); PowerManager.isInteractive
#   storage    DEVICE_STORAGE_LOW (sticky) and DEVICE_STORAGE_OK through `cmd devicestoragemonitor force-low|force-not-low`
#   config     CONFIGURATION_CHANGED with night mode when the desktop turns dark (Settings portal color-scheme)
#   tick       TIME_TICK within a minute
#   package    MY_PACKAGE_REPLACED to the updated package's manifest receiver
#   locale     the desktop's language changed since the world's last run: LOCALE_CHANGED to the manifest receiver
#   date       DATE_CHANGED's alarm at the next local midnight, moved to the new zone's when the time zone changes
#              (dumpsys alarm; its delivery is the alarms' path above)
# Not here: TIME_SET (the machine's clock: CAP_SYS_TIME; AlarmManagerService's timerfd TFD_TIMER_CANCEL_ON_SET is AOSP's),
# DATE_CHANGED's delivery at midnight, USER_PRESENT (SystemUI's keyguard, which the world has not).
# usage: events.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
WORLD_MAX_S=300 P=io.github.jimbambuli.ahl.evtest UP=/org/freedesktop/UPower DEV=/org/freedesktop/UPower/devices/DisplayDevice
mkfifo $O/ev.ctl
python3 -I $B/evfake.py $O/bus < $O/ev.ctl > $O/evfake.log 2>&1 & EF=$!
exec 7> $O/ev.ctl
for i in $(seq 50); do grep -q '^session ' $O/evfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/evfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/evfake.log)
AHL_FAKE_BUS=$DBUS_SYSTEM_BUS_ADDRESS python3 -I $B/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
echo wifi-metered > $O/nm.ctl   # a metered network only: the unmetered job waits
printf '%s\n' "org.freedesktop.appearance color-scheme u 2" > $O/look.ctl
AHL_FAKE_LOOK=$O/look.ctl python3 -I $B/portalfake.py $O/portal > $O/portal.log 2>&1 & PF=$!
c() { echo "$*" >&7; sleep 0.3; }
battery() { c set $UP org.freedesktop.UPower OnBattery $1; c set $DEV org.freedesktop.UPower.Device State "uint32 $2"; c set $DEV org.freedesktop.UPower.Device Percentage $3; }
ev() { waitfor "EV .*$1" ${2:-30}; }
battery true 2 15.0   # before the world: on battery, discharging, 15 %
export LANG=de_CH.UTF-8; world_start
install_apks $B/evtest.apk
start ev $P/.Main --ez io.github.jimbambuli.ahl.headless true
ev 'alarm set' 60
battery false 1 30.0; ev 'ACTION_POWER_CONNECTED'; ev 'job 2 batterynotlow started'
# charging as BatteryStatsService reports it (ACTION_CHARGING; at the latest from 90 % on the charger)
battery false 1 95.0; ev 'job 1 charging started' 30
battery true 2 15.0; ev 'BATTERY_LOW'
battery false 1 30.0; ev 'BATTERY_OKAY'
echo ethernet > $O/nm.ctl; ev 'job 3 unmetered started' 60
dumpsys alarm > $O/alarm1.txt 2>&1   # DATE_CHANGED at the next local midnight (AlarmManagerService's ClockReceiver)
c set /org/freedesktop/timedate1 org.freedesktop.timedate1 Timezone '"Asia/Tokyo"'; ev 'manifest android.intent.action.TIMEZONE_CHANGED'
sleep 1; dumpsys alarm > $O/alarm2.txt 2>&1   # ... moved to the new zone's midnight (setTimeZoneImpl: scheduleDateChangedEvent)
battery true 2 30.0; ev 'ACTION_POWER_DISCONNECTED.*' 10
c set /org/freedesktop/login1/session/_31 org.freedesktop.login1.Session LockedHint true; ev 'SCREEN_OFF'
sh deviceidle step light > $O/doze.txt 2>&1; dumpsys deviceidle > $O/deviceidle.txt 2>&1
sh activity idle-maintenance >> $O/cmd.txt 2>&1; ev 'job 5 idle started' 30
c set /org/freedesktop/login1/session/_31 org.freedesktop.login1.Session LockedHint false; ev 'SCREEN_ON'
battery false 1 30.0
c sleep true; sleep 1; c sleep false; sleep 1
sh devicestoragemonitor force-low -f >> $O/cmd.txt 2>&1; ev 'registered android.intent.action.DEVICE_STORAGE_LOW'
sh devicestoragemonitor force-not-low -f >> $O/cmd.txt 2>&1; ev 'DEVICE_STORAGE_OK'; sh devicestoragemonitor reset >> $O/cmd.txt 2>&1
printf '%s\n' "org.freedesktop.appearance color-scheme u 1" > $O/look.ctl; ev 'CONFIGURATION_CHANGED night true'
ev 'TIME_TICK' 70
install_apks $B/evtest.apk; ev 'manifest android.intent.action.MY_PACKAGE_REPLACED'
applog $P > $O/app.log
WKEEP=1 world_stop; cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt   # the second start writes them anew
export LANG=fr_CH.UTF-8; WH=$H world_start
ev 'manifest android.intent.action.LOCALE_CHANGED' 90
applog $P > $O/app2.log
world_stop; rm -rf $H
kill $PF $NM 2>/dev/null; exec 7>&-; wait $EF $PF $NM 2>/dev/null
a() { if grep -qE -- "$2" $O/app.log; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
before() { local x=$(grep -nE -- "EV .*$1" $O/app.log | head -1 | cut -d: -f1) y=$(grep -nE -- "EV .*$2" $O/app.log | head -1 | cut -d: -f1); [ -n "$x" ] && [ -n "$y" ] && [ $x -lt $y ]; }   # A B: first A before first B
na() { if grep -qE -- "$2" $O/app.log; then echo "FAIL $1   ($2)"; ok=1; else echo "ok   $1"; fi >> $O/summary.txt; }
chk "BatteryService on the health HAL of UPower (ahl.HealthHal), not AOSP's example HAL" "grep -q 'broker: health: battery present=true level=15 status=3 ac=false' $O/broker1.log && ! grep -q 'health-service.example' $O/broker1.log"
a "battery from UPower at registration (sticky): 15 %, discharging, unplugged, low" 'registered android.intent.action.BATTERY_CHANGED level 15 status 3 plugged 0 present true low true sticky'
a "charger plugged in" 'registered android.intent.action.ACTION_POWER_CONNECTED'
a "battery level and charging follow" 'registered android.intent.action.BATTERY_CHANGED level 30 status 2 plugged 1'
a "charger unplugged" 'registered android.intent.action.ACTION_POWER_DISCONNECTED'
a "battery low at 20 %" 'registered android.intent.action.BATTERY_LOW'
a "battery okay again at 25 %" 'registered android.intent.action.BATTERY_OKAY'
na "POWER_CONNECTED not to a manifest receiver (targetSdk 36)" 'manifest android.intent.action.ACTION_POWER_CONNECTED'
a "jobs scheduled" 'job 6 anynetwork scheduled true'
a "job charging runs when BatteryStatsService reports charging (UPower: on the charger, 95 %)" 'job 1 charging started'
a "job battery-not-low runs above the low level" 'job 2 batterynotlow started'
chk "... both only after the charger came (not while on battery at 15 %)" "before 'ACTION_POWER_CONNECTED' 'job 2 batterynotlow started' && before 'ACTION_POWER_CONNECTED' 'job 1 charging started'"
a "job any network runs on the metered Wi-Fi" 'job 6 anynetwork started network'
a "job unmetered runs when the ethernet (not metered) comes" 'job 3 unmetered started network'
chk "... not before it" "before 'BATTERY_OKAY' 'job 3 unmetered started'"
a "job storage-not-low runs" 'job 4 storagenotlow started'
a "job device-idle runs with the screen off (session locked) at the idle maintenance trigger" 'job 5 idle started'
chk "DeviceIdleController sees the screen off (session locked) on battery; doze off as AOSP's default (config_enableAutoPowerModes)" \
  "grep -q 'mScreenOn=false' $O/deviceidle.txt && grep -q 'mCharging=false' $O/deviceidle.txt && grep -q 'mLightEnabled=false  mDeepEnabled=false' $O/deviceidle.txt"
a "exact alarms allowed (USE_EXACT_ALARM)" 'alarm exact allowed true'
a "exact alarm with a wake-up clock fires (while the computer is awake)" 'alarm exact-wakeup fired'
chk "... the wake-up clocks' named deviation (no CAP_WAKE_ALARM)" "grep -q 'wake-up alarm clocks refused by the kernel' $O/broker1.log $O/logcat1.txt"
a "inexact alarm fires" 'alarm inexact fired'
a "alarm clock fires" 'alarm alarmclock fired'
a "... getNextAlarmClock is ours" 'alarm next alarm clock ours'
a "... NEXT_ALARM_CLOCK_CHANGED" 'registered android.app.action.NEXT_ALARM_CLOCK_CHANGED'
a "exact alarm with a listener fires" 'alarm listener fired'
# DATE_CHANGED: its alarm (type RTC, origWhen in the system's zone at the dump) at 00:00 of the zone before and after the change
mid() { grep -A1 'tag=\*alarm\*:android.intent.action.DATE_CHANGED' $1 | grep -c 'origWhen=[0-9-]* 00:00:00.000'; }
chk "DATE_CHANGED is due at the next local midnight, and at the new zone's after a change of the time zone (TIME_SET: the machine's clock, not testable without CAP_SYS_TIME)" \
  "[ \$(mid $O/alarm1.txt) -ge 1 ] && [ \$(mid $O/alarm2.txt) -ge 1 ]"
a "time zone changed (timedated), the default zone is the new one" 'registered android.intent.action.TIMEZONE_CHANGED extra Asia/Tokyo default Asia/Tokyo'
a "... also to the manifest receiver" 'manifest android.intent.action.TIMEZONE_CHANGED zone Asia/Tokyo'
a "session locked: screen off, not interactive" 'registered android.intent.action.SCREEN_OFF interactive false'
a "unlocked: screen on" 'registered android.intent.action.SCREEN_ON interactive true'
chk "asleep and awake: off and on again" "[ \$(grep -c 'registered android.intent.action.SCREEN_OFF' $O/app.log) -ge 2 ]"
a "storage low (sticky to later receivers too)" 'registered android.intent.action.DEVICE_STORAGE_LOW'
a "... and to the manifest receiver" 'manifest android.intent.action.DEVICE_STORAGE_LOW'
a "storage ok" 'registered android.intent.action.DEVICE_STORAGE_OK'
a "configuration changed (dark, Settings portal)" 'registered android.intent.action.CONFIGURATION_CHANGED night true'
a "TIME_TICK" 'registered android.intent.action.TIME_TICK'
a "MY_PACKAGE_REPLACED after an update" 'manifest android.intent.action.MY_PACKAGE_REPLACED'
chk "LOCALE_CHANGED when the desktop's language changed since the last run" "grep -qE 'manifest android.intent.action.LOCALE_CHANGED .* locale fr-CH' $O/app2.log && grep -qE 'desktop state: language de-CH(-[a-z0-9]+)* -> fr-CH' $O/broker.log"
world_end
