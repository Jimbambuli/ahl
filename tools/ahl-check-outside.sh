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
chk "an app's APK: Android's PackageInstaller" "said 'resolves apk com.android.packageinstaller/'"
chk "an app's archive: nothing here" "said 'resolves zip none'"
chk "AHL Settings started by its name with an APK takes no notice of it" "said 'started apkmain' && ! waitany 'snackbar_text|alertTitle' 6"
sh activity force-stop $A; start open $A/.Main --es go apkopen; await 30 said '(started|FAILED) apkopen'
chk "an app may not start the desktop's way in" "said 'FAILED apkopen java.lang.SecurityException'"
timeout 60 bash $B/box.sh am start $P file:///hello.apk < $B/hello.apk > $O/desktop.txt 2>&1
chk "an APK opened on the desktop is asked about" "waitany alertTitle 20"; shot asked
chk "... with no overlay of an app over it" "dumpsys window windows | grep -A12 \"Window #.*$P\" | grep -q HIDE_NON_SYSTEM_OVERLAY_WINDOWS"
tap id/button1 >> $O/drive.txt 2>&1; sleep 3
chk "... and installed after the yes" "sh package list packages | grep -qx package:io.github.jimbambuli.ahl.hello"
applog $A > $O/share.txt
world_stop
world_end
