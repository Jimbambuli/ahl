#!/bin/bash
# Smoke test "lazyend": a lazy native service lives as long as it has clients, as on a device (AHL 8.3 §4, §6.4). ART's artd
# registers with libbinder's LazyServiceRegistrar; the broker's service manager counts its clients as servicemanager does
# (ahl.ClientCallbacks: registerClientCallback, the 5 s interval, tryUnregisterService), and artd unregisters and exits:
#  - the world's first start: the boot dexopt starts artd (interface aidl artd); ART Service drops it 15 s after its last use
#    (ArtdRefCache), the broker's next collection frees its proxy, artd hears that it has no client, unregisters and exits,
#    its sandbox with it; init's state of it is "stopped";
#  - an app installed: artd starts again for its dexopt, which succeeds; then it ends again;
#  - artd in use is not ended: an app compiled again and again for longer than ART Service's 15 s and five of the service
#    manager's intervals, every time with success, by the same artd, which is never told that it has no client;
#  - an app may neither register a client callback nor unregister a service (modtest's step lazy): SecurityException.
# And the allocator's Vulkan device (AHL 8.3 §6.4: HALs and render servers as needed): minigbm's udmabuf backend asks the
# process's Vulkan driver for the layout of each new buffer size (aosp/patches external-minigbm-0001) and closes the device
# 10 s after the last query, with it the connection to its render server; a window of a new size (hello's task resized)
# opens it again for that layout, and it closes again.
# A proxy of the broker's Java code goes with a collection, as the system server's on a device, where artd likewise lives
# until the system server's next one; the test asks the broker's runtime for one each second while it waits for an end
# (SIGUSR1, ART's signal for a collection), so that it does not depend on when the world next fills its heap.
# usage: lazyend.sh TREE OUTDIR    natively (the part): the world as apk-starter's sandbox (world.sh), the steps in it
#        lazyend.sh in OUTDIR      inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case lazyend);
#                                  env LAZYEND_APKS: the directory of the test apps (default: the tree's broker/)
#        lazyend.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
P=io.github.jimbambuli.ahl.hello PM=io.github.jimbambuli.ahl.mod
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${LAZYEND_APKS:-$B}
  exec > $O/in.txt 2>&1
  for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; sleep 0.1; done
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  exec 9> $AHL_RUN/cmd.lock; flock -s 9   # a command's lock as box.sh am holds it: the broker stays while no app runs (ahl.DeviceLife)
  n() { grep -c "$1" $O/broker.log; }   # lines of the broker's log
  artds() { for p in /proc/[0-9]*; do tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q '^/apex/com.android.art/bin/artd' && echo $p; done | wc -l; }   # artd's processes
  broker() { for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in */system/bin/app_process64) tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo ${p#/proc/};; esac; done | head -1; }
  BP=$(broker)
  up() { local i; for i in $(seq 100); do [ $(artds) -ge 1 ] && break; sleep 0.1; done; artds; }   # artd's processes once it runs (10 s)
  # ended N [S]: artd's Nth end within S seconds (default 60; its sandbox has ended: the broker reaped it); a collection of the broker asked for each second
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
  # in use for 30 s: no end, though a collection is asked for each second as above
  t0=$(date +%s); c=0; s=0; d0=$(n "notifying artd they don't")
  while [ $(( $(date +%s) - t0 )) -lt 30 ]; do c=$((c + 1)); kill -USR1 $BP
    sh package compile -m speed -f $P > $O/compile.txt 2>&1; grep -q '^Success' $O/compile.txt && s=$((s + 1)); cat $O/compile.txt >> $O/compiles.txt; done
  echo "use: $(( $(date +%s) - t0 )) s compiles $c successful $s started $(n 'hals: started artd') exited $(n 'hals: artd exited') told no clients $(( $(n "notifying artd they don't") - d0 )) processes $(artds)" >> $O/lazy.txt
  ended 3
  sh package install -S $(stat -c %s $K/mod.apk) < $K/mod.apk > $O/install-mod.txt 2>&1
  sh activity start-activity -W -n $PM/.Main --es url lazy > $O/start-mod.txt 2>&1
  for i in $(seq 300); do grep -qs 'MOD lazy done' $AHL_LOG/$PM.log && break; sleep 0.1; done
  grep -a 'MOD lazy ' $AHL_LOG/$PM.log | sed 's/.*MOD lazy /lazy /' > $O/app-lazy.txt
  # the allocator's Vulkan device: the lines of minigbm in the world's logcat
  mg() { grep -ac "minigbm:.*$1" $O/logcat.txt; }
  closed() { local i; for i in $(seq 300); do [ $(mg 'closed: no layout asked') -ge $(mg 'linear layouts from') ] && break; sleep 0.1; done   # within 30 s
    [ $(mg 'closed: no layout asked') = $(mg 'linear layouts from') ] && echo yes || echo no; }
  sh activity start-activity -W -n $P/.Main > $O/start-hello.txt 2>&1
  TK=$(timeout 60 bash $B/box.sh am cmd dumpsys activity activities | grep -oE "#[0-9]+ type=standard A=[0-9]+:$P" | head -1 | cut -d' ' -f1 | tr -d '#')
  a="idle closed $(closed)"; o=$(mg 'linear layouts from')
  sh activity task resize $TK 0 0 517 389 > $O/resize.txt 2>&1
  for i in $(seq 100); do [ $(mg ' 517x389 in .* strides ') -ge 1 ] && break; sleep 0.1; done
  echo "alloc: $a, a new size: layouts $(mg ' 517x389 in .* strides ') opened $(( $(mg 'linear layouts from') - o )), closed again $(closed)" >> $O/lazy.txt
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
  chk "an app installed: artd starts again, its dexopt succeeds (the code next to the APK)" "line 'install: started 2 ' > /dev/null && grep -q '^Success' $O/install-hello.txt && grep -q '/oat/x86_64/base.odex [1-9]' $O/oat-hello.txt"
  chk "... and ends again" "line 'end 2: exited 2 unregistered 2 after [0-9]* s, processes 0, init.svc.artd stopped' > /dev/null"
  chk "artd in use (an app compiled again and again for 30 s) is not ended: every dexopt succeeds, the same artd, never told that it has no client" "line 'use: ' | grep -qE '^use: [0-9]+ s compiles ([0-9]+) successful \\1 started 3 exited 2 told no clients 0 processes [1-9]' && ! line 'use: ' | grep -q 'compiles 0 '"
  chk "... and ends after its last use" "line 'end 3: exited 3 unregistered 3 after [0-9]* s, processes 0, init.svc.artd stopped' > /dev/null"
  chk "no dexopt failed, artd never died with a client" "! grep -aqE 'ArtService: (Unexpected package-level exception|Failed to dexopt)' $O/logcat.txt && ! grep -q 'servicemanager: artd was removed when there are clients\|servicemanager: service artd died' $O/broker.log"
  chk "an app may neither register a client callback nor unregister a service: SecurityException, for a service it finds and one it does not" "[ \"\$(cat $O/app-lazy.txt)\" = 'lazy activity found true register SecurityException unregister SecurityException
lazy artd found false register SecurityException unregister SecurityException
lazy done' ]"
  chk "the allocator's Vulkan device is closed when no layout was asked for 10 s; a window of a new size opens it once for its layout, and it closes again" "line 'alloc: idle closed yes, a new size: layouts 1 opened 1, closed again yes' > /dev/null && grep -aq 'minigbm:.*linear layouts from' $O/logcat.txt"
  sed 's/^/info /' $O/lazy.txt >> $O/summary.txt
  exit $ok
fi

# natively: the world as apk-starter's sandbox (world.sh), the steps inside it beside the broker
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
WORLD_MAX_S=420 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/lazyend.sh in $O"
for i in $(seq 4000); do [ -e $O/in-done ] && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
world_stop
bash $B/lazyend.sh check $O || ok=1
world_end
