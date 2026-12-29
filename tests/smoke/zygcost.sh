#!/bin/bash
# zygcost.sh TREE OUTDIR [APP-APK [PACKAGE]]: measurement of what the apps' zygotes and sandboxes cost, on world.sh with a test desktop session; it records, checks nothing.
# Outputs: mem-STEP.tsv (per process: PSS, USS, Private_Dirty, threads, fds; maps-, threads-, ksm-STEP.tsv) after steps idle, hello, hello-stopped, five, five-stopped, five-idle, surf, app, end; procs/lru/meminfo-STEP.txt; starts.txt (am start -W TotalTime: warm, new, cold starts); zygotes.txt (the broker's zygote start/fork lines and preload timing).
# env AHL_ZYGOTE_PRELOAD=lazy: zygotes without preload; AHL_ZYGCOST_WAIT: seconds before step "end" (default 20); ZC_SHELL: see below; ZC_STARTER: a starter APK instead of its stand-in
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
S=$(dirname $(readlink -f $0)); APP=$3 APKG=$4
WA=(); [ -n "$AHL_ZYGOTE_PRELOAD" ] && WA+=(--setenv AHL_ZYGOTE_PRELOAD $AHL_ZYGOTE_PRELOAD)
[ -n "$ZC_STARTER" ] && WA+=(--ro-bind $(readlink -f $ZC_STARTER) /tmp/starter.apk --setenv AHL_STARTER_APK /tmp/starter.apk)
WORLD_MAX_S=1500 world_start "${WA[@]}"
# a command's lock as ahl sandbox am holds it: the broker stays between steps (it stops after 5 min without an app at ahl.DeviceLife's polls)
exec 9> $H.outside/cmd.lock; flock -s 9
# ZC_SHELL: a variant of the world set at runtime by the shell's cmd before the steps (e.g. "device_config put NS KEY VALUE")
[ -n "$ZC_SHELL" ] && sh $ZC_SHELL > $O/zc-shell.txt 2>&1
snap() { sleep ${2:-5}; local k=; case $1 in idle|app|end) k=$O/ksm-$1.tsv;; esac
  MEMSTAT_KSM=$k MEMSTAT_THREADS=$O/threads-$1.tsv MEMSTAT_MAPS=$O/maps-$1.tsv python3 -I $S/memstat.py $BW > $O/mem-$1.tsv 2>&1; grep '^#sum' $O/mem-$1.tsv | sed "s/^#sum/$1/" >> $O/sums.txt; }
# AMS' view of its processes after a snap, and AOSP's own memory view (dumpsys meminfo)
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
# cold starts: the app force-stopped (its sandbox' zygote stands), then started; "NAME N TotalTime LaunchState"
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
if [ -n "$APP" ]; then install_apks $APP; AA=$(sh package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $APKG | tail -1)
  start app $AA; snap app 30; procs app; coldstart app $APKG -n $AA; fi
snap end ${AHL_ZYGCOST_WAIT:-20}; procs end
world_stop
{ grep -h "system zygote: AOSP's zygote of\|forked by AOSP's zygote\|system zygote: .*ended" $O/log/*.log $O/broker.log 2>/dev/null | sort -u
  grep -E "Zygote(64)?Timing|ZygoteInit" $L; } > $O/zygotes.txt
cat $O/starts.txt $O/sums.txt
