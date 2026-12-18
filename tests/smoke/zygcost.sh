#!/bin/bash
# zygcost.sh TREE OUTDIR [JW-APK]: (measurement, AHL 8.3 F2.2 / §6.4, §11) what the apps' zygotes and sandboxes cost, on the world
# as apk-starter's with a desktop session of its own (world.sh). Not a smoke part: it records, it checks nothing.
#   mem-STEP.tsv   every process of the world (memstat.py: PSS, USS, Private_Dirty, threads, descriptors) after each step
#                  (maps-STEP.tsv: the same by mapping, threads-STEP.tsv: the threads by name, memkinds.py sorts it into kinds of memory; ksm-STEP.tsv after
#                  idle, jw and end: the anonymous pages of the same content, what KSM could merge):
#                  idle (booted, nothing started), hello (one app: its zygote and process), hello-stopped (am force-stop: the
#                  zygote without its app), five (five apps), five-stopped (5 s after their stop), five-idle (20 s
#                  after their stop), surf (an app of two
#                  processes: its :remote service started by the shell), jw (the JW-APK, if given, started), end (every app
#                  stopped, 20 s later)
#   procs-STEP.txt, lru-STEP.txt, meminfo-STEP.txt   ActivityManager's processes (dumpsys activity processes, lru) and their
#                  memory as AOSP shows it (dumpsys meminfo -a) after the steps idle, jw, end
#   starts.txt     the time to the first frame (am start -W TotalTime) of hello, 5 each: warm (its zygote stands: the app was
#                  force-stopped), new (its zygote starts anew: the app installed again, a new code path); and cold starts
#                  (a new process, its zygote standing; with am start -W's LaunchState), 5 each, of apps of the system's
#                  sandbox whose code the boot dexopt compiled into the global dalvik-cache (photopicker: the MediaProvider
#                  APEX's photo picker; starter: the starter app of /product, with ZC_STARTER) and of the JW-APK (jw)
#   zygotes.txt    the broker's lines of each app zygote's start (its socket N ms after its sandbox' start) and of each
#                  process forked (in N ms from the request), the zygotes' own timing of their preload (logcat Zygote*Timing)
# env AHL_ZYGOTE_PRELOAD=lazy: the zygotes without their preload (box.sh), the same steps; AHL_ZYGCOST_WAIT: seconds after the
# last stop before the step "end" (default 20); ZC_SHELL: see below; ZC_STARTER: the starter app (an APK) instead of its stand-in
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
S=$(dirname $(readlink -f $0)); JW=$3
WA=(); [ -n "$AHL_ZYGOTE_PRELOAD" ] && WA+=(--setenv AHL_ZYGOTE_PRELOAD $AHL_ZYGOTE_PRELOAD)
[ -n "$ZC_STARTER" ] && WA+=(--ro-bind $(readlink -f $ZC_STARTER) /tmp/starter.apk --setenv AHL_STARTER_APK /tmp/starter.apk)
WORLD_MAX_S=1500 world_start "${WA[@]}"
# a command's lock as box.sh am holds it: the broker stays between the steps, also where no app runs for 30 s at the
# broker's polls (ahl.DeviceLife; the loops below stop and start apps every few seconds)
exec 9> $H/run/cmd.lock; flock -s 9
# ZC_SHELL: a variant of the world set at runtime by the shell's cmd before the steps (e.g. "device_config put NS KEY VALUE")
[ -n "$ZC_SHELL" ] && sh $ZC_SHELL > $O/zc-shell.txt 2>&1
snap() { sleep ${2:-5}; local k=; case $1 in idle|jw|end) k=$O/ksm-$1.tsv;; esac
  MEMSTAT_KSM=$k MEMSTAT_THREADS=$O/threads-$1.tsv MEMSTAT_MAPS=$O/maps-$1.tsv python3 -I $S/memstat.py $BW > $O/mem-$1.tsv 2>&1; grep '^#sum' $O/mem-$1.tsv | sed "s/^#sum/$1/" >> $O/sums.txt; }
# AMS' view of its processes after a snap (why each runs: its adj, state, bindings, providers and their clients)
# and AOSP's own view of their memory (dumpsys meminfo: the Java heap and malloc's heap of each Java process from the runtime)
procs() { dumpsys activity processes > $O/procs-$1.txt 2>&1; dumpsys activity lru > $O/lru-$1.txt 2>&1; dumpsys meminfo -a > $O/meminfo-$1.txt 2>&1; }
P=io.github.jimbambuli.ahl
sleep 20; snap idle 0; procs idle
install_apks $B/hello.apk $B/isoapp.apk $B/isoapp2.apk $B/gamepad.apk $B/web.apk $B/surf.apk
start hello $P.hello/.Main; snap hello
sh activity force-stop $P.hello; snap hello-stopped
for i in 1 2 3 4 5; do sh activity force-stop $P.hello; sleep 2; start warm$i $P.hello/.Main
  echo "warm $i $(sed -n 's/^TotalTime: //p' $O/start-warm$i.txt)" >> $O/starts.txt; done
for i in 1 2 3 4 5; do install_apks $B/hello.apk; sleep 2; start new$i $P.hello/.Main
  echo "new  $i $(sed -n 's/^TotalTime: //p' $O/start-new$i.txt)" >> $O/starts.txt; done
# cold starts: the app force-stopped (its process ends, its sandbox' zygote stands), then started; "NAME N TotalTime LaunchState"
coldstart() { local n=$1 p=$2 i; shift 2; for i in 1 2 3 4 5; do sh activity force-stop $p; sleep 2; sh activity start-activity -W "$@" > $O/start-$n$i.txt 2>&1
  echo "$n $i $(sed -n 's/^TotalTime: //p' $O/start-$n$i.txt) $(sed -n 's/^LaunchState: //p' $O/start-$n$i.txt)" >> $O/starts.txt; done; sh activity force-stop $p; }
PP=$(sh package query-activities --brief -a android.provider.action.PICK_IMAGES | grep '^com.android.photopicker/' | head -1)
echo "photopicker $PP" >> $O/starts.txt; [ -n "$PP" ] && coldstart photopicker com.android.photopicker -n $PP
[ -n "$ZC_STARTER" ] && coldstart starter io.github.jimbambuli.ahl.settings -n io.github.jimbambuli.ahl.settings/.MainActivity
start isoapp $P.isoapp/io.github.jimbambuli.ahl.isotest.AppMain; start isoapp2 $P.isoapp2/io.github.jimbambuli.ahl.isotest.AppMain
start gamepad $P.gamepad/.Main; start web $P.web/.Main; waitfor 'WEB TARGET link' 60; snap five
for a in hello isoapp isoapp2 gamepad web; do sh activity force-stop $P.$a; done; snap five-stopped; snap five-idle 15
start surf $P.surf/io.github.jimbambuli.ahl.surf.Main; sh activity start-service -n $P.surf/io.github.jimbambuli.ahl.surf.Draw > $O/surf-service.txt 2>&1
for i in $(seq 300); do grep -q "system zygote: $P.surf:remote uid" $O/broker.log && break; sleep 0.1; done; snap surf
sh activity force-stop $P.surf
if [ -n "$JW" ]; then install_apks $JW; JA=$(sh package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER org.jw.jwlibrary.mobile | tail -1)
  start jw $JA; snap jw 30; procs jw; coldstart jw org.jw.jwlibrary.mobile -n $JA; fi
snap end ${AHL_ZYGCOST_WAIT:-20}; procs end
world_stop
{ grep -h "system zygote: AOSP's zygote of\|forked by AOSP's zygote\|system zygote: .*ended" $O/log/*.log $O/broker.log 2>/dev/null | sort -u
  grep -E "Zygote(64)?Timing|ZygoteInit" $L; } > $O/zygotes.txt
cat $O/starts.txt $O/sums.txt
