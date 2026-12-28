#!/bin/bash
# AHL check: who may offer an install in AHL Settings. In a world of the runtime's tests/smoke/world.sh: an APK opened on the desktop is asked about; an app's
# APK goes to Android's PackageInstaller and never here, neither by resolution nor by name.
# env: AHL_SETTINGS_APK
# usage: ahl-check-outside.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $1/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings A=io.github.jimbambuli.ahl.share S=${AHL_SETTINGS_APK:?}
. $B/settingsdrive.sh
rm -f $O/steps.txt $O/shot-*.png
said() { applog $A | grep -qE "SH $1"; }
testbus; WORLD_MAX_S=500 world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
install_apks $B/sharetest.apk
window one 1200x900
start apps $A/.Main --es go apk,zip,apkmain; await 30 said done
for t in vnd.android.package-archive zip octet-stream; do sh package query-activities --brief -a android.intent.action.VIEW -c android.intent.category.DEFAULT -d content://x.example/a.apk -t application/$t > $O/for-$t.txt 2>&1; done
chk "an app's APK: Android's PackageInstaller takes it, AHL Settings does not" "grep -q packageinstaller/ $O/for-vnd.android.package-archive.txt && ! grep -q $P/ $O/for-*.txt"
chk "AHL Settings started by its name with an APK takes no notice of it" "said 'started apkmain' && ! waitany alertTitle 5 && texts && ! grep -q 'snackbar_text .*picture' $O/texts.txt"
sh activity force-stop $A; start open $A/.Main --es go apkopen,apkdesktop; await 30 said '(started|FAILED) apkdesktop'
denied() { [ $(grep -ac "Permission Denial: starting Intent .*$P/.Open.* requires android.permission.INSTALL_PACKAGES" $L) = $1 ]; }   # (the app is told that there is no such activity)
chk "an app may not start the desktop's way in, by its name or as the command line does: its permission" "said 'FAILED apkopen ' && said 'FAILED apkdesktop ' && await 5 denied 2"
timeout 60 bash $B/box.sh am start $P file:///hello.apk < $B/hello.apk > $O/desktop.txt 2>&1
chk "an APK opened on the desktop is asked about" "waitany alertTitle 20"; shot asked
chk "... with no overlay of an app over it" "dumpsys window windows | grep -A12 \"Window #.*$P\" | grep -q HIDE_NON_SYSTEM_OVERLAY_WINDOWS"
tap id/button1 >> $O/drive.txt 2>&1; sleep 3
chk "... and installed after the yes" "sh package list packages | grep -qx package:io.github.jimbambuli.ahl.hello"
applog $A > $O/share.txt
world_stop
world_end
