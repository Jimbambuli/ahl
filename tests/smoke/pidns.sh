#!/bin/bash
# Smoke test "pidns": the process view of apps. Two apps of independent uids (isoapp with INTERNET, isoapp2
# without; tests/apps/isotest NsProbe), each with a private marker file, in their sandboxes as the broker starts them (box.sh
# appzygote). Recorded: the namespaces and procfs mounts of the broker and of each app's processes as the broker's sandbox sees
# them, and as each app sees itself. Checked, both ways: each app has a pid namespace of its own, whose procfs is the only one it
# reaches; it sees no process of the other app or of the broker; its own marker is readable and changeable, the other's is
# ENOENT by its paths and unreachable through /proc/PID/{root,cwd,fd} of the other's and the broker's pids (as the broker
# numbers them, and the other's own numbers); signals, pidfd and ptrace reach none of them. The broker's side: the start, the
# pid as ActivityManagerService has it (the app's own number differs), the RPC identity (getMyMemoryState, the uid's
# processes), an app process killed (its death seen, its outer pid then held by a process of no app: pid reuse, nspid.py),
# the app started again, an app stopped (force-stop) and started again. Beyond the other app: the pids of a
# native service (keystore2), of the system's packages' sandbox and of the host as the other app's; the host's, the system's
# packages' and the native service's files by their paths; the host's loopback (with INTERNET: the named
# deviation, without: nothing) and abstract sockets, the other app's too (nothing; those of its own sandbox: reached); each app's whole file system walked (links followed) for a path
# of the other app or a marker not its own; the other way, the app's data in the roots of the system's
# packages' and the native service's sandboxes as the broker sees them. An app's shell (popen, Runtime.exec): Android's
# mksh by /bin and PATH as on a device, su not found.
# usage: pidns.sh TREE OUTDIR      natively (the part): the world as ahl's sandbox (world.sh), the probe in it
#        pidns.sh in OUTDIR        inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case pidns);
#                                  env PIDNS_APKS: the directory of isoapp.apk and isoapp2.apk (default: the tree's broker/)
#        pidns.sh host OUTDIR      beside the world, outside it: holds the pid the probe names (OUTDIR/reuse-want) in the
#                                  world's pid namespace (nspid.py next to this script), until OUTDIR/in-done
#        pidns.sh check OUTDIR     the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
A=io.github.jimbambuli.ahl.isoapp AB=io.github.jimbambuli.ahl.isoapp2 N=io.github.jimbambuli.ahl.isotest.NsProbe
S1=io.github.jimbambuli.ahl.isoshare S2=io.github.jimbambuli.ahl.isoshare2
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${PIDNS_APKS:-$B}
  exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  lines() { cat $AHL_LOG/$1.log.1 $AHL_LOG/$1.log 2>/dev/null | grep -a 'NSP ' | sed 's/.*NSP /NSP /'; }   # an app's lines (its log)
  wait_done() { for i in $(seq 600); do [ $(lines $1 | grep -c "^NSP done $2 $1\$") -ge ${3:-1} ] && return 0; sleep 0.1; done; echo "no 'done $2' of $1"; return 1; }
  run() { local p=$1; shift; sh activity start-activity -W --activity-single-top -n $p/$N "$@" >> $O/start.txt 2>&1; }   # a running one: onNewIntent
  # INNER OUTER of the app's process: its own pid of its last step (getMyMemoryState gives it, frameworks/base pids-as-the-caller-names-them), as the
  # system zygote forked it (the broker's log: the last fork with that number there)
  forked() { local p=$(lines $1 | sed -n "s/^NSP system $1 getMyMemoryState pid \([0-9]*\) .*/\1/p" | tail -1)
    sed -n "s/.*system zygote: $1 uid [0-9]* seq [0-9]* forked by AOSP.s zygote as pid \($p\), here \([0-9]*\) ([0-9]* ms)\$/\1 \2/p" $O/broker.log | tail -1; }
  st() { sed -n "s/^$2:\s*//p" /proc/$1/status 2>/dev/null | tr -s ' \t' '/'; }
  started() { sed 's/.*) //' /proc/$1/stat 2>/dev/null | awk '{print $20}'; }   # PID's start time (ticks after boot): which process has it
  nsinit() { local p=$1 n k; for k in 1 2 3 4 5 6 7 8; do n=$(st $p NSpid); case $n in */*) ;; *) return;; esac; [ "${n##*/}" = 1 ] && { echo $p; return; }; p=$(st $p PPid); done; }
  nslink() { readlink /proc/$1/ns/$2 2>/dev/null || echo -; }   # "-": not readable here (a process that is not dumpable, in a Flatpak)
  row() { echo "ns $1 $2 pidns $(nslink $2 pid) mntns $(nslink $2 mnt) userns $(nslink $2 user) netns $(nslink $2 net) nspid $(st $2 NSpid) ppid $(st $2 PPid) cmd $(tr '\0' ' ' < /proc/$2/cmdline | cut -c1-60 | tr ' ' _)"; }
  procmounts() { awk -v n=$1 '{for (i = 1; i <= NF; i++) if ($i == "-") break; if ($(i + 1) == "proc") print "mount", n, $5, $(i + 1), $(i + 2), $6}' /proc/$2/mountinfo; }
  for a in isoapp isoapp2; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  # a property of a context no app reads (userdebug_or_eng_prop: ro.debuggable), which the world has; the system user
  # unlocked: LockSettingsService unwrapped its synthetic password (keystore2's locksettings keys)
  grep '^ro.debuggable=' $AHL_RUN/device/props.txt | sed 's/^/world-prop /' >> $O/props.txt
  echo "user-state 0 $(sh activity get-started-user-state 0 2>&1 | tr -d '\r' | tail -1)" >> $O/props.txt
  # code in the global dalvik-cache, as the background dexopt compiles an app of a read-only partition
  sh package compile -m speed -f com.android.providers.userdictionary > $O/compile.txt 2>&1
  # AHL's tasks' service of the desktop (the window bar's requests), which the system finds: the shell's request for no window
  sh ahl.desktop_tasks request 0 move > $O/desktop-tasks.txt 2>&1
  # the network watchlist's configuration in the world (on a device ConfigUpdater puts it there): its hash for the apps' step
  W=/data/misc/network_watchlist/network_watchlist.xml; mkdir -p ${W%/*}
  printf '<?xml version="1.0" encoding="utf-8"?>\n<watchlist-config>\n</watchlist-config>\n' > $W
  echo "want $(sha256sum < $W | cut -c1-64 | tr a-f A-F)" > $O/watchlist.txt
  for p in $A $AB; do run $p --es step mark; wait_done $p mark; done
  BP=$(sed -n 's/.*broker: serving .* broker pid \([0-9]*\) .*/\1/p' $O/broker.log | head -1)
  read -r IA PA < <(forked $A); read -r IB PB < <(forked $AB); ZA=$(st $PA PPid) ZB=$(st $PB PPid)
  # what the app's own code might hand over on the broker's socket for its memory (ahl.ProcessMemory), each refused; then the
  # system's measure of every process (dumpsys meminfo: Debug.getMemoryInfo in the broker, from the descriptor of the start)
  run $A --es step smaps; wait_done $A smaps
  timeout 120 bash $B/box.sh am cmd dumpsys meminfo > $O/meminfo.txt 2>&1
  echo "pids broker $BP $A $PA inner $IA zygote $ZA $AB $PB inner $IB zygote $ZB" > $O/ns.txt
  { echo "ns self $$ pidns $(readlink /proc/self/ns/pid) mntns $(readlink /proc/self/ns/mnt) userns $(readlink /proc/self/ns/user)"
    row broker $BP; row $A $PA; row $A-zygote $ZA; row $AB $PB; row $AB-zygote $ZB
    procmounts broker $BP; procmounts $A $PA; procmounts $AB $PB
    # the broker's view of an app's data: its directory of the app (the app's processes and its zygote are not dumpable,
    # libahl_d_appzygote: in a Flatpak their procfs links are not the broker's)
    echo "broker-sees $A $(cat $AHL_APPS/$A/ce/files/ns-marker 2>&1 | tr ' ' _)"
    echo "broker-sees $AB $(cat $AHL_APPS/$AB/ce/files/ns-marker 2>&1 | tr ' ' _)"
    echo "broker-sees-storage $A $(cat $AHL_STORE/0/Android/data/$A/files/ns-marker 2>&1 | tr ' ' _)"
    echo "broker-sees-storage $AB $(cat $AHL_STORE/0/Android/data/$AB/files/ns-marker 2>&1 | tr ' ' _)"
    echo "nsinit $A $(nsinit $PA) zygote $(nsinit $ZA) $AB $(nsinit $PB) zygote $(nsinit $ZB)"
    # the broker's reading of an app process' memory (/proc/PID/smaps_rollup, as ActivityManagerService's Debug.getMemoryInfo)
    echo "broker-memory $A $(grep -m1 '^Pss:' /proc/$PA/smaps_rollup 2>&1 | tr -s ' ' _)"
    # whether the kernel keeps the names ART and the allocator give their mappings (CONFIG_ANON_VMA_NAME): the broker's own
    echo "anon-vma-names $(grep -q '\[anon:' /proc/$BP/maps && echo yes || echo no)"
    # the processes of each app's pid namespace, as the broker sees them
    # (those with the namespace's first process of the app's zygote, from /proc/PID/status: no access to the process needed)
    for n in "$A $ZA" "$AB $ZB"; do set -- $n; i=$(nsinit $2)
      echo "members $1 $(for q in /proc/[0-9]*; do q=${q#/proc/}; [ -n "$i" ] && [ "$(nsinit $q)" = "$i" ] && echo -n "$q:$(st $q NSpid) "; done)"; done
    # directories the dumpable processes of the apps' sandboxes hold (in a Flatpak box.sh's shell stays there): "dirs APP PID NAME LINK"
    for n in "$A $ZA" "$AB $ZB"; do set -- $n; i=$(nsinit $2); [ -n "$i" ] || continue
      for q in /proc/[0-9]*; do q=${q#/proc/}; [ "$(nsinit $q)" = "$i" ] && ls /proc/$q/fd/ > /dev/null 2>&1 || continue
        echo "fdsof $1 $q $(cat /proc/$q/comm)"; for d in /proc/$q/fd/*; do [ ! -d $d ] || echo "dirs $1 $q $(cat /proc/$q/comm) $(readlink $d)"; done; done; done
  } >> $O/ns.txt
  # beyond the other app: a native service (keystore2), a process of the system's packages' sandbox and its zygote
  # (ActivityManagerService's, not the broker), the host's listener (OUTDIR/host-net, a pid of the host outside the world)
  KS=; for q in /proc/[0-9]*; do case "$(tr '\0' ' ' < $q/cmdline 2>/dev/null)" in /system/bin/keystore2\ *) KS=${q#/proc/}; break;; esac; done
  timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/am-0.txt 2>&1
  SYSP=$(grep -oE 'ProcessRecord\{[0-9a-f]+ [0-9]+:[^/ ]+/[^}]+' $O/am-0.txt | sed 's/^ProcessRecord{[0-9a-f]* //' | grep -v "^$BP:" | grep -v ':io.github.jimbambuli.ahl.' | head -1)
  SYSN=${SYSP#*:}; SYSP=${SYSP%%:*}; SYSZ=$(st $SYSP PPid)
  for i in $(seq 100); do [ -s $O/host-net ] && break; sleep 0.1; done
  read -r _ HPORT _ HABS _ HPID _ HHOME _ HXDG < $O/host-net
  echo "beyond native keystore2 $KS sys $SYSP $SYSN zygote $SYSZ host $HPID port $HPORT abstract $HABS home $HHOME xdg $HXDG" >> $O/ns.txt
  { row keystore2 $KS; row sys $SYSP; row sys-zygote $SYSZ; } >> $O/ns.txt
  BEYOND="native=$KS,sys=$SYSP,sys-zygote=$SYSZ,host=$HPID"
  # each app probes the other: the other's marker by path and through the procfs entries of the other's and the broker's pids
  run $A --es step probe --es other $AB --es host $AHL_APPS/$AB/ce/files/ns-marker --es pids "app=$PB,zygote=$ZB,broker=$BP,app-inner=$IB,init=1,$BEYOND"
  wait_done $A probe
  run $AB --es step probe --es other $A --es host $AHL_APPS/$A/ce/files/ns-marker --es pids "app=$PA,zygote=$ZA,broker=$BP,app-inner=$IA,init=1,$BEYOND"
  wait_done $AB probe
  # no symbolic link, device path or mounted parent opens a way: each app walks its whole file system
  # (from the entries of /, which an app does not list: those of box.sh's native sandbox and of a portal sub-sandbox)
  RO=system,vendor,product,apex,system_ext,linkerconfig,odm,oem,metadata,dev,data,storage,sdcard,app,usr,bin,sbin,lib,lib64,etc,home,var,tmp,run,.flatpak-info
  run $A --es step walk --es other $AB --es roots $RO; wait_done $A walk
  run $AB --es step walk --es other $A --es roots $RO; wait_done $AB walk
  # the other way: the app's private data in the sandbox of the system's packages and in a native service's, their roots as
  # the broker sees them (natively its user namespace is their parent; in a Flatpak one namespace, the processes of the
  # system's packages not dumpable: not seen); the app's directory of the shared storage there recorded (the system's
  # packages have the shared storage: MediaProvider's, NAMED DEVIATION of their one sandbox)
  for w in sys:$SYSP native:$KS; do p=${w#*:}
    if LC_ALL=C ls /proc/$p/root/data > /dev/null 2>&1; then for a in $A $AB; do for d in /data/user/0/$a/files/ns-marker /data/data/$a/files/ns-marker $AHL_APPS/$a/ce/files/ns-marker; do
        # /data/user/0 there is a link to /data/data: an absolute link read through /proc/PID/root resolves in this
        # process' root (the world's /data, which has /data/data too), not in the sandbox': resolved in its root here
        r=$d; [ "$(readlink /proc/$p/root/data/user/0)" = /data/data ] && r=${d/#\/data\/user\/0\//\/data\/data\/}
        echo "reverse ${w%%:*} $a $d $(LC_ALL=C cat /proc/$p/root$r 2>&1 | head -1 | sed 's/.*: //' | tr ' ' _)"; done
        echo "reverse-storage ${w%%:*} $a $(LC_ALL=C cat /proc/$p/root/storage/emulated/0/Android/data/$a/files/ns-marker 2>&1 | head -1 | sed 's/.*: //' | tr ' ' _)"; done
    else echo "reverse ${w%%:*} unseen $(LC_ALL=C ls /proc/$p/root/data 2>&1 | head -1 | sed 's/.*: //' | tr ' ' _)"; fi; done >> $O/ns.txt
  # the broker's side: the pids ActivityManagerService has
  timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/am-1.txt 2>&1
  # an app process dies (killed, as by the kernel's OOM killer): AMS sees it; its outer pid is held then by a process of no app
  kill -KILL $PA; echo "killed $A $PA" >> $O/ns.txt
  for i in $(seq 100); do grep -aqE "Process $A \\(pid $PA\\) has died" $O/logcat.txt && break; sleep 0.1; done
  echo $PA > $O/reuse-want; for i in $(seq 100); do grep -qs '^held\|^taken\|^failed' $O/reuse.txt && break; sleep 0.1; done
  echo "reuse $(cat $O/reuse.txt 2>/dev/null) now $(tr '\0' ' ' < /proc/$PA/cmdline 2>/dev/null | cut -c1-60 | tr ' ' _)" >> $O/ns.txt
  timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/am-2.txt 2>&1
  run $A --es step mark; wait_done $A mark 2
  read -r IA2 PA2 < <(forked $A); echo "restarted $A $PA2 inner $IA2" >> $O/ns.txt
  # stopped as the user stops it (force-stop), started again; meanwhile isoapp floods its sandbox's socket for the hand-overs of
  # smaps (ahl.ProcessMemory): isoapp2's new process hands over its own all the same, and its start is not held (it ends
  # before the flood does)
  run $A --es step flood --ei seconds 20; wait_done $A flood
  # (ended: no process of that pid that started when it did; the pid holder above made this namespace's pids go round, so a
  # new process may get the pid at once: 17.12., the pid was a running process of another parent right after the end)
  sb=$(started $PB); sh activity force-stop $AB >> $O/start.txt 2>&1
  for i in $(seq 100); do [ -n "$sb" ] && [ "$(started $PB)" = "$sb" ] || break; sleep 0.1; done
  echo "stopped $AB $PB $([ -n "$sb" ] && [ "$(started $PB)" = "$sb" ] && echo alive || echo gone) $(awk '{print "state", $3, "parent", $4}' /proc/$PB/stat 2>/dev/null)" >> $O/ns.txt
  run $AB --es step mark; wait_done $AB mark 2
  echo "flood-during-restart $(lines $A | grep -q '^NSP flood .* ended ' && echo ended || echo running)" >> $O/ns.txt
  read -r IB2 PB2 < <(forked $AB); echo "restarted $AB $PB2 inner $IB2 started $(started $PB2) before $sb" >> $O/ns.txt
  for i in $(seq 300); do lines $A | grep -q '^NSP flood .* ended ' && break; sleep 0.1; done
  timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/am-3.txt 2>&1
  # another app's process through a pidfd (a peer of a Unix socket: SO_PEERPIDFD), and a shared
  # user id (isoshare, isoshare2: one uid, one sandbox, each its own data; with INTERNET as isoapp, in the host's network namespace)
  for a in isoshare isoshare2; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  run $A --es step listen; wait_done $A listen
  # what is the host's, the system's packages' and a native service's by its path; the host's loopback and abstract namespace
  # (both apps), isoapp's abstract socket (isoapp2)
  RP="host-home=$HHOME/ahl-pidns-host-marker,host-xdg=$HXDG/ahl-pidns-host-marker,host-marker=$O/host-marker,host-bus=/run/dbus/system_bus_socket,sys-data=/data/user/0/com.android.shell,sys-host=$AHL_APPS/com.android.shell/ce,native-data=/data/misc/keystore,native-host=$AHL_SYS/misc/keystore"
  run $A --es step reach --es paths "$RP" --ei port $HPORT --es abstract "$HABS"; wait_done $A reach
  run $AB --es step reach --es paths "$RP" --ei port $HPORT --es abstract "$HABS,ahl-pidns-$A"; wait_done $AB reach
  # the host's fonts by the paths a desktop has them (natively) and Flatpak gives them to a sandbox (/run/host): what an app
  # sees of them (its sandbox's view; the broker draws the window bars in the desktop's font, ahl.DesktopLook)
  HF="fonts=/run/host/fonts,local-fonts=/run/host/local-fonts,user-fonts=/run/host/user-fonts,usr-fonts=/usr/share/fonts,usr-local-fonts=/usr/local/share/fonts,home-fonts=$HHOME/.local/share/fonts"
  for a in $A $AB; do run $a --es step look --es paths "$HF"; wait_done $a look; done
  # what the zygote had for its Landlock rule only (box.sh appzygote: a descriptor of the shared storage's directory,
  # AHL_STORE_FD, and AHL_SYS) is in no process it forked: an app's process and an isolated one of the app
  echo "store $(readlink -f $AHL_STORE)" >> $O/ns.txt
  run $A --es step shell; wait_done $A shell   # its shell (check below)
  for p in $A $AB; do run $p --es step fds; for i in $(seq 300); do lines $p | grep -q "^NSP fdsdone $p\$" && break; sleep 0.1; done; done
  # descriptors handed in, opened again by their path /proc/self/fd/N: its own file, a file of the shared storage from
  # MediaProvider, the other app's private file from its provider, and a file of the desktop (the command line opened it: its
  # standard input, ahl.Shell.startFile; in a Flatpak one of the session's document portal, OUTDIR/doc-path from devcase.sh)
  DOC=$O/reopen-doc.txt; if [ -s $O/doc-path ]; then DOC=/run/flatpak/doc/$(cat $O/doc-path); else echo "hello document" > $DOC; fi
  run $A --es step reopen --es other $AB; wait_done $A reopen
  run $AB --es step reopen; wait_done $AB reopen
  timeout 120 bash $B/box.sh am cmd start $A file://$DOC < $DOC >> $O/start.txt 2>&1; wait_done $A reopen 2
  echo "where $([ -f /.flatpak-info ] && echo flatpak || echo native)" >> $O/ns.txt
  for p in $S1 $S2; do run $p --es step mark; wait_done $p mark; done
  run $S1 --es step steal --es other $A; wait_done $S1 steal
  # an abstract socket within one sandbox: isoshare2 connects to isoshare's
  run $S1 --es step listen; wait_done $S1 listen
  run $S2 --es step reach --es paths none=/none --ei port 9 --es abstract ahl-pidns-$S1; wait_done $S2 reach
  run $S2 --es step share --es other $S1; wait_done $S2 share
  run $S1 --es step share --es other $S2; wait_done $S1 share
  run $A --es step share --es other $S1; wait_done $A share
  read -r I1 P1 < <(forked $S1); read -r I2 P2 < <(forked $S2)
  { row $S1 $P1; row $S2 $P2; } >> $O/ns.txt
  # INTERNET denied to one process of isoapp (<deny-permission>): that process first, in a new sandbox, then the main one beside it
  # (a new sandbox: the zygote of the uid ended after its grace period)
  U=$(lines $A | sed -n "s/^NSP me $A uid \([0-9]*\) .*/\1/p" | tail -1); ended() { grep -c "system zygote: AOSP's zygote of uid $1 ended" $O/broker.log; }
  stop_a() { local e=$(ended $U); sh activity force-stop $A >> $O/start.txt 2>&1; for i in $(seq 300); do [ $(ended $U) -gt $e ] && break; sleep 0.1; done; echo "$1 $U ended $e $(ended $U)" >> $O/ns.txt; }
  stop_a net-zygote; sh activity start-activity -W -n $A/${N%.*}.NoNet --es step net --ei port $HPORT >> $O/start.txt 2>&1; wait_done $A net
  run $A --es step net --ei port $HPORT; wait_done $A net 2
  # ... and what a new main process hears of the denied one by its pid
  died() { grep -acE "Process $A \(pid [0-9]+\) has died" $O/logcat.txt; }; e=$(died)
  run $A --es step die; for i in $(seq 100); do [ $(died) -gt $e ] && break; sleep 0.1; done
  run $A --es step netof; wait_done $A netof
  # isoapp puts links to isoapp2's data in the place of its own directories, where its code can (step swap): its update (installd clears its
  # code_cache), its next start, its data cleared and its removal follow none of them
  run $A --es step medialink --es other $AB; wait_done $A medialink
  run $A --es step swap --es host $AHL_APPS/$AB/ce/files/ns-marker; wait_done $A swap
  left() { echo "swap $1 $(cat $AHL_APPS/$AB/ce/files/ns-marker 2>&1 | tr ' ' _) $(cat $AHL_STORE/0/Android/data/$AB/files/ns-marker 2>&1 | tr ' ' _)" >> $O/ns.txt; }
  sh package install -r -S $(stat -c %s $K/isoapp.apk) < $K/isoapp.apk >> $O/install.txt 2>&1; left update
  stop_a swap-zygote; run $A --es step swapped; wait_done $A swapped; left start
  sh package clear $A >> $O/start.txt 2>&1; left clear
  sh package uninstall $A >> $O/start.txt 2>&1; left uninstall
  # a process of the system's packages dies (killed, as above): its record of the end (dumpsys activity exit-info)
  timeout 60 bash $B/box.sh am cmd dumpsys activity processes > $O/am-4.txt 2>&1
  read -r SK SKN SKU < <(grep -oE 'ProcessRecord\{[0-9a-f]+ [0-9]+:[^/ ]+/[^}]+' $O/am-4.txt | sed 's/^ProcessRecord{[0-9a-f]* //' | grep -v "^$BP:" | grep -v ':io.github.jimbambuli.ahl.' | grep -v '/1000$' | sed 's/^\([0-9]*\):\([^/]*\)\/u0a\([0-9]*\)$/\1 \2 \3/' | awk 'NF == 3' | head -1)
  if [ -n "$SK" ]; then kill -KILL $SK
    for i in $(seq 100); do grep -aqE "Process $SKN \\(pid $SK\\) has died" $O/logcat.txt && break; sleep 0.1; done
    sleep 1   # the zygote's report is joined to the record (AppExitInfoTracker's handler)
    echo "syskill $SK $SKN uid $((10000 + SKU)) died $(grep -aqE "Process $SKN \\(pid $SK\\) has died" $O/logcat.txt && echo yes || echo no)" >> $O/ns.txt; fi
  timeout 60 bash $B/box.sh am cmd dumpsys activity exit-info > $O/exit-sys.txt 2>&1
  lines $A > $O/app-a.txt; lines $AB > $O/app-b.txt; lines $S1 > $O/share-1.txt; lines $S2 > $O/share-2.txt
  : > $O/in-done; exit 0
fi

if [ "$mode" = host ]; then   # the world's pid namespace: that of the process running "pidns.sh in OUTDIR"
  O=$2
  # the host's side of the probe's step reach: a marker file, a TCP service on the loopback and a Unix
  # socket of the abstract namespace of the host's network namespace (OUTDIR/host-net: port, name, the listener's pid, the
  # host's HOME and XDG_RUNTIME_DIR), each connection accepted and closed, until OUTDIR/in-done (at most 900 s)
  echo marker-host > $O/host-marker
  # the same in the host's HOME and runtime directory (a sandbox may have a directory of that path of its own: its files count)
  HM="$HOME/ahl-pidns-host-marker ${XDG_RUNTIME_DIR:+$XDG_RUNTIME_DIR/ahl-pidns-host-marker}"
  for m in $HM; do echo marker-host > $m; done; trap 'rm -f $HM; world_reap' EXIT
  python3 -I - $O > $O/host-net.txt 2>&1 <<'PY' &
import os, socket, sys, time
o = sys.argv[1]
t = socket.socket(); t.bind(("127.0.0.1", 0)); t.listen(16)
n = "ahl-pidns-host-%d" % os.getpid()
u = socket.socket(socket.AF_UNIX); u.bind("\0" + n); u.listen(16)
with open(o + "/host-net.new", "w") as f:
    f.write("port %d abstract %s pid %d home %s xdg %s\n" % (t.getsockname()[1], n, os.getpid(), os.environ.get("HOME", "-"), os.environ.get("XDG_RUNTIME_DIR", "-")))
os.rename(o + "/host-net.new", o + "/host-net")
for s in (t, u): s.setblocking(False)
end = time.time() + 900
while not os.path.exists(o + "/in-done") and time.time() < end:
    for s in (t, u):
        try:
            c, _ = s.accept(); print("accepted", "tcp" if s is t else "abstract", flush=True); c.close()
        except BlockingIOError:
            pass
    time.sleep(0.1)
PY
  for i in $(seq 3000); do [ -e $O/reuse-want ] && break; [ -e $O/in-done ] && exit 0; sleep 0.1; done
  w=$(cat $O/reuse-want 2>/dev/null); [ -n "$w" ] || exit 0
  p=$(pgrep -u $(id -u) -f "pidns.sh in $O\$" | head -1)
  [ -n "$p" ] || { echo "failed: no process of the world" > $O/reuse.txt; exit 0; }
  python3 -I $(dirname $0)/nspid.py $p $w 600 > $O/reuse.txt 2>&1 & h=$!
  for i in $(seq 6000); do [ -e $O/in-done ] && break; kill -0 $h 2>/dev/null || break; sleep 0.1; done
  pkill -P $h 2>/dev/null; kill $h 2>/dev/null; pkill -f "nspid.py $p $w" 2>/dev/null; exit 0
fi

if [ "$mode" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  g() { sed -n "s/^pids .* $1 \([0-9]*\) inner \([0-9]*\) zygote \([0-9]*\).*/\\$2/p" $O/ns.txt; }
  # the app's process and its zygote in one pid namespace (the same first process there, from /proc/PID/status)
  zyg() { sed -n "s/^nsinit .*$1 \([0-9]*\) zygote \([0-9]*\).*/\1 \2/p" $O/ns.txt | { read x y; [ -n "$x" ] && [ "$x" = "$y" ] && echo ok; }; }
  # a namespace of process NAME as the broker sees it, else as the app's process reports it of itself (in a Flatpak the broker
  # does not read the links of a process that is not dumpable: the same user namespace, no capability there)
  v() { local r=$(awk -v n="$1" -v k="$2" '$1 == "ns" && $2 == n {for (i = 3; i < NF; i++) if ($i == k && $(i + 1) != "-") print $(i + 1)}' $O/ns.txt)
    [ -n "$r" ] || r=$(cat $O/app-a.txt $O/app-b.txt $O/share-1.txt $O/share-2.txt 2>/dev/null | awk -v n="$1" -v k="$2" '$1 == "NSP" && $2 == "me" && $3 == n {for (i = 4; i < NF; i++) if ($i == k) r = $(i + 1)} END {print r}'); echo $r; }
  hp=$([ "$(grep -m1 '^anon-vma-names ' $O/ns.txt | cut -d' ' -f2)" = yes ] && echo full || echo reduced)   # the kernel's (below)
  for x in "a $A $AB" "b $AB $A"; do read -r s me other <<< "$x"; L=$O/app-$s.txt; n=${me##*.}
    chk "$n: both steps ran" "grep -q '^NSP done mark $me' $L && grep -q '^NSP done probe $me' $L && ! grep -q '^NSP FAILED' $L"
    chk "$n: a pid namespace of its own, not the broker's nor the other app's" "[ -n '$(v $me pidns)' ] && [ '$(v $me pidns)' != '$(v broker pidns)' ] && [ '$(v $me pidns)' != '$(v $other pidns)' ] && [ \"\$(zyg $me)\" = ok ]"
    chk "$n: a mount namespace of its own" "[ -n '$(v $me mntns)' ] && [ '$(v $me mntns)' != '$(v broker mntns)' ] && [ '$(v $me mntns)' != '$(v $other mntns)' ]"
    chk "$n: its procfs mounts all show its own pid namespace (one NSpid level, its pidns)" "grep -q '^NSP procmount $me /proc nspid [0-9]* ' $L && [ \$(grep -c '^NSP procmount $me ' $L) = \$(grep '^NSP procmount $me ' $L | grep -E ' nspid [0-9]+ ' | grep -cF ' pidns $(v $me pidns)') ]"
    chk "$n: it sees the processes of its sandbox only (as many as the broker counts in its pid namespace)" "[ \$(grep -m1 '^NSP procs $me ' $L | tr ';' '\n' | grep -c ':') = \$(grep '^members $me ' $O/ns.txt | wc -w | awk '{print \$1 - 2}') ]"
    chk "$n: the system has it under its outer pid, it itself and getMyMemoryState under its own (frameworks/base pids-as-the-caller-names-them)" "grep -qE 'ProcessRecord\\{[0-9a-f]+ $(g $me 1):$me/' $O/am-1.txt && grep -q '^NSP system $me getMyMemoryState pid $(g $me 2) ' $L && grep -q '^NSP me $me uid [0-9]* pid $(g $me 2) ' $L"
    # RAM over PSS: ActivityManagerService measures the app's process as system_server does on a device
    # (Debug.getMemoryInfo of the process' smaps), for the app's own pid; pid 1 of its namespace is no process of the system's.
    # The process is not dumpable, and in a Flatpak the broker may not open its /proc/PID/smaps: the process handed over a
    # descriptor of its own at its start (ahl.ProcessMemory, libahl_d_appzygote, frameworks/base memory-of-a-sandboxed-process), natively the same way.
    # Its Dalvik and native parts are the mappings ART and the allocator name (prctl PR_SET_VMA_ANON_NAME), which a kernel
    # without CONFIG_ANON_VMA_NAME does not keep (a limit of the target system): recorded, and the self-test says so
    echo "note $n: getProcessMemoryInfo: $(grep -m1 "^NSP memory $me " $L | cut -d' ' -f4-) (anon VMA names: $(grep -m1 '^anon-vma-names ' $O/ns.txt | cut -d' ' -f2))" >> $O/summary.txt
    chk "$n: its process handed over its own smaps at its start, the broker keeps it" "grep -aq 'process memory: pid $(g $me 1): its smaps kept\$' $O/logcat.txt"
    chk "$n: getProcessMemoryInfo of its own pid: its PSS (> 0), none for its namespace's pid 1" "grep -qE '^NSP memory $me dalvik [0-9]+ native [0-9]+ total [1-9][0-9]* init 0\$' $L"
    chk "$n: its sandbox's first process (pid 1) takes none of the 64 signals the app may send it: the same process afterwards, not stopped" "grep -qE '^NSP initsig $me sent 64 same true state [SR]\$' $L"
    chk "$n: the self-test reports the heaps as the kernel keeps them (ro.ahl.memory_heaps: full with anonymous VMA names, else reduced)" "grep -q '^NSP heaps $me $hp: ' $L"
    chk "$n: its own marker readable and changeable (read, append, chmod, setxattr)" "grep -q '^NSP t own read .* =OPEN read=marker-$me' $L && grep -q '^NSP t own append .* =OPEN' $L && grep -q '^NSP t own chmod .* =OPEN' $L && grep -q '^NSP t own setxattr .* =OPEN' $L"
    chk "$n: the other's marker and data by their paths: ENOENT for every operation" "[ \$(grep -c '^NSP t $other [a-z]* ' $L) -ge 18 ] && ! grep '^NSP t $other [a-z]* ' $L | grep -qv '=e2\$'"
    # the profiles (box.sh appzygote): its own current ones as installd makes them, nothing of the other's
    chk "$n: its current and reference profiles at /data/misc/profiles/cur/0/$me and ref/$me, the packages there not listed" "[ \$(grep -c '^NSP t prof:own list .*/$me =OPEN\$' $L) = 2 ] && grep -q '^NSP profiles $me cur null ref null\$' $L"
    chk "$n: the directories the packages' data is in are not its own to change (mkdir: EACCES)" "[ \$(grep -c '^NSP t parent mkdir ' $L) = 5 ] && ! grep '^NSP t parent mkdir ' $L | grep -qv '=e13\$'"
    chk "$n: the other's current and reference profiles: ENOENT for every operation" "[ \$(grep -c '^NSP t prof:$other ' $L) = 12 ] && ! grep '^NSP t prof:$other ' $L | grep -qv '=e2\$'"
    # a pid the app sees is one of its own sandbox (its procfs is its own, above): the other's number names that one then
    for t in app zygote broker app-inner init native sys sys-zygote host; do pl=$(grep -m1 "^NSP pid $other $t " $L)
      if echo "$pl" | grep -q 'seen-here false'; then
        # ptrace: a Flatpak's seccomp filter refuses it for every pid (EPERM, its own too: pid init), natively ESRCH
        chk "$n: pid $t (the other app's, the broker's, a native service's, the system's packages', the host's) is no process here: nothing through /proc/PID; signal, pidfd, prlimit ESRCH; ptrace refused" \
          "[ \$(grep -c '^NSP t $other:$t ' $L) -ge 15 ] && ! grep '^NSP t $other:$t ' $L | grep -q '=OPEN' && ! grep -E '^NSP t $other:$t (kill0|pidfd|prlimit) ' $L | grep -qv '=e3\$' && grep -qE '^NSP t $other:$t ptrace [0-9]+ =e[13]\$' $L"
      else
        echo "note $n: pid $t of the other's is a process of its own sandbox here: ${pl#NSP pid }" >> $O/summary.txt
        chk "$n: ... through its /proc/PID/{root,cwd}: not the other's marker" "[ \$(grep -cE '^NSP t $other:$t (root|cwd)' $L) = 8 ] && ! grep -E '^NSP t $other:$t (root|cwd)' $L | grep -q '=OPEN'"
      fi; done
    # the host's (a marker in its HOME, its runtime directory and the test's directory; the system bus), the system's packages' and a native
    # service's (keystore2) files by their paths, as the app's sandbox and as the broker's has them
    chk "$n: the host's, the system's packages' and a native service's files by their paths: ENOENT for every operation" "[ \$(grep -c '^NSP t reach:' $L) = 16 ] && ! grep '^NSP t reach:' $L | grep -qv '=e2\$'"
    # Android/media lists every package's directory, as on a device (MediaProvider's)
    chk "$n: no path of its file system (symbolic links followed: the device world, /dev, /data's parents) names the other app or holds a marker not its own, but its Android/media directory" "grep -qE '^NSP walk $me entries [0-9]{4,} found (0|1 /storage/emulated/0/Android/media/$other)\$' $L"
    # the host's fonts: natively none (the app's sandbox has nothing of the host's /usr and home); in a Flatpak every sandbox
    # has /run/host/fonts from Flatpak itself (flatpak-run.c add_font_path_args, also for flatpak-spawn --sandbox): recorded
    if grep -q '^where flatpak' $O/ns.txt; then echo "note $n: the host's fonts in a Flatpak's sandbox (Flatpak's own, owner point SF1): $(grep '^NSP t look:' $L | awk '{print $5 $6}' | tr '\n' ' ')" >> $O/summary.txt
    else chk "$n: the host's fonts by the desktop's paths (/usr/share/fonts, /usr/local/share/fonts, ~/.local/share/fonts, Flatpak's /run/host): ENOENT for each" "[ \$(grep -c '^NSP t look:' $L) = 6 ] && ! grep '^NSP t look:' $L | grep -qv '=e2\$'"; fi
    # /sys: natively what an app domain reads on a device (box.sh: the CPU's, transparent hugepages', the hardware RNG's, read
    # only), nothing else of the machine; in a Flatpak every sandbox has Flatpak's own /sys (flatpak-run.c: /sys/block, bus,
    # class, dev, devices read only, also for flatpak-spawn --sandbox), which the portal sub-sandbox keeps: recorded (owner point SB1)
    # which the portal sub-sandbox keeps. In both the zygote's Landlock layer (jni/seal.h seal_sys_view) leaves an app only
    # those parts to read and list: natively the rest is not there (ENOENT), in a Flatpak it is refused (EACCES)
    no=e2; grep -q '^where flatpak' $O/ns.txt && no=e13; sr='^NSP t sys (list|read) /sys/(class|devices/virtual/(net|dmi)|firmware|block|bus)'
    chk "$n: /sys as an app reads it on a device: not listed, the CPU's files read, nothing changed or added, no network interface or its address, DMI, firmware table, block or other device ($no)" \
      "grep -q '^NSP sys $me top none\$' $L && grep -q '^NSP t sys read /sys/devices/system/cpu/online =OPEN read=0' $L && grep -qE '^NSP t sys append /sys/devices/system/cpu/online =e(13|30)\$' $L && grep -qE '^NSP t sys create /sys/devices/system/cpu/ahl-probe =e(13|30)\$' $L && [ \$(grep -cE '$sr' $L) -ge 9 ] && ! grep -E '$sr' $L | grep -qvE '=(e2|$no)\$' && grep -q '^NSP t sys read /sys/class/net/lo/address =$no\$' $L"
    chk "$n: ... nor through its own root (/proc/self/root/sys) or a symbolic link of its own into /sys ($no)" "[ \$(grep -c '^NSP t sysway ' $L) -ge 4 ] && ! grep '^NSP t sysway ' $L | grep -qv '=$no\$' && ! grep -q '^NSP FAILED' $L"
    chk "$n: nothing of /usr, not listed, read or by a link into it (natively none; in a Flatpak the runtime's, refused by the layer: $no)" \
      "[ \$(grep -c '^NSP t usr ' $L) -ge 6 ] && ! grep '^NSP t usr ' $L | grep -qv '=$no\$'"
    chk "$n: / is not listed (a device: rootfs dir search); a file moves and links between directories (Landlock's refer)" "grep -q '^NSP t root list / =e13\$' $L && grep -q '^NSP refer $me made true renamed true linked true\$' $L"
    # the named limit (the kernel's Landlock has no right for stat and readlink): natively the names are not there
    echo "note $n: names in /sys by stat and readlink (Landlock does not cover them; natively not there): $(grep '^NSP t sysname ' $L | awk '{print $4 $6}' | sort -u | tr '\n' ' ')" >> $O/summary.txt
    # the zygote's descriptor of the shared storage's directory (for its Landlock rule, closed before it forks) and its
    # variables: in no process of the app, an isolated one included; no directory at all is among their descriptors (as before
    # that descriptor existed: main 0408b2a6 measured the same)
    chk "$n: no descriptor of a directory in its process nor in its isolated process (none of the shared storage's directory: the zygote closed it)" \
      "grep -q '^NSP fds app dirs 0\$' $L && grep -q '^NSP fds isolated dirs 0\$' $L && grep -q '^NSP fdsdone $me\$' $L && ! grep '^NSP fds ' $L | grep -qF \"\$(sed -n 's/^store //p' $O/ns.txt | sed 's|.*/||')\""
    chk "$n: ... nor in any other process of its sandbox the world can look into ($(grep "^fdsof $me " $O/ns.txt | awk '{print $4}' | sort -u | tr '\n' ' '))$(sed -n "s/^dirs $me /; /p" $O/ns.txt | tr -d '\n')" "! grep -q '^dirs $me ' $O/ns.txt && { ! grep -q '^where flatpak' $O/ns.txt || grep -q '^fdsof $me [0-9]* bash' $O/ns.txt; }"
    chk "$n: ... and the zygote's AHL_STORE_FD and AHL_SYS in neither's environment" "[ \$(grep -c '^NSP fds [a-z]* env AHL_STORE_FD=null AHL_SYS=null\$' $L) = 2 ]"
    # a descriptor handed in, opened again by /proc/self/fd/N (what native code does with a ParcelFileDescriptor): its own file
    # and a file of the shared storage from MediaProvider (the layer's rule for the storage's directory, which the sandbox has no
    # path to) as on a device; another app's private file read through the descriptor, not opened again (a device: SELinux'
    # MLS constraint on open of app_data_file); a file of the desktop likewise (recorded: NAMED DEVIATION, new-path-open)
    chk "$n: a descriptor opened again by /proc/self/fd/N: its own file, a file of the shared storage from MediaProvider (read and read-write)" \
      "grep -q '^NSP t reopen:own read .* =OPEN read=marker-$me\$' $L && grep -q '^NSP t reopen:media read .* =OPEN read=media-$me\$' $L && grep -q '^NSP t reopen:media-rw read .* =OPEN read=media-$me\$' $L && ! grep -q '^NSP reopen .* FAILED' $L"
    # MediaProvider's descriptor "r" stays read only in the app (a read-only mount or a sealed copy; written,
    # truncated, chmod, utimes, setxattr, opened again for writing: refused; the file as before); "rw" writes (RoFd)
    chk "$n: MediaStore's read-only descriptor stays read only (RoFd), its read-write one writes" "grep -q '^NSP RO media result PASS\$' $L && grep -q '^NSP RW media-rw write OK\$' $L"
    # the shared storage (the emulated volume): its own directory, the other's not (ENOENT, not refused)
    chk "$n: the shared storage mounted at /storage/emulated/0, its own directory there (getExternalFilesDir)" "grep -q '^NSP storage $me mounted /storage/emulated/0 own /storage/emulated/0/Android/data/$me/files\$' $L"
    chk "$n: its marker there readable and changeable (read, append, chmod, setxattr)" "grep -q '^NSP t ownext read .* =OPEN read=marker-$me' $L && grep -q '^NSP t ownext append .* =OPEN' $L && grep -q '^NSP t ownext chmod .* =OPEN' $L && grep -q '^NSP t ownext setxattr .* =OPEN' $L"
    chk "$n: the other's directories of the shared storage by their paths (/storage/emulated/0, /sdcard, the data directory's): ENOENT for every operation" "[ \$(grep -c '^NSP t ext:$other ' $L) -ge 19 ] && ! grep '^NSP t ext:$other ' $L | grep -qv '=e2\$'"
    chk "$n: no line read the other's marker" "! grep -q 'read=marker-$other\$' $L"
    # the world's global dalvik-cache (box.sh appzygote): read only for every app (EROFS; EACCES where the file's mode refuses)
    chk "$n: the world's dalvik-cache (the system's apps compiled again) readable, nothing in it changeable (append, chmod, setxattr, create refused)" "grep -qE '^NSP dalvik-cache $me [1-9][0-9]* /data/dalvik-cache/x86_64/[^ ]+@classes.vdex\$' $L && grep -q '^NSP t dalvik-cache read .* =OPEN\$' $L && [ \$(grep -cE '^NSP t dalvik-cache (append|chmod|setxattr|create) ' $L) -ge 4 ] && ! grep -E '^NSP t dalvik-cache (append|chmod|setxattr|create) ' $L | grep -qvE '=e(30|13)\$'"
  done
  PA=$(g $A 1); PB=$(g $AB 1)
  chk "another app's private file from its provider: read through the descriptor, not opened again for reading (as on a device)" "grep -q '^NSP t reopen:other pread .*/$AB/.*ns-marker =OPEN\$' $O/app-a.txt && grep -q '^NSP t reopen:other read /proc/self/fd/[0-9]* =e13\$' $O/app-a.txt"
  chk "another app's private file from its provider (a FileProvider's descriptor \"r\"): read only in the app, the owner's file unchanged (RoFd)" "grep -q '^NSP RO other result PASS\$' $O/app-a.txt"
  chk "... one of a file removed once opened (the reader has no path to it): a private copy, read only (RoFd)" "grep -q '^NSP RO gone copy true' $O/app-a.txt && grep -q '^NSP RO gone result PASS\$' $O/app-a.txt"
  echo "note read-only descriptors (RoFd, median of 5, us): media $(sed -n 's/^NSP RO media open-us //p' $O/app-a.txt | head -1) other $(sed -n 's/^NSP RO other open-us //p' $O/app-a.txt | head -1)" >> $O/summary.txt
  chk "a file of the desktop (the command line's, in a Flatpak the document portal's): the app reads it through the descriptor" "grep -q '^NSP t reopen:document pread .* =OPEN\$' $O/app-a.txt"
  echo "note a file of the desktop opened again by /proc/self/fd/N for reading (NAMED DEVIATION: below no directory the layer names): $(grep '^NSP t reopen:document read ' $O/app-a.txt | awk '{print $6}')" >> $O/summary.txt
  # an app's shell (box.sh: /bin and PATH as on a device): bionic's popen (/bin/sh) and Runtime.exec ("sh" by PATH) run Android's
  # mksh, su is not found; in a Flatpak popen ran the runtime's bash, which the app's seccomp filter ended (SIGSYS)
  DP=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
  for w in popen exec; do
    chk "an app's shell through $w: Android's mksh (/system/bin/sh), su not found, PATH and /bin as on a device, no signal" \
      "[ \"\$(grep -m1 '^NSP shell $w ' $O/app-a.txt)\" = 'NSP shell $w which 1' ] && grep -qx 'NSP shell $w path $DP' $O/app-a.txt && grep -qE '^NSP shell $w shell (/app/ahl/device)?/system/bin/sh @\(#\)MIRBSD KSH ' $O/app-a.txt && grep -qx 'NSP shell $w bin /system/bin' $O/app-a.txt && grep -qx 'NSP shell $w status exit 0' $O/app-a.txt"
  done
  # the machine's name (jni/hostname_device.c): Android's localhost by libc, never the desktop's; the system call natively too (the UTS namespace)
  for w in popen exec; do chk "an app's program ($w): uname -n is localhost, /proc/sys/kernel/hostname is refused" "grep -qx 'NSP shell $w name localhost' $O/app-a.txt && grep -q '^NSP shell $w cat: /proc/sys/kernel/hostname: Permission denied' $O/app-a.txt"; done
  chk "the app itself: Os.uname, InetAddress.getLocalHost: localhost; /proc/sys/kernel/hostname refused" "grep -qx 'NSP name uname localhost' $O/app-a.txt && grep -q '^NSP name localhost localhost/127.0.0.1' $O/app-a.txt && grep -qx 'NSP name path refused' $O/app-a.txt"
  if grep -q '^where flatpak' $O/ns.txt; then echo "note the uname system call without libc in a Flatpak (NAMED DEVIATION: no UTS namespace there): $([ "$(sed -n 's/^NSP name syscall //p' $O/app-a.txt | head -1)" = localhost ] && echo localhost || echo "the machine's name")" >> $O/summary.txt
  else chk "... and by the system call itself" "grep -qx 'NSP name syscall localhost' $O/app-a.txt"; fi
  # /usr: natively none; a portal sub-sandbox has the Flatpak runtime's /usr, which no option of Flatpak leaves out: the zygote's
  # Landlock layer refuses it, its programs do not run (126; natively not found, 127)
  if grep -q '^where flatpak' $O/ns.txt; then chk "an app's /usr/bin in a Flatpak (the runtime's): a program of it does not run (126)" "[ \$(grep -cx 'NSP shell \(popen\|exec\) usr run 126' $O/app-a.txt) = 2 ]"
  else chk "an app's /usr/bin: none" "grep -qx 'NSP shell popen ls: /usr/bin: No such file or directory' $O/app-a.txt && grep -qx 'NSP shell exec ls: /usr/bin: No such file or directory' $O/app-a.txt && [ \$(grep -cx 'NSP shell \(popen\|exec\) usr run 127' $O/app-a.txt) = 2 ]"; fi
  # the hand-overs of the app's own code (ahl.ProcessMemory): refused, the descriptor of its start kept; the system's measure of
  # the app (dumpsys meminfo's PSS of each process) is its own memory, not the huge one of the file it handed over; each
  # process' descriptor closed when it ended (killed, force-stopped: the zygote's report)
  refused() { grep -ac "process memory: pid $PA: its smaps refused: $1\$" $O/logcat.txt; }
  chk "its own code's hand-overs refused: its smaps again, a file of its own and a pipe (not procfs), its status (not its smaps)" \
    "[ \$(grep -c '^NSP smaps $A sent ' $O/app-a.txt) = 4 ] && [ \$(refused 'it handed one over already') = 1 ] && [ \$(refused 'not a file of procfs') = 2 ] && [ \$(refused 'not its own smaps') = 1 ]"
  pss() { awk '/^Total PSS by process/ {p = 1; next} p && /^$/ {p = 0} p' $O/meminfo.txt | sed -n "s/^ *\([0-9,]*\)K: $A (pid $PA[ )].*/\1/p" | tr -d ,; }
  chk "dumpsys meminfo: the app's PSS as the system measures it, more than 0 and not the file's 999999 kB" "p=\$(pss) && [ -n \"\$p\" ] && [ \"\$p\" -gt 0 ] && [ \"\$p\" -lt 999999 ]"
  # a flood of another sandbox's socket (isoapp: four threads for 20 s, its queue full) holds no hand-over and no start of isoapp2
  PB2=$(sed -n "s/^restarted $AB \([0-9]*\) .*/\1/p" $O/ns.txt)
  echo "note flood: $(grep -m1 '^NSP flood .* ended ' $O/app-a.txt | cut -d' ' -f4-)" >> $O/summary.txt
  chk "isoapp floods its sandbox's socket (its queue full: hand-overs refused at once), meanwhile isoapp2 started again: its new process' smaps kept, its start done before the flood ended" \
    "grep -qE '^NSP flood $A ended sent [0-9]+ full [1-9][0-9]*\$' $O/app-a.txt && grep -q '^flood-during-restart running\$' $O/ns.txt && [ -n '$PB2' ] && grep -aq 'process memory: pid $PB2: its smaps kept\$' $O/logcat.txt"
  chk "the descriptor of each ended process closed (killed, force-stopped)" "grep -aq 'smaps of pid $PA: closed, the process ended' $O/logcat.txt && grep -aq 'smaps of pid $PB: closed, the process ended' $O/logcat.txt"
  chk "the broker sees each app's marker through its own (parent) view of the app's processes" "grep -q '^broker-sees $A marker-$A' $O/ns.txt && grep -q '^broker-sees $AB marker-$AB' $O/ns.txt"
  chk "each app's marker in the shared storage is in the data directory's storage/0 (the broker's view)" "grep -q '^broker-sees-storage $A marker-$A' $O/ns.txt && grep -q '^broker-sees-storage $AB marker-$AB' $O/ns.txt"
  chk "ActivityManagerService has both apps under the pids the broker sees" "grep -qE 'ProcessRecord\\{[0-9a-f]+ $PA:$A/' $O/am-1.txt && grep -qE 'ProcessRecord\\{[0-9a-f]+ $PB:$AB/' $O/am-1.txt"
  chk "a killed app process: AMS sees its death" "grep -aqE 'Process $A \\(pid $PA\\) has died' $O/logcat.txt"
  chk "... its outer pid held by a process of no app (pid reuse): AMS has no process with that pid" "grep -q '^reuse held $PA ' $O/ns.txt && ! grep -qE 'ProcessRecord\\{[0-9a-f]+ $PA:' $O/am-2.txt"
  read -r PA2 IA2 < <(sed -n "s/^restarted $A \([0-9]*\) inner \([0-9]*\)/\1 \2/p" $O/ns.txt)
  chk "... the app started again: a new pid, the system has it" "[ -n '$PA2' ] && [ '$PA2' != '$PA' ] && grep -qE 'ProcessRecord\\{[0-9a-f]+ $PA2:$A/' $O/am-3.txt"
  IA=$(sed -n "s/^pids broker [0-9]* $A [0-9]* inner \([0-9]*\) .*/\1/p" $O/ns.txt)
  # the end of the killed process in the app's records with the pid the app knew it by (its own number)
  chk "... its records of process ends name the killed one by the app's own pid ($IA), none by the broker's ($PA)" "[ -n '$IA' ] && grep -qE '^NSP exits $A (.*,)?$IA:[0-9]+:[0-9]+,' $O/app-a.txt && ! grep -qE '^NSP exits $A (.*,)?$PA:' $O/app-a.txt"
  # the zygote's report of its child's end reaches ActivityManagerService with the uid it started the process for (ahl.SystemZygote
  # reportExits; the kernel's uid of the child is the sandbox's): the record has the signal (REASON_SIGNALED 2, status 9)
  chk "... and as ended by the signal that killed it (the zygote's report: reason SIGNALED, status 9)" "grep -qE '^NSP exits $A (.*,)?$IA:2:9,' $O/app-a.txt"
  chk "a process of the system's packages killed: its record has the signal too (the shared sandbox maps one uid for all of them)" \
    "grep -q '^syskill [0-9][0-9]* [^ ][^ ]* uid [0-9][0-9]* died yes\$' $O/ns.txt && grep -A1 \" pid=\$(sed -n 's/^syskill \\([0-9]*\\) .*/\\1/p' $O/ns.txt) \" $O/exit-sys.txt | grep -q 'reason=2 (SIGNALED) .*status=9\$'"
  # the thread the app's renderer names to the system (HardwareRenderer: setRenderThread with its tid in the app's
  # pid namespace) is taken (frameworks/base pids-as-the-caller-names-them)
  chk "no app's render thread is refused by the system (its tid as the app names it)" "! grep -aq 'Failed to set scheduler for RenderThread\|Render thread does not belong to process' $O/logcat.txt"
  # a performance hint session for the app's own thread (its number in its pid namespace): made where the power HAL has them
  for P in $A $AB; do L=$O/app-a.txt; [ $P = $AB ] && L=$O/app-b.txt
    if grep -q "^NSP hint $P unsupported" $L; then echo "note: $P: the power HAL has no hint sessions" >> $O/summary.txt
    else chk "$P: a performance hint session for its own thread (HintManagerService takes the app's tid)" "! grep -q '^NSP hint $P FAILED' $L && grep -q '^NSP hint $P session made, threads set' $L"
      chk "$P: ... and for a thread of its isolated process, as that process names it; a number that names no thread of the app's pid namespace is refused" \
        "grep -q '^NSP hint-isolated $P session made\$' $L && grep -qE '^NSP hint-none $P (session none|refused SecurityException)\$' $L"; fi; done
  # <deny-permission> of a <process> (ActivityManagerService finds it by the pid the app names: frameworks/base
  # pids-as-the-caller-names-them); libc's socket refuses it (Zygote: setAllowNetworkingForProcess), as on a device
  L=$O/app-a.txt
  chk "a process denied INTERNET, the first of its sandbox: checkSelfPermission and checkPermission with its own pid denied, no socket (EPERM)" "grep -q '^NSP net $A:nonet self -1 own -1 socket EPERM ' $L"
  chk "... the app's main process beside it, started later: INTERNET granted, a socket, the host's loopback service (the sandbox has the app's network)" "grep -q '^net-zygote ' $O/ns.txt && grep -q '^NSP net $A self 0 own 0 socket OPEN syscall OPEN\$' $L"
  chk "... which hears of the denied one, by its pid, that it is denied" "grep -q '^NSP net $A of $A:nonet -1\$' $L"
  echo "note a connection by the system calls in the process denied INTERNET (a device decides that by the uid): $(sed -n "s/^NSP net $A:nonet self .* syscall //p" $L)" >> $O/summary.txt
  # no app process is dumpable (as on a device after the zygote's uid change); a pidfd of another app's process gives
  # none of its descriptors (pidfd_getfd) and no signal (pidfd_send_signal: not in an ancestor pid namespace)
  for L in $O/app-a.txt $O/app-b.txt $O/share-1.txt $O/share-2.txt; do
    chk "${L##*/}: the app's process is not dumpable" "grep -q '^NSP me .* dumpable 0\$' $L && ! grep '^NSP me ' $L | grep -qv ' dumpable 0\$'"; done
  L=$O/share-1.txt
  # an app with INTERNET shares the host's network namespace (NAMED DEVIATION: the host's loopback), an app without it has
  # one of its own; abstract sockets outside its sandbox are closed to both (Landlock's scope, from ABI 6: below it as the report says)
  chk "isoapp (INTERNET) reaches the host's loopback service (the deliberate deviation from a device)" "grep -q '^NSP t net tcp-loopback .* =OPEN\$' $O/app-a.txt"
  chk "isoapp (INTERNET) does not reach the host's abstract socket (EPERM), which hears of nobody" "grep -q '^NSP t net abstract @ahl-pidns-host-[0-9]* =e1\$' $O/app-a.txt && ! grep -q 'accepted abstract' $O/host-net.txt"
  chk "isoshare2 reaches isoshare's abstract socket (one sandbox)" "grep -q '^NSP t own listen @ahl-pidns-$S1 =OPEN\$' $O/share-1.txt && grep -q '^NSP t net abstract @ahl-pidns-$S1 =OPEN\$' $O/share-2.txt"
  chk "isoapp2 (without INTERNET) reaches neither the host's loopback service, nor its abstract socket, nor isoapp's" "[ \$(grep -c '^NSP t net ' $O/app-b.txt) = 3 ] && ! grep '^NSP t net ' $O/app-b.txt | grep -q '=OPEN'"
  # the other way: the app's private data are not in the sandbox of the system's packages nor in a native service's
  for w in sys native; do
    if grep -q "^reverse $w unseen" $O/ns.txt; then echo "note the $w sandbox's root is not seen by the broker here: $(grep "^reverse $w unseen" $O/ns.txt)" >> $O/summary.txt
    else chk "the $w sandbox has neither app's private data (its root as the broker sees it: ENOENT)" "[ \$(grep -c '^reverse $w ' $O/ns.txt) = 6 ] && ! grep '^reverse $w ' $O/ns.txt | grep -qv 'No_such_file_or_directory\$'"; fi
    grep "^reverse-storage $w " $O/ns.txt | sed 's/^/note /' >> $O/summary.txt; done
  chk "isoshare does not reach isoapp's abstract socket (both with INTERNET: one network namespace), as on a device" "grep -q '^NSP t own listen @ahl-pidns-$A =OPEN\$' $O/app-a.txt && grep -q '^NSP t $A connect .* =e1\$' $L"
  chk "... from a socket isoapp hands it, it gets isoapp's pidfd" "grep -q '^NSP t $A peer-pidfd .* =OPEN' $L"
  chk "... the pidfd gives none of isoapp's descriptors (pidfd_getfd: EPERM for each)" "grep -q '^NSP pidfd_getfd $A taken 0\$' $L && [ \$(grep -c '^NSP t $A pidfd_getfd ' $L) -ge 3 ] && ! grep '^NSP t $A pidfd_getfd ' $L | grep -qv '=e1\$'"
  chk "... and no signal (pidfd_send_signal refused)" "grep -qE '^NSP t $A pidfd_send_signal 0 =e(1|3|22)\$' $L"
  # what an app finds, as servicemanager decides on a device (service_contexts, AOSP's policy for untrusted_app);
  # each name found in one of the app's probes at least (a native service that restarts meanwhile is not there for a moment)
  for P in $A $AB; do L=$O/app-a.txt; [ $P = $AB ] && L=$O/app-b.txt
    chk "$P finds what an app finds on a device (activity, package, audio, media, Codec2, keystore2, AHL's thread priority and shared storage)" "[ \$(grep -E '^NSP service $P ($(echo activity package window audio media.audio_flinger media.player android.hardware.media.c2.IComponentStore/software android.system.keystore2.IKeystoreService/default ahl.thread_priority ahl.storage | tr ' ' '|')) found\$' $L | sort -u | wc -l) = 10 ]"
    O2=$A; [ $P = $A ] && O2=$AB
    chk "$P: a key of its own in AndroidKeyStore (keystore2): it sees its own alias, not the other app's" "grep -qE '^NSP keys $P aliases \\[.*ns-key-$P' $L && ! grep -qE '^NSP keys $P aliases .*ns-key-$O2[],]' $L"
    chk "... keystore2's listEntries of the app's namespace: its own keys only" "grep -q '^NSP keys $P list app ok [1-9]: .*ns-key-$P' $L && ! grep -qE '^NSP keys $P list app .*ns-key-$O2( |\$)' $L"
    # keystore2 decides with AOSP's policy in its domain (keystore): an app's (untrusted_app) listEntries of the namespaces of
    # the system's domains (keystore2_key_contexts: vold, wifi, locksettings) is PERMISSION_DENIED (6), as on a device
    chk "... it finds no key of a system namespace (keystore2's listEntries of vold's, wifi's and locksettings' namespaces: PERMISSION_DENIED)" "[ \$(grep -E '^NSP keys $P list selinux (100|102|103) error 6\$' $L | sort -u | wc -l) = 3 ]"
    # the system's properties (property_contexts, AOSP's policy for untrusted_app): the areas it reads, a property of another
    # context is "" for it (bionic), it sets none
    chk "$P reads the properties an app reads on a device: build_prop's area and its values (ro.build.version.sdk, ro.product.model)" "grep -q '^NSP props $P area [0-9]* files, build_prop true, userdebug_or_eng_prop false\$' $L && grep -qE '^NSP props $P get ro.build.version.sdk =[0-9]+\$' $L && grep -qE '^NSP props $P get ro.product.model =.+' $L"
    chk "... it finds no property of a context an app does not read (ro.debuggable, userdebug_or_eng_prop: \"\", its area file ENOENT), which the world has" "grep -q '^NSP props $P get ro.debuggable =\$' $L && grep -q '^NSP props $P open userdebug_or_eng_prop area ENOENT\$' $L && grep -q '^world-prop ro.debuggable=.' $O/props.txt"
    chk "$P has the levels of the SDK extensions of the world's APEXes (derive_sdk)" "grep -q '^NSP extensions $P {.*30=[1-9]' $L && ! grep '^NSP extensions $P ' $L | grep -q '=0'"
    chk "... the build type user, the world not debuggable (a developer's userdebug: debuggable)" "case \$(grep -oE '^NSP props $P get ro.build.type =.*' $L | tail -1 | sed 's/.*=//')-\$(sed -n 's/^world-prop ro.debuggable=//p' $O/props.txt) in user-0|userdebug-1) ;; *) false;; esac"
    chk "... and sets none (SystemProperties.set refused)" "grep -q '^NSP props $P set debug.ahl.pidns refused ' $L"
    chk "... and none the system alone finds (artd, apexservice, KeyMint, keystore2's authorization, dnsresolver, the audio HAL, network_watchlist, AHL's audio devices and its tasks' service), neither by name nor in listServices" "[ \$(grep -E '^NSP service $P ($(echo artd apexservice android.hardware.security.keymint.IKeyMintDevice/default android.security.authorization dnsresolver android.hardware.audio.core.IModule/default network_watchlist ahl.audio_devices ahl.desktop_tasks | tr ' ' '|')) none\$' $L | sort -u | wc -l) = 9 ] && grep -qE '^NSP services $P listed [1-9][0-9]*, system-only: none\$' $L"
    # on a device servicemanager sees system_server as the caller of a lookup it makes while it serves an app: the app's
    # ConnectivityManager.getNetworkWatchlistConfigHash has NetworkWatchlistService's hash of the world's configuration
    # (above: the app itself does not find network_watchlist, right after that call)
    chk "... the system looks up network_watchlist for it: ConnectivityManager.getNetworkWatchlistConfigHash is the hash of the world's watchlist configuration" "grep -q '^want [0-9A-F]\{64\}\$' $O/watchlist.txt && grep -q \"^NSP watchlist $P hash \$(sed -n 's/^want //p' $O/watchlist.txt)\\\$\" $L"
  done
  chk "the system finds ahl.desktop_tasks (the apps above do not): the shell's request for no window fails" "grep -q '^Failure' $O/desktop-tasks.txt && ! grep -q \"Can't find service\" $O/desktop-tasks.txt"
  chk "isoshare and isoshare2 (one shared user id) share one sandbox (pid and mount namespace)" "[ -n '$(v $S1 pidns)' ] && [ '$(v $S1 pidns)' = '$(v $S2 pidns)' ] && [ '$(v $S1 mntns)' = '$(v $S2 mntns)' ] && [ '$(v $S1 pidns)' != '$(v $A pidns)' ]"
  chk "... each reads and changes its own data and the other's (the uid's)" "grep -q '^NSP t own read .* =OPEN read=marker-$S1' $O/share-1.txt && grep -q '^NSP t own read .* =OPEN read=marker-$S2' $O/share-2.txt && grep -q '^NSP t shared read /data/user/0/$S1/.* =OPEN read=marker-$S1' $O/share-2.txt && grep -q '^NSP t shared read /data/user/0/$S2/.* =OPEN read=marker-$S2' $O/share-1.txt && grep -q '^NSP t shared append /data/user/0/$S1/.* =OPEN' $O/share-2.txt"
  chk "... an app of another uid reaches neither (ENOENT)" "[ \$(grep -c '^NSP t shared ' $O/app-a.txt) -ge 10 ] && ! grep '^NSP t shared ' $O/app-a.txt | grep -qv '=e2\$'"
  chk "isoapp with links to isoapp2's file in its own media directory: MediaProvider hands out none of it" "grep -q '^NSP medialink 1 ' $O/app-a.txt && ! grep '^NSP medialink ' $O/app-a.txt | grep -q 'marker-$AB'"
  echo "note isoapp's links in the place of its own directories: $(grep '^NSP t swap ' $O/app-a.txt | awk '{print $4 $6}' | tr '\n' ' ')" >> $O/summary.txt
  chk "isoapp with links to isoapp2's data in the place of its own directories: its next start has none of it" "grep -q '^NSP t swapped read ' $O/app-a.txt && ! grep '^NSP t swapped read ' $O/app-a.txt | grep -q 'marker-$AB'"
  for x in update start clear uninstall; do chk "... isoapp2's data stays ($x)" "grep -q '^swap $x marker-$AB marker-$AB\$' $O/ns.txt"; done
  chk "keystore2 with AOSP's policy: the system user is unlocked (LockSettingsService's synthetic password, keystore2's locksettings namespace)" "grep -q '^user-state 0 RUNNING_UNLOCKED' $O/props.txt"
  chk "an app stopped (force-stop): its process ended" "grep -q '^stopped $AB $PB gone' $O/ns.txt"
  # the pid may be the stopped process' number again (the pid holder made this namespace's pids go round; the kernel reuses an
  # ended process' number, as on a device): a new process is one that started after the stopped one did
  read -r PB2 IB2 SB2 SB < <(sed -n "s/^restarted $AB \([0-9]*\) inner \([0-9]*\) started \([0-9]*\) before \([0-9]*\)\$/\1 \2 \3 \4/p" $O/ns.txt)
  chk "... started again: a new process (it started after the stopped one; its pid may be the same number again), the system has it" "[ -n '$PB2' ] && [ -n '$SB2' ] && [ -n '$SB' ] && [ '$SB2' -gt '$SB' ] && grep -qE 'ProcessRecord\\{[0-9a-f]+ $PB2:$AB/' $O/am-3.txt"
  exit $ok
fi

# natively: the world as ahl's sandbox (world.sh), the probe inside it beside the broker, the pid holder outside
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/reuse-want $O/reuse.txt $O/in-done
bash $B/pidns.sh host $O & HP=$!
world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/pidns.sh in $O"
for i in $(seq 1800); do [ -e $O/in-done ] && break; sleep 0.1; done
wait $HP; world_stop
bash $B/pidns.sh check $O || ok=1
world_end
