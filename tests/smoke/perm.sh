#!/bin/bash
# Smoke test "perm": runtime permissions as on a device, on the device world in a test desktop session.
# App permtest asks CAMERA, RECORD_AUDIO, POST_NOTIFICATIONS: PermissionController's dialog is answered by resource id; decisions survive a world restart; a task resize relaunches the activity; permission groups of an app's page (Files group absent for an Android 16 app); st_groups installed/queried/removed 100 times must always list all 13 groups, at the latest when asked once more: PermissionController's AppPermGroupUiInfoLiveData reads its sources before it asks whether they are initialized, so that rarely one group is missing in an answer, on every device.
# usage: perm.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.permtest; PC=com.android.permissioncontroller
DECIDED='CAMERA=GRANTED RECORD_AUDIO=DENIED POST_NOTIFICATIONS=GRANTED'
world_start
install_apks $B/permtest.apk
start main $P/.Main
waitfor 'PT check' 30; sleep 1
tap Button#1 "$P/"; waitfor 'PT request' 10   # Ask permissions
for b in allow_foreground_only deny allow; do tap id/permission_${b}_button $PC; sleep 2; done
waitfor "PT result 7 $DECIDED" 10
waitfor 'PT api done failures' 60
TK=$(dumpsys activity activities | grep -oE "#[0-9]+ type=standard A=[0-9]+:$P" | head -1 | cut -d' ' -f1 | tr -d '#')
[ -n "$TK" ] && sh activity task resize $TK 100 100 800 600 > $O/resize.txt 2>&1; waitfor 'PT Main destroy \(changing configurations\)' 10
dumpsys package $P > $O/package.txt 2>&1
cp $L $O/logcat-1.txt; WKEEP=1 world_stop
# a restart: the same data
WH=$H WORLD_MAX_S=420 world_start   # the steps below take up to a few minutes on a busy machine
start again $P/.Main; await 30 grep -aq 'PT check' $L
grep -a 'PT ' $L > $O/app-again.log   # (each world has its own logcat)
PF=io.github.jimbambuli.ahl.stfiles; FILES='Files|Dateien'; AUDIO='Music and audio|Musik und Audio'; CAMERA='Camera|Kamera'
groups() { timeout 60 $T/own/bin/ahl sandbox am cmd instrument -w --no-hidden-api-checks -e package $1 $P/.Groups 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p'; }
sh package install -S $(stat -c %s $B/st_files.apk) < $B/st_files.apk >> $O/install-files.txt 2>&1
sh package install -S $(stat -c %s $B/st_files28.apk) < $B/st_files28.apk >> $O/install-files.txt 2>&1
# an answer rarely lacks a group (above): then asked for once more, the last answer counts
whole() { awk -F', ' -v n=$2 '/groups=\[.+\]$/ && NF == n {f = 1} END {exit !f}' <<< "$1"; }; : > $O/perms-again.txt   # ANSWER NUMBER: it has so many groups
ask() {   # PACKAGE NUMBER NAME: its groups to groups-NAME.txt
  groups $1 > $O/groups-$3.txt; whole "$(grep '^groups=' $O/groups-$3.txt)" $2 && return
  cp $O/groups-$3.txt $O/groups-$3-first.txt; groups $1 > $O/groups-$3.txt; { echo "$3: $(grep '^groups=' $O/groups-$3-first.txt)"; echo "$3 then: $(grep '^groups=' $O/groups-$3.txt)"; } >> $O/perms-again.txt
}
ask $PF 2 36; ask ${PF}28 5 28
sh package grant $PF android.permission.READ_MEDIA_AUDIO; sh package grant $PF android.permission.WRITE_EXTERNAL_STORAGE
ask $PF 2 36g; dumpsys package $PF > $O/package-files.txt 2>&1
sh package uninstall $PF >> $O/install-files.txt 2>&1; sh package uninstall ${PF}28 >> $O/install-files.txt 2>&1
# right after each installation: its groups asked as soon as pm install returns
PG=io.github.jimbambuli.ahl.stgroups
NG=13   # the groups of its permissions (tests/apps/build.sh: st_groups)
# an app that runs meanwhile: the world's work (ahl.DeviceLife), since each question's instrumentation ends permtest's process
install_apks $B/hello.apk; start hello io.github.jimbambuli.ahl.hello/.Main
for n in $(seq 100); do
  sh package install -S $(stat -c %s $B/st_groups.apk) < $B/st_groups.apk >> $O/install-groups.txt 2>&1
  g=$(groups $PG | grep '^groups='); echo "$g" >> $O/perms.txt
  whole "$g" $NG || { echo "$n: $g"; echo "$n again: $(groups $PG | grep '^groups=')"; } >> $O/perms-again.txt
  sh package uninstall $PG >> $O/install-groups.txt 2>&1
done
world_stop
{ applog $P; grep -a 'PT ' $O/logcat-1.txt $L; } > $O/app.log
chk "the app is installed through PackageManagerService, started through ActivityManagerService (am start -W)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-main.txt"
chk "PermissionController's dialog in the app's task: each decision by a tap on its button" "[ \$(grep -c '^tap id/permission_.* at ' $O/drive.txt) = 3 ]"
chk "the app gets the result with these decisions ($DECIDED)" "grep -q 'PT result 7 $DECIDED' $O/app.log"
chk "... PackageManager has them" "grep -q 'android.permission.CAMERA: granted=true' $O/package.txt && grep -q 'android.permission.RECORD_AUDIO: granted=false' $O/package.txt"
chk "the permission APIs an app reaches: no failure" "grep -q 'PT api done failures 0' $O/app.log"
chk "a resize of its task relaunches its activity (configuration change)" "[ -n '$TK' ] && grep -q 'PT Main destroy (changing configurations)' $O/app.log"
chk "the decisions are kept over a restart of the world" "grep -q '^Status: ok' $O/start-again.txt && grep -q 'PT check $DECIDED' $O/app-again.log"
chk "an app's permission groups as PermissionController shows them: camera and audio of an app for Android 16, nothing allowed ($(grep ^groups= $O/groups-36.txt))" 'grep -qE "^groups=\[.*($CAMERA).*\]" $O/groups-36.txt && grep -qE "^groups=\[.*($AUDIO).*\]" $O/groups-36.txt && grep -q "^granted=\[\]" $O/groups-36.txt'
chk "... the group Files, which Android does not show for such an app, is not among them; the same app built for Android 9 has it ($(grep ^groups= $O/groups-28.txt))" '! cat $O/groups-36*.txt | grep -qE "$FILES" && grep -qE "^groups=\[.*($FILES).*\]" $O/groups-28.txt'
chk "... a granted group is allowed (audio); WRITE_EXTERNAL_STORAGE granted by the PackageManager still shows no group Files ($(grep ^granted= $O/groups-36g.txt))" 'grep -qE "^granted=\[($AUDIO)\]" $O/groups-36g.txt && ! cat $O/groups-36g*.txt | grep -qE "$FILES" && grep -q "android.permission.WRITE_EXTERNAL_STORAGE: granted=true" $O/package-files.txt'
NA=0; while read -r g; do whole "$g" $NG && NA=$((NA + 1)); done < $O/perms.txt
AGAIN=0; while read -r g; do whole "$g" $NG && AGAIN=$((AGAIN + 1)); done < <(grep ' again: ' $O/perms-again.txt)
chk "an app's permission groups right after its installation, 100 times: $NA of $(grep -c '^groups=\[' $O/perms.txt) answers with all its $NG groups, $AGAIN more when asked again ($(grep -E '^[0-9]+( again)?: ' $O/perms-again.txt | head -2 | tr '\n' ' '))" "[ $((NA + AGAIN)) = 100 ] && [ $NA -ge 90 ]"
world_end
