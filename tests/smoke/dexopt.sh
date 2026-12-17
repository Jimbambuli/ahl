#!/bin/bash
# Smoke test "dexopt": compiled code on the device-ART path as on a device (AHL draft 7.2 §4), the broker started as apk-starter
# starts it (broker/device-world.sh, in a sandbox like the one of part sysserv):
#  - pm.dexopt.install is the device build's (runtime_libart.mk: speed-profile), not overridden;
#  - the shell installs two apps through the unchanged PackageManagerService: hello (small, Java only) and work (2.6 MB,
#    androidx WorkManager, Room, AppCompat); PMS has the unchanged ART Service compile them at install (DexOptHelper),
#    ART Service asks artd, the lazy native service, which the broker starts on the first lookup as init would
#    (interface aidl artd), and artd runs the device build's dex2oat on the APK;
#  - their code lies next to the APK, /data/app/~~X/PKG-Y/oat/x86_64/base.odex and base.vdex, and ART Service reports
#    it (cmd package art dump: the filter speed-profile, or verify for an APK without a profile, reason install);
#  - both start through the unchanged ActivityManagerService; the time ActivityTaskManager reports for each ("Displayed",
#    am start -W TotalTime) is written to OUTDIR/times.txt (no limit: AHL draft 7.2 §2.3, start time is orientation);
#  - the broker's system server code is the device build's (/system/framework/oat, /apex/.../javalib/oat or
#    the ART APEX's boot image extension: odex files mapped by the broker's process);
#  - at the world's first start SystemServer's boot dexopt (first-boot) has artd, in its domain, compile the APEXes' apps into
#    the global dalvik-cache, without a failure, and the apps of the system's sandbox run that code (their processes map it);
#    an installed app runs the code of its install;
#  - each app's ProfileSaver (ART, in its process) writes its current profile where installd prepared it,
#    /data/misc/profiles/cur/0/PKG/primary.prof in its sandbox (box.sh appzygote: AHL_APPS/PKG/prof), asked to at once by
#    SIGUSR1 (ART's signal catcher: "forcing GC (no HPROF) and profile save"), without "Failed to create temp profile file";
#  - ART Service's background dexopt job (scheduled by the unchanged system at boot) runs when asked for and ends without an
#    error: artd merges the apps' current profiles (by the world's path, which links to the app's) into their reference
#    profiles (/data/misc/profiles/ref/PKG) and compiles work, used, speed-profile (reason bg-dexopt; hello's few methods
#    give profman nothing to compile);
#  - every process ends with the broker.
# usage: dexopt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done $O/maps-*.txt   # of an earlier run in this OUTDIR (bau keeps its log directory): the sandbox would end at once
H=$(mktemp -d /tmp/ahl-dexopt.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the world's log (logd), read in the sandbox while it runs (OUTDIR/logcat.txt); the compiled code processes have mapped,
# read in the sandbox (OUTDIR/maps-NAME.txt when OUTDIR/maps-NAME is asked for)
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq 3000); do [ -e '$O'/done ] && break; kill -0 $w || break
    for q in '$O'/maps-*; do [ -e "$q" ] && [ "${q%.txt}" = "$q" ] || continue
      for p in /proc/[0-9]*; do grep -oE "[^ ]+[.](odex|oat|vdex|art)$" $p/maps 2>/dev/null | sort -u | sed "s|^|$(tr "\0" " " < $p/cmdline | grep -q "ahl.D broker" && echo broker || cat $p/comm) ${p#/proc/}: |"; done > $q.tmp; mv $q.tmp $q.txt; rm -f $q; done
    # OUTDIR/usr1-PACKAGE: SIGUSR1 to the processes of that name (ART: save the profile now)
    for q in '$O'/usr1-*; do [ -e "$q" ] || continue; n=${q##*/usr1-}
      for p in /proc/[0-9]*; do [ "$(tr "\0" "\n" < $p/cmdline 2>/dev/null | head -1)" = "$n" ] && kill -USR1 ${p#/proc/} && echo "usr1 $n ${p#/proc/}"; done; rm -f "$q"; done
    sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 300 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
maps() { : > $O/maps-$1; for i in $(seq 100); do [ -e $O/maps-$1.txt ] && break; sleep 0.1; done; }
declare -A PK=([hello]=io.github.jimbambuli.ahl.hello [work]=io.github.jimbambuli.ahl.work)
: > $O/times.txt
for a in hello work; do
  p=${PK[$a]}; t0=$(date +%s%N)
  sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk > $O/install-$a.txt 2>&1
  echo "$a install $(( ($(date +%s%N) - t0) / 1000000 )) ms" >> $O/times.txt
  sh package list packages $p > $O/packages-$a.txt 2>&1
  sh package art dump $p > $O/status-$a.txt 2>&1
  find $AHL_REG -path "*/$p-*/oat/*" -type f -printf '%P %s\n' 2>/dev/null | sort > $O/oat-$a.txt
  sh activity start-activity -W -n $p/.Main > $O/start-$a.txt 2>&1
  sed -n 's/^TotalTime: /'$a' TotalTime /p' $O/start-$a.txt >> $O/times.txt
  sleep 2; maps $a; [ $a = hello ] && maps broker
  # its profile, saved now (SIGUSR1), where its sandbox has /data/misc/profiles/cur/0/PKG
  : > $O/usr1-$p; for i in $(seq 100); do [ -s $AHL_APPS/$p/prof/primary.prof ] && break; sleep 0.1; done
  stat -c '%n %s' $AHL_APPS/$p/prof/* > $O/prof-$a.txt 2>&1
  sh activity force-stop $p > /dev/null 2>&1   # one app at a time
done
# ART Service's background dexopt job (BackgroundDexoptJobService, scheduled by the unchanged DexOptHelper at boot for an idle,
# charging device), run now as JobScheduler's shell command runs a job: its pass over the packages, then artd's cleanup
sh jobscheduler run -f android 27873780 > $O/bgjob.txt 2>&1
for i in $(seq 900); do grep -aq 'ArtService: jobExecution took to complete' $O/logcat.txt && break; sleep 0.1; done; sleep 1
grep -a 'ActivityTaskManager: Displayed' $O/logcat.txt | sed 's/.*Displayed //' >> $O/times.txt
for a in hello work; do sh package art dump ${PK[$a]} > $O/status-bg-$a.txt 2>&1; done
ls -lR $AHL_SYS/misc/profiles > $O/profiles.txt 2>&1
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART" "grep -q 'broker: serving /' $O/broker.log"
chk "pm.dexopt.install is the device build's" "[ \"\$(sed -n 's/^pm.dexopt.install=//p' $AHL_RUN/device/props.txt)\" = \"\$(sed -n 's/^pm.dexopt.install=//p' $T/device/system/build.prop | tail -1)\" ] && grep -qx 'pm.dexopt.install=speed-profile' $AHL_RUN/device/props.txt"
chk "ART Service's background dexopt job runs: its pass over the packages and artd's cleanup end without an error (the filter of each package is ART Service's: speed-profile with a profile, verify without)" \
  "grep -q 'Running job' $O/bgjob.txt && grep -aqE 'ArtService: Dexopting [0-9]+ packages with reason=bg-dexopt' $O/logcat.txt && grep -aq 'ArtService: jobExecution took to complete' $O/logcat.txt && ! grep -aq 'ArtService: Fatal error' $O/logcat.txt"
for a in hello work; do p=${PK[$a]}
  chk "$a: installed through PackageManagerService" "grep -q '^Success' $O/install-$a.txt && grep -qx 'package:$p' $O/packages-$a.txt"
  chk "$a: its code next to the APK (oat/x86_64/base.odex, base.vdex)" "grep -q '/oat/x86_64/base.odex [1-9]' $O/oat-$a.txt && grep -q '/oat/x86_64/base.vdex [1-9]' $O/oat-$a.txt"
  chk "$a: ART Service reports the code of the install (speed-profile or verify)" "grep -qE 'base.apk' $O/status-$a.txt && grep -qE '\\[status=(speed-profile|verify)\\] \\[reason=install' $O/status-$a.txt"
  chk "$a: started through ActivityManagerService" "grep -q '^Status: ok' $O/start-$a.txt"
done
# the profiles (AHL 8.3 §4: ART Service and artd as on a device): written by the app, merged by artd, compiled by the job
for a in hello work; do p=${PK[$a]}
  chk "$a: its ProfileSaver writes its current profile (/data/misc/profiles/cur/0/$p/primary.prof of its sandbox)" "grep -qE '/primary.prof [1-9][0-9]*\$' $O/prof-$a.txt && [ -L $AHL_SYS/misc/profiles/cur/0/$p ]"
done
chk "no app fails to save its profile (no 'Failed to create temp profile file')" "! grep -aq 'Failed to create temp profile file' $O/logcat.txt $H/log/*.log"
# hello's few methods give profman nothing to compile (its code stays verify); work, used, gets compiled
chk "work: artd reads its profile by the world's path and merges it into the reference profile" "grep -aq 'artd *: Opened FDs: [0-9]*:/data/misc/profiles/cur/0/${PK[work]}/primary.prof [0-9]*:/data/misc/profiles/ref/${PK[work]}/primary.prof' $O/logcat.txt && [ -s $AHL_SYS/misc/profiles/ref/${PK[work]}/primary.prof ]"
chk "work, used: the background dexopt compiles it speed-profile (reason bg-dexopt)" "grep -qE '\\[status=speed-profile\\] \\[reason=bg-dexopt' $O/status-bg-work.txt"
chk "artd started on its first lookup, dex2oat run by it" "grep -q 'hals: started artd' $O/broker.log && grep -aq 'artd *: Running dex2oat' $O/logcat.txt"
chk "... in its domain artd (the label the ART APEX's image gives it)" "grep -q 'hals: started artd .* in u:r:artd:s0' $O/broker.log"
# the world's first start (a new data directory): SystemServer's boot dexopt (UpdatePackagesIfNeeded, reason first-boot) of
# the apps on read-only partitions into /data/dalvik-cache/x86_64, which the zygote's role makes (device-world.sh)
chk "the boot dexopt of the world's first start (first-boot): the APEXes' apps into the global dalvik-cache" "grep -aq 'Starting boot dexopt for reason first-boot' $O/logcat.txt && find $AHL_SYS/dalvik-cache/x86_64 -name 'apex@*@classes.vdex' | grep -q ."
# the apps of the system's sandbox run that code (box.sh appzygote: the global dalvik-cache read only at /data/dalvik-cache),
# as on a device: PermissionController's process (the permission APEX's app, which AMS starts for PermissionControllerService)
# maps its code of the boot dexopt
chk "... the system's apps run it: PermissionController's process maps its code from /data/dalvik-cache" "grep -qE '^ssioncontroller [0-9]+: /data/dalvik-cache/x86_64/apex@com.android.permission@priv-app@PermissionController@[^ ]*@classes.(odex|vdex)\$' $O/maps-hello.txt"
chk "an installed app runs the code of its install: hello's process maps its oat/x86_64/base.odex" "grep -qE '^mbuli.ahl.hello [0-9]+: /data/app/[^ ]*/io.github.jimbambuli.ahl.hello-[^ ]*/oat/x86_64/base.odex\$' $O/maps-hello.txt"
chk "no dexopt failed" "! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt)' $O/logcat.txt"
chk "the broker runs the device build's system server code" "grep -q '^broker [0-9]*: .*/oat/x86_64/services.odex$' $O/maps-broker.txt"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/times.txt; cat $O/summary.txt; exit $ok
