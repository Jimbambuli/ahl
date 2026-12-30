#!/bin/bash
# Smoke test "lazyend": a lazy native service lives as long as it has clients, as on a device: artd registers with LazyServiceRegistrar, the broker's service manager counts its clients (ahl.ClientCallbacks) and artd unregisters and exits.
# Covers the first-start boot dexopt, artd restarting for an app's dexopt, artd in use never ended, an app may not register a client callback or unregister a service, and the allocator's Vulkan device (minigbm opens it, and SurfaceFlinger's, as an app opens, keeps it while one is and closes it 10 s after the last one).
# The test asks the broker's runtime for a collection each second (SIGUSR1) so that a proxy's release does not depend on when the heap next fills.
# usage: lazyend.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        lazyend.sh in OUTDIR      inside the world's sandbox, beside the broker
#        lazyend.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
P=io.github.jimbambuli.ahl.hello PM=io.github.jimbambuli.ahl.mod
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=$B
  exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 /app/ahl/own/bin/ahl sandbox am cmd cmd "$@"; }
  exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9   # a command's lock as ahl sandbox am holds it: the broker stays while no app runs (ahl.DeviceLife)
  n() { grep -c "$1" $O/broker.log; }   # lines of the broker's log
  artds() { for p in /proc/[0-9]*; do tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q '^/apex/com.android.art/bin/artd' && echo $p; done | wc -l; }   # artd's processes
  broker() { for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in */system/bin/app_process64) tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo ${p#/proc/};; esac; done | head -1; }
  BP=$(broker)
  up() { local i; for i in $(seq 100); do [ $(artds) -ge 1 ] && break; sleep 0.1; done; artds; }   # artd's processes once it runs (10 s)
  # ended N [S]: artd's Nth end within S seconds (default 60; the broker reaped its sandbox)
  ended() { local t0=$(date +%s) i; for i in $(seq $(( ${2:-60} * 10 ))); do [ $(n 'hals: artd exited') -ge $1 ] && break; [ $(( i % 10 )) = 0 ] && kill -USR1 $BP 2>/dev/null; sleep 0.1; done
    echo "end $1: exited $(n 'hals: artd exited') unregistered $(n 'servicemanager: unregistering artd') after $(( $(date +%s) - t0 )) s, processes $(artds), init.svc.artd $(env -i /system/bin/getprop init.svc.artd)" >> $O/lazy.txt; }
  : > $O/lazy.txt
  for i in $(seq 600); do [ $(n 'hals: started artd') -ge 1 ] && break; sleep 0.1; done   # the boot dexopt of the world's first start
  echo "boot: started $(n 'hals: started artd') processes $(up)" >> $O/lazy.txt
  ended 1 180   # after the boot dexopt
  sh package install -S $(stat -c %s $K/hello.apk) < $K/hello.apk > $O/install-hello.txt 2>&1
  echo "install: started $(n 'hals: started artd') processes $(up)" >> $O/lazy.txt
  find $AHL_REG -path "*/$P-*/oat/*" -type f -printf '%P %s\n' 2>/dev/null | sort > $O/oat-hello.txt
  ended 2
  t0=$(date +%s); c=0; s=0; d0=$(n "notifying artd they don't")
  while [ $(( $(date +%s) - t0 )) -lt 30 ]; do c=$((c + 1)); kill -USR1 $BP
    sh package compile -m speed -f $P > $O/compile.txt 2>&1; grep -q '^Success' $O/compile.txt && s=$((s + 1)); cat $O/compile.txt >> $O/compiles.txt; done
  echo "use: $(( $(date +%s) - t0 )) s compiles $c successful $s started $(n 'hals: started artd') exited $(n 'hals: artd exited') told no clients $(( $(n "notifying artd they don't") - d0 )) processes $(artds)" >> $O/lazy.txt
  ended 3
  sh package install -S $(stat -c %s $K/mod.apk) < $K/mod.apk > $O/install-mod.txt 2>&1
  sh activity start-activity -W -n $PM/.Main --es url lazy > $O/start-mod.txt 2>&1
  for i in $(seq 300); do grep -qs 'MOD lazy done' $AHL_LOG/$PM.log && break; sleep 0.1; done
  grep -a 'MOD lazy ' $AHL_LOG/$PM.log | sed 's/.*MOD lazy /lazy /' > $O/app-lazy.txt
  AP=$(grep -a 'minigbm:.*\( strides\? \)' $O/logcat.txt | awk '{print $3; exit}')   # the allocator: it alone lays out buffers
  mg() { grep -a "minigbm:.*$1" $O/logcat.txt | awk -v p=$AP '$3 == p {n++} END {print n + 0}'; }
  closed() { local i; for i in $(seq 300); do [ $(mg 'closed: not used') -ge $(mg 'opened in') ] && break; sleep 0.1; done   # within 30 s
    [ $(mg 'closed: not used') = $(mg 'opened in') ] && echo yes || echo no; }
  sh activity start-activity -W -n $P/.Main > $O/start-hello.txt 2>&1
  TK=$(timeout 60 /app/ahl/own/bin/ahl sandbox am cmd dumpsys activity activities | grep -oE "#[0-9]+ type=standard A=[0-9]+:$P" | head -1 | cut -d' ' -f1 | tr -d '#')
  sleep 25; a="idle with an app: open $(( $(mg 'opened in') - $(mg 'closed: not used') ))"; o=$(mg 'opened in')
  sh activity task resize $TK 0 0 517 389 > $O/resize.txt 2>&1
  for i in $(seq 100); do [ $(mg ' 517x389 in .* strides\? ') -ge 1 ] && break; sleep 0.1; done
  a="$a, a new size: layouts $(mg ' 517x389 in .* strides\? ') opened $(( $(mg 'opened in') - o ))"
  sh activity task resize $TK 0 0 600 400 >> $O/resize.txt 2>&1; sh input keyevent HOME >> $O/resize.txt 2>&1; sleep 25   # (behind the home task: minimized)
  a="$a, minimized: open $(( $(mg 'opened in') - $(mg 'closed: not used') ))"
  for t in $(timeout 60 /app/ahl/own/bin/ahl sandbox am cmd dumpsys activity activities | grep -oE '#[0-9]+ type=standard' | tr -dc '0-9\n' | sort -u); do sh activity stack remove $t >> $O/resize.txt 2>&1; done
  echo "alloc: $a, without apps closed $(closed)" >> $O/lazy.txt
  for i in $(seq 300); do [ $(grep -ac 'minigbm:.*closed: not used' $O/logcat.txt) -ge $(grep -ac 'minigbm:.*opened in' $O/logcat.txt) ] && break; sleep 0.1; done   # (SurfaceFlinger's too)
  k=$(wc -l < $O/logcat.txt); sh activity start-activity -W -n $P/.Main > $O/start-again.txt 2>&1; sleep 1
  tail -n +$((k + 1)) $O/logcat.txt | awk -v a=$AP '/minigbm:.*is open for an app/ {if ($3 == a) x = 1; else y = 1} /minigbm:.*opened in/ {n++}
    END {print "again: opened " n + 0 ", for the app: the allocator " x + 0 " SurfaceFlinger " y + 0}' >> $O/lazy.txt
  : > $O/in-done; exit 0
fi

if [ "$mode" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  line() { grep "^$1" $O/lazy.txt; }
  chk "the boot dexopt of the world's first start starts artd, the lazy service (interface aidl artd)" "line 'boot: started 1 processes [1-9]' > /dev/null && grep -aq 'Starting boot dexopt for reason first-boot' $O/logcat.txt"
  chk "artd's service is added as a native service's (the broker names no refusal of it: it is no HAL's instance)" "grep -q 'servicemanager: .*artd' $O/broker.log && ! grep -q 'artd not added' $O/broker.log && ! grep -q 'hals: .* not added from uid .*: not declared' $O/broker.log"
  chk "artd registers its client callback and hears of its client (LazyServiceRegistrar, the broker's service manager)" "grep -q 'servicemanager: notifying artd they do (previously: don.t) have clients' $O/broker.log"
  chk "without a client it hears so at the service manager's interval, unregisters and exits; its sandbox ends, init.svc.artd is stopped" "line 'end 1: exited 1 unregistered 1 after [0-9]* s, processes 0, init.svc.artd stopped' > /dev/null && grep -q 'servicemanager: notifying artd they don.t (previously: do) have clients when we now have no record of a client' $O/broker.log"
  chk "an app installed: artd starts again, its dexopt succeeds (the code next to the APK)" "line 'install: started 2 ' > /dev/null && grep -q '^Success' $O/install-hello.txt && grep -qE '/oat/(x86_64|arm64)/base.odex [1-9]' $O/oat-hello.txt"
  chk "... and ends again" "line 'end 2: exited 2 unregistered 2 after [0-9]* s, processes 0, init.svc.artd stopped' > /dev/null"
  chk "artd in use (an app compiled again and again for 30 s) is not ended: every dexopt succeeds, the same artd, never told that it has no client" "line 'use: ' | grep -qE '^use: [0-9]+ s compiles ([0-9]+) successful \\1 started 3 exited 2 told no clients 0 processes [1-9]' && ! line 'use: ' | grep -q 'compiles 0 '"
  chk "... and ends after its last use" "line 'end 3: exited 3 unregistered 3 after [0-9]* s, processes 0, init.svc.artd stopped' > /dev/null"
  chk "no dexopt failed, artd never died with a client" "! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt)' $O/logcat.txt && ! grep -q 'servicemanager: artd was removed when there are clients\|servicemanager: service artd died' $O/broker.log"
  chk "an app may neither register a client callback nor unregister a service: SecurityException, for a service it finds and one it does not" "[ \"\$(cat $O/app-lazy.txt)\" = 'lazy activity found true register SecurityException unregister SecurityException
lazy artd found false register SecurityException unregister SecurityException
lazy done' ]"
  chk "the allocator's Vulkan device stays open while an app is, also a minimized one: a new size does not open it; without apps it closes" "line 'alloc: idle with an app: open 1, a new size: layouts [1-9][0-9]* opened 0, minimized: open 1, without apps closed yes' > /dev/null"
  chk "an app opens: the allocator's device and SurfaceFlinger's open at once, not with the app's first buffer" "line 'again: opened 2, for the app: the allocator 1 SurfaceFlinger 1\$' > /dev/null"
  sed 's/^/info /' $O/lazy.txt >> $O/summary.txt
  exit $ok
fi

. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
WORLD_MAX_S=420 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/lazyend.sh in $O"
for i in $(seq 4000); do [ -e $O/in-done ] && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
world_stop
bash $B/lazyend.sh check $O || ok=1
world_end
