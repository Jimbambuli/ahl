#!/bin/bash
# Smoke test "dexopt": compiled code on the device-ART path as on a device, the broker started as ahl starts it (ahl world).
# Installs hello, work and an app with a split, checks ART Service/artd make the code of a device's install and update (AOSP's filters: no profile, only verified), leave an app alone that was compiled whole, a first boot that compiles nothing, ProfileSaver profiles and the background dexopt job.
# usage: dexopt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done $O/maps-*.txt   # of an earlier run in this OUTDIR (build keeps its log directory): the sandbox would end at once
H=$(mktemp -d /tmp/ahl-dexopt.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the world's log (logd) and the compiled code processes have mapped, read in the sandbox (OUTDIR/logcat.txt, maps-NAME.txt)
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq 3000); do [ -e '$O'/done ] && break; kill -0 $w || break
    for q in '$O'/maps-*; do [ -e "$q" ] && [ "${q%.txt}" = "$q" ] || continue
      for p in /proc/[0-9]*; do grep -oE "[^ ]+[.](odex|oat|vdex|art)$" $p/maps 2>/dev/null | sort -u | sed "s|^|$(tr "\0" " " < $p/cmdline | grep -q "ahl.D broker" && echo broker || cat $p/comm) ${p#/proc/}: |"; done > $q.tmp; mv $q.tmp $q.txt; rm -f $q; done
    for q in '$O'/usr1-*; do [ -e "$q" ] || continue; n=${q##*/usr1-}
      for p in /proc/[0-9]*; do [ "$(tr "\0" "\n" < $p/cmdline 2>/dev/null | head -1)" = "$n" ] && kill -USR1 ${p#/proc/} && echo "usr1 $n ${p#/proc/}"; done; rm -f "$q"; done
    sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 300 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
maps() { : > $O/maps-$1; for i in $(seq 100); do [ -e $O/maps-$1.txt ] && break; sleep 0.1; done; }
SP=io.github.jimbambuli.ahl.split
code() { sh package art dump $1 2>/dev/null | awk '/^ *path: /{f = $2; sub(".*/", "", f)} match($0, /\[status=[^]]*\] \[reason=[^]]*\]/) {print f, substr($0, RSTART, RLENGTH)}'; }   # PACKAGE: "FILE [status=...] [reason=...]" of each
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
  : > $O/usr1-$p; for i in $(seq 100); do [ -s $AHL_APPS/$p/prof/primary.prof ] && break; sleep 0.1; done
  stat -c '%n %s' $AHL_APPS/$p/prof/* > $O/prof-$a.txt 2>&1
  sh activity force-stop $p > /dev/null 2>&1   # one app at a time
done
# a session with a split, compiled whole (speed) as AHL's installs of an earlier version were; later the same app as an update
: > $O/split.txt
split() {
  id=$(sh package install-create -r 2>> $O/install-split.txt | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
  for a in split split_de split_extra; do sh package install-write -S $(stat -c %s $B/$a.apk) $id $a.apk - < $B/$a.apk >> $O/install-split.txt 2>&1; done
  r=$(sh package install-commit $id 2>&1 | grep -oE 'Success|Failure.*')
  echo "$1 $r $(code $SP | tr '\n' ' ') files $(find $AHL_REG -path "*/$SP-*/oat/*.odex" -size +0 | wc -l)" >> $O/split.txt
}
split installed; sh package compile -m speed -f $SP > $O/speed-split.txt 2>&1; code $SP >> $O/speed-split.txt
# ART Service's background dexopt job, run now as JobScheduler's shell command runs a job: its pass over the packages, then artd's cleanup
sh jobscheduler run -f android 27873780 > $O/bgjob.txt 2>&1
for i in $(seq 900); do grep -aq 'ArtService: jobExecution took to complete' $O/logcat.txt && break; sleep 0.1; done; sleep 1
grep -a 'ActivityTaskManager: Displayed' $O/logcat.txt | sed 's/.*Displayed //' >> $O/times.txt
for a in hello work; do sh package art dump ${PK[$a]} > $O/status-bg-$a.txt 2>&1; done; code $SP > $O/status-bg-split.txt
split updated
ls -lR $AHL_SYS/misc/profiles > $O/profiles.txt 2>&1
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART" "grep -q 'broker: serving /' $O/broker.log"
# AOSP's values (build/make runtime_libart.mk), the product has none of its own: a second line of another partition would win
chk "the filter of every reason is AOSP's ($(sed -n 's/^pm\.dexopt\.//p' $AHL_RUN/device/props.txt | sort | tr '\n' ' '))" \
  "[ \"\$(grep '^pm\.dexopt\.' $AHL_RUN/device/props.txt | sort | tr '\n' ' ')\" = \"\$(grep -h '^pm\.dexopt\.' $T/device/system/build.prop | sort | tr '\n' ' ')\" ] && grep -qx 'pm.dexopt.install=speed-profile' $AHL_RUN/device/props.txt && grep -qx 'pm.dexopt.bg-dexopt=speed-profile' $AHL_RUN/device/props.txt && ! grep -q '^pm\.dexopt' $T/device/product/etc/build.prop"
chk "an app with a feature split and no profile: base and split verified at the install and at the update ($(tr '\n' ' ' < $O/split.txt))" \
  "[ \$(grep -cE '^(installed|updated) Success .*base.apk \[status=verify\] \[reason=install\] .*files 2\$' $O/split.txt) = 2 ] && [ \$(grep -cE 'split_[^ ]*extra.apk \[status=verify\] \[reason=install\]' $O/split.txt) = 2 ]"
chk "ART Service's background dexopt job runs: its pass over the packages and artd's cleanup end without an error (the filter of each package is ART Service's: speed-profile with a profile, verify without)" \
  "grep -q 'Running job' $O/bgjob.txt && grep -aqE 'ArtService: Dexopting [0-9]+ packages with reason=bg-dexopt' $O/logcat.txt && grep -aq 'ArtService: jobExecution took to complete' $O/logcat.txt && ! grep -aq 'ArtService: Fatal error' $O/logcat.txt"
for a in hello work; do p=${PK[$a]}
  chk "$a: installed through PackageManagerService" "grep -q '^Success' $O/install-$a.txt && grep -qx 'package:$p' $O/packages-$a.txt"
  chk "$a: its code next to the APK (oat/x86_64/base.odex, base.vdex)" "grep -q '/oat/x86_64/base.odex [1-9]' $O/oat-$a.txt && grep -q '/oat/x86_64/base.vdex [1-9]' $O/oat-$a.txt"
  chk "$a: ART Service reports the code of the install, verified (no profile yet)" "grep -qE 'base.apk' $O/status-$a.txt && grep -qE '\\[status=verify\\] \\[reason=install\\]' $O/status-$a.txt"
  chk "$a: started through ActivityManagerService" "grep -q '^Status: ok' $O/start-$a.txt"
done
for a in hello work; do p=${PK[$a]}
  chk "$a: its ProfileSaver writes its current profile (/data/misc/profiles/cur/0/$p/primary.prof of its sandbox)" "grep -qE '/primary.prof [1-9][0-9]*\$' $O/prof-$a.txt && [ -L $AHL_SYS/misc/profiles/cur/0/$p ]"
done
chk "no app fails to save its profile (no 'Failed to create temp profile file')" "! grep -aq 'Failed to create temp profile file' $O/logcat.txt $H/log/*.log"
# hello's few methods give profman nothing to compile (its code stays verify)
chk "work: artd reads its profile by the world's path and merges it into the reference profile" "grep -aq 'artd *: Opened FDs: [0-9]*:/data/misc/profiles/cur/0/${PK[work]}/primary.prof [0-9]*:/data/misc/profiles/ref/${PK[work]}/primary.prof' $O/logcat.txt && [ -s $AHL_SYS/misc/profiles/ref/${PK[work]}/primary.prof ]"
chk "work, used and only verified: the background dexopt compiles it speed-profile (reason bg-dexopt)" "grep -q '\[status=verify\]' $O/status-work.txt && grep -qE '\\[status=speed-profile\\] \\[reason=bg-dexopt' $O/status-bg-work.txt"
chk "an app compiled whole (speed): the background dexopt leaves its code" "grep -qE 'base.apk \[status=speed\]' $O/speed-split.txt && grep -qE 'base.apk \[status=speed\]' $O/status-bg-split.txt"
chk "artd started on its first lookup, dex2oat run by it" "grep -q 'hals: started artd' $O/broker.log && grep -aq 'artd *: Running dex2oat' $O/logcat.txt"
chk "... in its domain artd (the label the ART APEX's image gives it)" "grep -q 'hals: started artd .* in u:r:artd:s0' $O/broker.log"
# the world's first start: SystemServer's boot dexopt (first-boot) finds the code of every app of the read-only partitions beside it, made by the build
chk "the boot dexopt of the world's first start (first-boot) checks the read-only partitions' apps and compiles none: the build's code is valid" "grep -aqE 'ArtService: Dexopting [1-9][0-9]* packages with reason=first-boot' $O/logcat.txt && [ \$(grep -aE 'artd *: Running dex2oat' $O/logcat.txt | grep -c -- '--compilation-reason=first-boot') = 0 ]"
# the system sandbox's apps map that code (PermissionController's process as the probe)
chk "... the system's apps run it: PermissionController's process maps its code from /system/framework/oat" "grep -qE '^ssioncontroller [0-9]+: .*/system/framework/oat/x86_64/apex@com.android.permission@priv-app@PermissionController@[^ ]*@classes.(odex|vdex)\$' $O/maps-hello.txt"
chk "an installed app runs the code of its install: hello's process maps its oat/x86_64/base.odex" "grep -qE '^mbuli.ahl.hello [0-9]+: /data/app/[^ ]*/io.github.jimbambuli.ahl.hello-[^ ]*/oat/x86_64/base.odex\$' $O/maps-hello.txt"
chk "no dexopt failed" "! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt)' $O/logcat.txt"
chk "the broker runs the device build's system server code" "grep -q '^broker [0-9]*: .*/oat/x86_64/services.odex$' $O/maps-broker.txt"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/times.txt; cat $O/summary.txt; exit $ok
