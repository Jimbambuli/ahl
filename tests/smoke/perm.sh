#!/bin/bash
# Smoke test "perm": runtime permissions as on a device, on the device world in a desktop session of the test's own (world.sh):
#  - the app permtest asks for CAMERA, RECORD_AUDIO and POST_NOTIFICATIONS; AOSP's PermissionController shows its dialog in
#    the app's task, the user answers each (taps on its buttons by their resource ids: while using the app, don't allow, allow)
#    and the app gets the result 7 with exactly these decisions;
#  - the permission APIs an app reaches (permtest's Api: its own failures 0);
#  - a resize of the app's task (cmd activity task resize) relaunches its activity (configuration change);
#  - the decisions are kept over a restart of the world;
#  - the permission groups PermissionController shows of an app on its page (as CTS asks for them: permtest's instrumentation
#    Groups, PermissionControllerManager.getAppPermissions with the shell's GET_RUNTIME_PERMISSIONS): for an app for Android 16
#    (st_files) camera and audio, not the group Files, which Android does not show for such an app although the PackageManager
#    grants WRITE_EXTERNAL_STORAGE; the same app built for Android 9 has it; a granted group is allowed;
#  - the same right after an installation (as the starter asks for an app's page): st_groups (a permission of each runtime
#    group) installed, its groups asked at once, removed, 100 times: every answer has all its groups (as asked once it is
#    settled). PermissionController loads the data of all of them then; without packages-modules-Permission-0001 about one
#    answer in 20 lacks a group (a source set on its main thread while the group's data is read; R21: 2 of 40).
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
cp $L $O/logcat-1.txt; WKEEP=1 world_stop; N1=$(applog $P | wc -l)
# a restart: the same data
WH=$H world_start
start again $P/.Main; for i in $(seq 300); do applog $P | tail -n +$((N1 + 1)) | grep -q 'PT check' && break; sleep 0.1; done
applog $P | tail -n +$((N1 + 1)) > $O/app-again.log
PF=io.github.jimbambuli.ahl.stfiles; FILES='Files|Dateien'; AUDIO='Music and audio|Musik und Audio'; CAMERA='Camera|Kamera'
groups() { timeout 60 bash $B/box.sh am cmd instrument -w --no-hidden-api-checks -e package $1 $P/.Groups 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p'; }
sh package install -S $(stat -c %s $B/st_files.apk) < $B/st_files.apk >> $O/install-files.txt 2>&1
sh package install -S $(stat -c %s $B/st_files28.apk) < $B/st_files28.apk >> $O/install-files.txt 2>&1
groups $PF > $O/groups-36.txt; groups ${PF}28 > $O/groups-28.txt
sh package grant $PF android.permission.READ_MEDIA_AUDIO; sh package grant $PF android.permission.WRITE_EXTERNAL_STORAGE
groups $PF > $O/groups-36g.txt; dumpsys package $PF > $O/package-files.txt 2>&1
sh package uninstall $PF >> $O/install-files.txt 2>&1; sh package uninstall ${PF}28 >> $O/install-files.txt 2>&1
# right after each installation: its groups asked as soon as pm install returns
PG=io.github.jimbambuli.ahl.stgroups
sh package install -S $(stat -c %s $B/st_groups.apk) < $B/st_groups.apk >> $O/install-groups.txt 2>&1; sleep 2
groups $PG > $O/groups-all.txt; sh package uninstall $PG >> $O/install-groups.txt 2>&1
for n in $(seq 100); do
  sh package install -S $(stat -c %s $B/st_groups.apk) < $B/st_groups.apk >> $O/install-groups.txt 2>&1
  groups $PG | grep '^groups=' >> $O/perms.txt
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
chk "... the group Files, which Android does not show for such an app, is not among them; the same app built for Android 9 has it ($(grep ^groups= $O/groups-28.txt))" '! grep -qE "$FILES" $O/groups-36.txt && grep -qE "^groups=\[.*($FILES).*\]" $O/groups-28.txt'
chk "... a granted group is allowed (audio); WRITE_EXTERNAL_STORAGE granted by the PackageManager still shows no group Files ($(grep ^granted= $O/groups-36g.txt))" 'grep -qE "^granted=\[($AUDIO)\]" $O/groups-36g.txt && ! grep -qE "$FILES" $O/groups-36g.txt && grep -q "android.permission.WRITE_EXTERNAL_STORAGE: granted=true" $O/package-files.txt'
NG=$(sed -n 's/^groups=\[\(.*\)\]$/\1/p' $O/groups-all.txt | awk -F', ' '{print NF}')   # its groups, asked once it is settled
NA=$(awk -F', ' -v n=$NG '/^groups=\[.+\]$/ && NF == n' $O/perms.txt | wc -l)
chk "an app's permission groups right after its installation, 100 times: $NA of $(grep -c '^groups=' $O/perms.txt) answers with all its ${NG:-?} groups ($(awk -F', ' -v n=$NG '!/^groups=\[.+\]$/ || NF != n' $O/perms.txt | head -2 | tr '\n' ' '))" "[ 0$NG -ge 10 ] && [ $NA = 100 ]"
world_end
