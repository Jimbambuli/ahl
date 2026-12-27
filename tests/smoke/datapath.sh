#!/bin/bash
# Smoke test "datapath": the paths an app has of its own data are the device's (/data/..., /storage/emulated/0/...), as the app
# resolves them (File.getCanonicalPath, realpath(3), the kernel's name of a descriptor: readlink of /proc/self/fd/N) and as the
# framework does in the app's process (StorageManager.getUuidForPath, getAllocatableBytes, allocateBytes of a descriptor, the
# storage volume of a path, StorageStatsManager's sizes of that volume): what an app store asks before a download. Natively the app's directories are mounts of its
# sandbox (box.sh appzygote); in a portal sub-sandbox they are symbolic links to the directories the broker has them in, and
# libahl_d_appzygote gives their device paths. /data/data is the directory of the credential protected data and /data/user/0 a
# link to it, as in an app's mount namespace on a device: an app's data is its own by both paths, /data/data cannot be listed,
# by the app or a program it runs (whose descriptors' device paths are its data's as well: the zygote's list of links). The directories of the shared storage of a shared user id's packages are the device's paths for the system
# as well (its services: the external cache directory, which only StorageManagerService makes; its packages). Four kinds of sandbox: an app of its own uid (isoapp, isoapp2; tests/apps/isotest
# Paths), a shared user id (isoshare with isoshare2's data beside its own), the system's packages (the starter app's stand-in).
# No app resolves or lists a private path of an app of another uid, by its device paths or as the broker has it.
# usage: datapath.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        datapath.sh in OUTDIR      inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case datapath);
#                                   env DATAPATH_APKS: the directory of the test apps (default: the tree's broker/)
#        datapath.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
A=io.github.jimbambuli.ahl.isoapp AB=io.github.jimbambuli.ahl.isoapp2 N=io.github.jimbambuli.ahl.isotest.NsProbe
S1=io.github.jimbambuli.ahl.isoshare S2=io.github.jimbambuli.ahl.isoshare2 ST=io.github.jimbambuli.ahl.settings
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${DATAPATH_APKS:-$B}
  export LC_ALL=C; exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  lines() { cat $AHL_LOG/$1.log.1 $AHL_LOG/$1.log 2>/dev/null | grep -a "$2 " | sed "s/.*$2 /$2 /"; }   # an app's lines (its log)
  wait_done() { for i in $(seq 600); do [ $(lines $1 NSP | grep -c "^NSP done paths $1\$") -ge ${2:-1} ] && return 0; sleep 0.1; done; echo "no 'done paths' of $1"; return 1; }   # PKG [the Nth]
  run() { local p=$1; shift; sh activity start-activity -W -n $p/$N --es step paths "$@" >> $O/start.txt 2>&1; wait_done $p; }
  for a in isoapp isoapp2 isoshare isoshare2; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  # installd's directories of an app (cache, code_cache in ce and de), before its first start, after an update (which clears code_cache) and after its data is cleared
  caches() { local d; for d in ce de; do for c in cache code_cache; do echo "$1 $2 $d/$c $(stat -L -c '%F %a' $AHL_APPS/$2/$d/$c 2>&1) $(ls -A $AHL_APPS/$2/$d/$c 2> /dev/null | wc -l)"; done; done >> $O/caches.txt; }
  : > $O/caches.txt; caches installed $A; caches installed $S2
  run $A --es other $AB --es host $AHL_APPS/$AB/ce
  run $AB --es other $A --es host $AHL_APPS/$A/ce
  run $S1 --es mate $S2 --es other $A --es host $AHL_APPS/$A/ce
  run $S2 --es mate $S1
  # the system's packages' sandbox: the starter app's stand-in (tests/apps/starttest)
  sh activity start-activity -W -n $ST/io.github.jimbambuli.ahl.st.Starter --es cmd paths --es probe /storage/emulated/0/Android/data/$S1/files >> $O/start.txt 2>&1
  for i in $(seq 300); do lines $ST ST | grep -q '^ST paths ' && break; sleep 0.1; done
  for p in $A $AB $S1 $S2; do lines $p NSP > $O/app-${p##*.}.txt; done; lines $ST ST | grep '^ST paths ' > $O/app-starter.txt
  # an app's root directory as a version before /data/data made it (its data's place in user/0, no data): isoapp2's, once its
  # sandbox ended (its zygote, the grace period after its last process); the next start makes this version's of it
  R=$AHL_APPS/$AB/root; U=$(sh package list packages -U $AB | sed -n "s/^package:$AB uid://p")
  sh activity force-stop $AB
  for i in $(seq 400); do grep -q "system zygote: AOSP's zygote of uid $U ended" $O/broker.log && break; sleep 0.1; done
  if ! grep -q "system zygote: AOSP's zygote of uid $U ended" $O/broker.log; then echo "the zygote of uid $U did not end" > $O/old-root.txt
  elif [ -L $R/user/0 ] && rm $R/user/0 && mv -T $R/data $R/user/0; then echo "old root made" > $O/old-root.txt; else echo "no root to turn back" > $O/old-root.txt; fi
  sh activity start-activity -W -n $AB/$N --es step paths >> $O/start.txt 2>&1; wait_done $AB 2
  lines $AB NSP | tail -n +$(( $(wc -l < $O/app-isoapp2.txt) + 1 )) > $O/app-isoapp2-again.txt
  { [ -L $R/user/0 ] && [ -d $R/data ] && [ ! -L $R/data ] && echo "root now: user/0 -> $(readlink $R/user/0), data a directory" || echo "root now: not as expected"; } >> $O/old-root.txt
  echo "where $([ -f /.flatpak-info ] && echo flatpak || echo native)" > $O/where.txt
  # the world's /data as the system services have it: /data/data the directory of user 0's data, /data/user/0 a link to it
  { echo "user0 $(readlink /data/user/0)"; [ -d /data/data ] && [ ! -L /data/data ] && echo "data a directory"
    echo "data $(ls /data/data | tr '\n' ' ')"; echo "same $([ /data/data/$A -ef /data/user/0/$A ] && echo yes)"; } > $O/world-data.txt 2>&1
  sh activity force-stop $S1; sh activity force-stop $S2; for d in ce de; do echo x > $AHL_APPS/$S2/$d/code_cache/x; done
  sh package install -r -S $(stat -c %s $K/isoshare2.apk) < $K/isoshare2.apk >> $O/install.txt 2>&1; caches updated $S2; sh package clear $S2 >> $O/start.txt 2>&1; caches data-cleared $S2
  : > $O/in-done; exit 0
fi

if [ "$mode" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  echo "note $(cat $O/where.txt 2>/dev/null)" >> $O/summary.txt
  DEF=41217664-9172-527a-b3d5-edabb50a7d69   # StorageManager.UUID_DEFAULT: the volume of /data, and of the emulated shared storage on it
  # f FILE NAME KEY: the field KEY of the app's line of directory NAME
  f() { awk -v n="$2" -v k="$3=" '$1 == "NSP" && $2 == "path" && $4 == n {for (i = 5; i <= NF; i++) if (index($i, k) == 1) print substr($i, length(k) + 1)}' $1; }
  # dirs FILE PKG NAME=DEVICE-PATH...: each directory is the device's path for the app and the framework; what is below
  # /data/user/0 resolves below /data/data (the link of an app's mount namespace on a device)
  dirs() { local L=$1 p=$2 n d c x; shift 2; for x; do n=${x%%=*} d=${x#*=}; c=$d
      case $d in /data/user/0/*) c=/data/data/${d#/data/user/0/};; esac
      chk "${p##*.}: $n is $d as the Context names it, $([ $c = $d ] && echo that || echo $c) as it resolves (getCanonicalPath, realpath) and as the kernel's name of a descriptor of a file made in it reads" \
        "[ \"\$(f $L $n dir)\" = $d ] && [ \"\$(f $L $n canon)\" = $c ] && [ \"\$(f $L $n real)\" = $c ] && [ \"\$(f $L $n fd)\" = $c ]"
      # (Android/media is MediaProvider's: a working directory there stays in the process, the program after it does not have it)
      [ $n = external-media ] || chk "... it is the working directory's name there (getcwd)" "[ \"\$(f $L $n cwd)\" = $c ]"
      case $n in external-media|obb) chk "... it is a directory there, not a link (lstat)" "[[ \"\$(f $L $n node)\" = dir,* ]]";; esac
      case $n in mate-*) continue;; esac
      chk "... its volume is found (getUuidForPath: the default volume), space can be allocated on it (getAllocatableBytes, allocateBytes of a descriptor)" \
        "[ \"\$(f $L $n uuid)\" = $DEF ] && [ \"\$(f $L $n alloc)\" = true ] && [ \"\$(f $L $n fdalloc)\" = true ]"
      case $d in /storage/*) chk "... it is on the mounted emulated volume of the shared storage (getStorageVolume)" "[ \"\$(f $L $n volume)\" = mounted,emulated ]";; esac
    done; }
  own() { echo data=/data/user/0/$1 files=/data/user/0/$1/files cache=/data/user/0/$1/cache code-cache=/data/user/0/$1/code_cache no-backup=/data/user/0/$1/no_backup \
    de-data=/data/user_de/0/$1 de-files=/data/user_de/0/$1/files external-files=/storage/emulated/0/Android/data/$1/files external-cache=/storage/emulated/0/Android/data/$1/cache \
    external-media=/storage/emulated/0/Android/media/$1 obb=/storage/emulated/0/Android/obb/$1; }
  for p in $A $AB $S1 $S2; do L=$O/app-${p##*.}.txt
    chk "${p##*.}: the step ran" "grep -q '^NSP done paths $p\$' $L && ! grep -q '^NSP FAILED' $L"
    chk "... StorageStatsManager has the volume of its cache directory: free and total space, the package's own sizes" "grep -q '^NSP volume $p free=true total=true sizes=true ' $L"
    echo "note ${p##*.}: StorageStatsManager.queryStatsForUid of its own uid: $(sed -n 's/^NSP volume .* uid=//p' $L | tail -1)" >> $O/summary.txt
    # (a shared user id's directories of the shared storage are links in the storage itself, box.sh appzygote: the external
    # cache directory is the one only the system makes, StorageManagerService.mkdirs by its canonical path)
    dirs $L $p $(own $p)
    chk "... /data/user/0 is a link to /data/data, its files are the same by /data/data/${p##*.}/files, read and written; /data/data cannot be listed (as on a device), by the app or by a program it runs, for which a descriptor of its files is /data/data/${p##*.}/files as well (readlink of /proc/self/fd/N)" \
      "grep -q '^NSP legacy $p link=/data/data same=true canon=/data/data/$p/files list=- program-list=- program-fd=/data/data/$p/files kept=-\$' $L"; done
  # a root directory of before /data/data (isoapp2's, turned back while its sandbox was down)
  L=$O/app-isoapp2-again.txt
  chk "isoapp2 started again on a root directory as it was before /data/data (the data's place in user/0): that directory is /data/data now, /data/user/0 the link to it" \
    "grep -qx 'old root made' $O/old-root.txt && grep -qx 'root now: user/0 -> /data/data, data a directory' $O/old-root.txt"
  chk "... its data is there by both paths, what it wrote before as well" \
    "grep -q '^NSP done paths $AB\$' $L && ! grep -q '^NSP FAILED' $L && grep -q '^NSP legacy $AB link=/data/data same=true canon=/data/data/$AB/files list=- program-list=- program-fd=/data/data/$AB/files kept=kept\$' $L && [ \"\$(f $L files dir)\" = /data/user/0/$AB/files ] && [ \"\$(f $L files canon)\" = /data/data/$AB/files ] && [ \"\$(f $L files fd)\" = /data/data/$AB/files ]"
  # a shared user id: the other package's data is the uid's as well, by its device paths
  dirs $O/app-isoshare.txt $S1 mate-data=/data/user/0/$S2 mate-de-data=/data/user_de/0/$S2 mate-external=/storage/emulated/0/Android/data/$S2
  dirs $O/app-isoshare2.txt $S2 mate-data=/data/user/0/$S1 mate-de-data=/data/user_de/0/$S1 mate-external=/storage/emulated/0/Android/data/$S1
  # an app of another uid: nothing resolves (ENOENT: no such path in the sandbox), nothing lists; the canonical path of a
  # path that does not exist is the path itself (below /data/user/0: the same below /data/data, the link resolved)
  for x in "isoapp $AB" "isoapp2 $A" "isoshare $A"; do read -r s other <<< "$x"; L=$O/app-$s.txt
    chk "$s: no private path of ${other##*.} resolves or lists: its device paths, its data as the broker has it and that one's parent (7 paths, each ENOENT)" \
      "[ \$(grep -c '^NSP nopath ' $L) = 8 ] && ! grep '^NSP nopath ' $L | grep -v ' media ' | grep -qv ' realpath=e2 canon=[^ ]* list=-\$' && ! grep '^NSP nopath ' $L | awk '{split(\$7, c, \"=\"); p = \$5; sub(\"^/data/user/0/\", \"/data/data/\", p); if (c[2] != p) print}' | grep -q ."
    # Android/media is no private path (MediaProvider.isPrivatePackagePathNotAccessibleByCaller); what is in it MediaProvider decides (part fuse)
    if [ $s = isoapp ]; then chk "... its Android/media directory is not there before that app made it" "grep -q '^NSP nopath .* media .* realpath=e2 canon=[^ ]* list=-\$' $L"
    else chk "... its Android/media directory is there as on a device, nothing listed in it" \
      "grep -qx 'NSP nopath .* media \(/storage/emulated/0/Android/media/$other\) realpath=\1 canon=\1 list=0' $L"; fi
    chk "... and none of its own directories' lines names where the broker has an app's data" "! grep '^NSP path ' $L | grep -q '/apps/'"; done
  chk "installd's cache and code_cache of an app, ce and de (02771): installed, updated (code_cache empty), its data cleared" \
    "[ \$(grep -c ' directory 2771 ' $O/caches.txt) = 16 ] && ! grep -v '^updated .*/cache ' $O/caches.txt | grep -qv ' directory 2771 0\$'"
  L=$O/app-starter.txt; g() { sed -n "s/.* $1=\([^ ]*\).*/\1/p" $L | tail -1; }
  chk "the system's packages' sandbox (the starter app's stand-in): its cache and its directory of the shared storage resolve to the device's paths, the cache's volume is found" \
    "[ \"\$(g cache)\" = /data/data/$ST/cache ] && [ \"\$(g external)\" = /storage/emulated/0/Android/data/$ST/files ] && [ \"\$(g uuid)\" = $DEF ]"
  chk "... a shared user id's directory of the shared storage, which that sandbox sees with all of the storage, resolves to the device's path there" \
    "[ \"\$(g probe)\" = /storage/emulated/0/Android/data/$S1/files ]"
  chk "... that directory is one there, not a link (lstat, readlink: EINVAL), as the directory it is on a device" \
    "[ \"\$(g probedir-link)\" = false ] && [ \"\$(g probedir-dir)\" = true ] && [ \"\$(g probedir-readlink)\" = notlink ]"
  echo "note the names in Android/ there: $(g android) (the directory .uid-UID of each app's uid: NAMED DEVIATION, hidden, .nomedia)" >> $O/summary.txt
  chk "the world's /data (the system services'): /data/data the directory of user 0's data, /data/user/0 a link to it, an app's data by both names" \
    "grep -qx 'user0 ../data' $O/world-data.txt && grep -qx 'data a directory' $O/world-data.txt && grep -q '^data .*$A ' $O/world-data.txt && grep -qx 'same yes' $O/world-data.txt"
  exit $ok
fi

# natively: the world as ahl's sandbox (world.sh), the steps inside it beside the broker
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/datapath.sh in $O"
for i in $(seq 1500); do [ -e $O/in-done ] && break; sleep 0.1; done
WKEEP=1 world_stop
bash $B/datapath.sh check $O || ok=1
# an app installed before installd's stand-in made them: the next start's reconcile does
rm -rf $AHL_APPS/$A/c?/{cache,code_cache} $AHL_APPS/$A/de/{cache,code_cache}
WH=$H world_start; await 30 test -d $AHL_APPS/$A/de/code_cache; sleep 1
LC_ALL=C stat -L -c '%F %a' $AHL_APPS/$A/{ce,de}/{cache,code_cache} > $O/caches-start.txt 2>&1; world_stop
chk "the next start makes an installed app's missing cache directories" "[ \$(grep -cx 'directory 2771' $O/caches-start.txt) = 4 ]"
world_end
