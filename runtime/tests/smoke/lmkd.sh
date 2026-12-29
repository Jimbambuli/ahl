#!/bin/bash
# Smoke test "lmkd": AOSP's lmkd as a native service of the world, without memory pressure (kills under pressure: tests/hardware/mempressure.sh).
# Covers its trigger on the machine's PSI, LowMemDetector's three triggers, AMS socket/registration, no kill without shortage, property service checks, restart and world end.
# An app's oom_score_adj stays untouched (the process is not dumpable, so its file belongs to root and lmkd lacks CAP_DAC_OVERRIDE): recorded, not checked.
# usage: lmkd.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        lmkd.sh in OUTDIR      inside the world's sandbox, beside the broker
#        lmkd.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
P=io.github.jimbambuli.ahl.hello A=io.github.jimbambuli.ahl.isoapp N=io.github.jimbambuli.ahl.isotest.NsProbe
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=$B
  exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 /app/ahl/own/bin/ahl sandbox am cmd cmd "$@"; }
  dumpsys() { timeout 60 /app/ahl/own/bin/ahl sandbox am cmd dumpsys "$@"; }
  exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9   # a command's lock as ahl sandbox am holds it: the broker stays while no app runs (ahl.DeviceLife)
  broker() { for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in */system/bin/app_process64) tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo ${p#/proc/};; esac; done | head -1; }
  lmkd() { for p in /proc/[0-9]*; do [ "$(tr '\0' ' ' < $p/cmdline)" = "/system/bin/lmkd " ] && echo ${p#/proc/}; done 2>/dev/null | head -1; }
  triggers() { local f n=0; for f in /proc/$1/fd/*; do [ "$(readlink $f)" = /proc/pressure/memory ] && grep -q '^flags:.*1$' /proc/$1/fdinfo/${f##*/} && n=$((n + 1)); done 2>/dev/null; echo $n; }
  held() { sed -n 's/^Pid:\s*//p' /proc/$1/fdinfo/* 2>/dev/null | sort -n | tr '\n' ' '; }                       # PID: the pids it holds a pidfd of
  ampids() { dumpsys activity processes | grep -oE 'ProcessRecord\{[0-9a-f]+ [0-9]+:[^/]+/' | sed -E 's/.* ([0-9]+:[^/]+)\/$/\1/' | grep -v ":system$" | sort -u; }
  ampid() { ampids | sed -n "s/^\([0-9]*\):$1\$/\1/p" | head -1; }
  registered() { local i m a; for i in $(seq 75); do a=$(ampids); m=; for e in $a; do [[ " $(held $2)" = *" ${e%%:*} "* ]] || m="$m $e"; done; [ -z "$m" ] && [ -n "$a" ] && break; sleep 0.2; done
    echo "registered $1: processes $(echo "$a" | wc -w) missing$([ -z "$m" ] && echo " none" || echo "$m")" >> $O/lmkd.txt; }
  lines() { cat $AHL_LOG/$1.log.1 $AHL_LOG/$1.log 2>/dev/null | grep -a 'NSP ' | sed 's/.*NSP /NSP /'; }   # an app's lines (its log)
  : > $O/lmkd.txt
  BP=$(broker); for i in $(seq 100); do LP=$(lmkd); [ -n "$LP" ] && [ $(triggers $LP) -ge 1 ] && break; sleep 0.1; done
  NS=$(readlink /proc/$BP/ns/pid)
  echo "start: lmkd ${LP:-none} broker $BP pidns $NS same-pidns $([ "$(readlink /proc/$LP/ns/pid)" = "$NS" ] && echo yes || echo no) socket $([ -S /dev/socket/lmkd ] && echo yes || echo no)" >> $O/lmkd.txt
  echo "triggers: lmkd $(triggers $LP) broker $(triggers $BP)" >> $O/lmkd.txt
  for i in $(seq 100); do [ -n "$(env -i /system/bin/getprop persist.sys.lmk.reportkills)" ] && break; sleep 0.1; done
  echo "properties: reportkills $(env -i /system/bin/getprop sys.lmk.reportkills) persist $(env -i /system/bin/getprop persist.sys.lmk.reportkills)" >> $O/lmkd.txt
  # keystore2's own property set from a native service's sandbox (ahl sandbox hal) of lmkd's domain and of none
  # (read in such a sandbox too: the broker's view, which is this script's, leaves the property out as AOSP's policy does for system_server)
  kc() { AHL_HAL_DOMAIN=u:r:keystore:s0 timeout 60 /app/ahl/own/bin/ahl sandbox hal /dev/socket/hal-lmkd.sock 1069 /system/bin/getprop keystore.crash_count 2> /dev/null; }
  for i in $(seq 25); do KC=$(kc); [ -n "$KC" ] && break; sleep 0.2; done
  for d in u:r:lmkd:s0 none; do ( [ $d = none ] && unset AHL_HAL_DOMAIN || export AHL_HAL_DOMAIN=$d
    timeout 60 /app/ahl/own/bin/ahl sandbox hal /dev/socket/hal-lmkd.sock 1069 /system/bin/setprop keystore.crash_count 77 ) > $O/setprop-${d//:/_}.txt 2>&1; done
  echo "propcheck: keystore ${KC:-none} after ${KC:+$(kc)}" >> $O/lmkd.txt
  grep -a 'ahl_property_area: \(permission denied\|invalid permissions\)' $AHL_LOG/device.log > $O/props-denied.txt
  # LowMemDetector's level after a process ended that it did not end itself: four system processes killed 3 s apart, level 0.6 s after each (0: normal) against the machine's stall growth
  tot() { sed -n 's/^some .*total=//p' /proc/pressure/memory; }; T0=$(tot); LV=
  # (one that is still being started has the number 0 there: to kill that would be to kill this script and the world with it)
  for k in 1 2 3 4; do for i in $(seq 50); do p=$(dumpsys activity processes | grep -oE 'ProcessRecord\{[0-9a-f]+ [1-9][0-9]*:[^/ ]+/u0a[0-9]+' | sed 's/.* \([0-9]*\):.*/\1/' | head -1); [ -n "$p" ] && break; sleep 0.1; done
    kill -KILL ${p:?no process of an app}; sleep 0.6
    LV="$LV$(dumpsys activity -a processes | sed -n 's/.* mLastMemoryLevel=\([0-9]*\) .*/\1/p' | head -1)"; sleep 2.4; done
  echo "levels: after-kills ${LV:-none} stall-us $(( $(tot) - T0 ))" >> $O/lmkd.txt
  dumpsys activity lmk > $O/lmk-1.txt 2>&1
  for a in hello isoapp; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  sh activity start-activity -W -n $P/.Main > $O/start-hello.txt 2>&1
  sh activity start-activity -W -n $A/$N --es step reach --ei port 9 --es abstract ahl-lmkd-none \
    --es paths "lmkd=/dev/socket/lmkd,lmkd-world=$AHL_RUN/device/socket/lmkd,lmkd-own=${AHL_VIEW}init-lmkd/lmkd,props=/dev/socket/property_service,props-world=$AHL_RUN/device/socket/property_service,props-hal=${AHL_VIEW}propsv/property_service" > $O/start-isoapp.txt 2>&1
  for i in $(seq 300); do lines $A | grep -q "^NSP done reach $A\$" && break; sleep 0.1; done
  lines $A | grep '^NSP t reach:lmkd' > $O/reach.txt; lines $A | grep '^NSP t reach:props' > $O/reach-props.txt
  registered first $LP
  PH=$(ampid $P); dumpsys activity processes > $O/am-1.txt 2>&1
  echo "hello: pid ${PH:-none} held $(held $LP | tr ' ' '\n' | grep -cx "$PH") adj-of-system $(grep -A60 "ProcessRecord{[0-9a-f]* $PH:$P/" $O/am-1.txt | grep -m1 'oom adj:' | grep -oE ' set=-?[0-9]+' | tr -d ' ') kernel-adj $(cat /proc/$PH/oom_score_adj) file-owner $(stat -c %u /proc/$PH/oom_score_adj) own-uid $(id -u)" >> $O/lmkd.txt
  sleep 10; dumpsys activity lmk > $O/lmk-2.txt 2>&1
  grep -a "$LP .* lowmemorykiller: Kill " $O/logcat.txt > $O/kills.txt
  echo "quiet: hello $([ -n "$PH" ] && [ -e /proc/$PH ] && echo alive || echo gone) isoapp $([ -n "$(ampid $A)" ] && echo alive || echo gone) counted $(sed -n 's/^ *Total number of kills: //p' $O/lmk-2.txt) logged $(grep -c . $O/kills.txt)" >> $O/lmkd.txt
  kill -KILL $LP; for i in $(seq 300); do LP2=$(lmkd); [ -n "$LP2" ] && [ "$LP2" != "$LP" ] && [ $(triggers $LP2) -ge 1 ] && break; sleep 0.1; done
  echo "restart: lmkd ${LP2:-none} before $LP triggers $(triggers $LP2)" >> $O/lmkd.txt
  dumpsys activity lmk > $O/lmk-3.txt 2>&1
  sh activity start-activity -W -n $P/.Main >> $O/start-hello.txt 2>&1; PH=$(ampid $P)
  for i in $(seq 50); do [[ " $(held $LP2)" = *" $PH "* ]] && break; sleep 0.1; done
  echo "again: hello ${PH:-none} held $(held $LP2 | tr ' ' '\n' | grep -cx "$PH")" >> $O/lmkd.txt
  sh activity force-stop $P >> $O/start-hello.txt 2>&1
  for i in $(seq 50); do [[ " $(held $LP2)" = *" $PH "* ]] || break; sleep 0.1; done
  echo "stopped: hello ${PH:-none} held $(held $LP2 | tr ' ' '\n' | grep -cx "$PH")" >> $O/lmkd.txt
  touch $O/in-done
  exit 0
fi

if [ "$mode" = check ]; then
  O=$2; ok=0; L=$O/logcat.txt
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  f() { sed -n "s/^$1: //p" $O/lmkd.txt | grep -oE "(^| )$2 [^ ]+" | head -1 | sed "s/^ *$2 //"; }   # LINE KEY: the value after KEY in "LINE: ..."
  cat $O/lmkd.txt >> $O/summary.txt
  chk "lmkd runs as init's service of lmkd.rc in its domain, with psi monitors" "grep -q 'hals: started lmkd (/system/bin/lmkd) as uid 1069 in u:r:lmkd:s0' $O/broker.log && grep -aq 'lowmemorykiller: Using psi monitors for memory pressure detection' $L"
  chk "lmkd is in the world's pid namespace, its socket is the world's /dev/socket/lmkd" "[ '$(f start same-pidns)' = yes ] && [ '$(f start socket)' = yes ]"
  chk "lmkd has its trigger on the machine's memory pressure, no error of libpsi" "[ '$(f triggers lmkd)' = 1 ] && ! grep -aqE 'libpsi *:.*(failed|No kernel psi)' $L"
  chk "LowMemDetector has its three triggers, registered without an error" "[ '$(f triggers broker)' = 3 ] && ! grep -aq 'Failed to register psi trigger' $L"
  chk "ActivityManagerService's memory level stays normal when processes end without memory pressure (no event of LowMemDetector's triggers without a stall behind it)" \
    "[ '$(f levels after-kills)' = 0000 ] || [ '$(f levels stall-us)' -ge 30000 ]"
  chk "lmkd says that it reports its kills, the system has it (isLowMemoryKillReportSupported)" "[ '$(f properties reportkills)' = 1 ] && [ '$(f properties persist)' = true ] && ! grep -aq 'Unable to set property \"sys.lmk' $L"
  chk "ActivityManagerService has lmkd's kill counts" "grep -q 'Total number of kills: [0-9]' $O/lmk-1.txt && [ -n '$(f quiet counted)' ] && [ '$(f quiet counted)' = '$(f quiet logged)' ]"
  chk "every process of the system is registered: lmkd holds its pidfd (hello's among them)" "grep -q '^registered first: processes [1-9][0-9]* missing none' $O/lmkd.txt && [ '$(f hello held)' = 1 ]"
  chk "lmkd refused no registration (an app's oom_score_adj is not its to open)" "! grep -aqE 'lowmemorykiller: (Failed to open /proc|pidfd_open for pid)' $L"
  chk "what lmkd has no right to is told once, not as an error: the kernel keeps the system's oom_score_adj (patch system/memory/lmkd oom-scores-without-privileges)" \
    "! grep -aq 'lowmemorykiller: Error writing /proc/[0-9]*/oom_score_adj' \$L && [ \$(grep -ac 'lowmemorykiller: No right to write /proc/[0-9]*/oom_score_adj' \$L) -ge 1 ]"
  chk "lmkd ends nothing unless the machine is short of memory" "! grep -avE 'reason: .*(watermark is breached|low on swap|thrashing|direct reclaim|filecache is low)' $O/kills.txt | grep -q . && { [ -s $O/kills.txt ] || [ '$(f quiet hello) $(f quiet isoapp)' = 'alive alive' ]; }"
  chk "an app reaches lmkd's socket by none of its paths: ENOENT" "[ \$(grep -c . $O/reach.txt) = 6 ] && ! grep -qv '=e2\$' $O/reach.txt"
  chk "a native service sets what its domain may: keystore2 keystore.crash_count, through the property service" "[ '$(f propcheck keystore)' != none ] && ! grep -a 'Unable to set property \"keystore.crash_count\"' $L | grep -vq 'to \"77\"'"
  chk "a native service's sandbox whose domain may not set the property (lmkd's) and one without a domain: refused by the property service, the value stays" \
    "grep -q \"permission denied to set 'keystore.crash_count' (u:object_r:keystore_diagnostics_prop:s0) from .* (u:r:lmkd:s0)\$\" $O/props-denied.txt && grep -q \"permission denied to set 'keystore.crash_count' (u:object_r:keystore_diagnostics_prop:s0) from .* (no context)\$\" $O/props-denied.txt && [ '$(f propcheck after)' = '$(f propcheck keystore)' ]"
  sed 's/^/denied: /' $O/props-denied.txt >> $O/summary.txt   # every refusal of the property service until then (recorded)
  chk "an app reaches the property service's socket by none of its paths: ENOENT" "[ \$(grep -c . $O/reach-props.txt) = 6 ] && ! grep -qv '=e2\$' $O/reach-props.txt"
  chk "lmkd killed: started again, the system talks to it and registers a process whose oom adj changes" "[ -n '$(f restart lmkd)' ] && [ '$(f restart lmkd)' != none ] && [ '$(f restart triggers)' = 1 ] && grep -q 'Total number of kills: [0-9]' $O/lmk-3.txt && [ '$(f again hello)' != none ] && [ '$(f again held)' = 1 ]"
  chk "a process the system stopped is removed from lmkd's records" "[ '$(f stopped hello)' != none ] && [ '$(f stopped held)' = 0 ]"
  exit $ok
fi

. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
WORLD_MAX_S=300 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/lmkd.sh in $O"
for i in $(seq 1500); do [ -e $O/in-done ] && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
NS=$(sed -n 's/^start: .* pidns \([^ ]*\) same-pidns .*/\1/p' $O/lmkd.txt)
world_stop
bash $B/lmkd.sh check $O || ok=1
chk "the world's end ends lmkd: no process of the world's pid namespace is left" "[ -n '$NS' ] && ! { for p in /proc/[0-9]*; do readlink \$p/ns/pid; done 2>/dev/null | grep -qxF '$NS'; }"
world_end
