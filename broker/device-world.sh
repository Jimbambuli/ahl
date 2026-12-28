#!/bin/bash
# device-world.sh: the Android world and its broker, as ahl starts it, in a sandbox whose root and /dev are a writable tmpfs;
# AHL has init's role there. The device world (components/device.sh) is read only at $AHL_TREE/device, its fixed paths
# become symlinks in this sandbox's root and /dev. Then init's steps: property service, logd, derive_classpath, and the broker
# in the device build's ART. The sandbox ends with the broker.
set -e
T=${AHL_TREE:?}; DV=$(readlink -f $T/device); B=$(readlink -f $T/broker) N=$(readlink -f $T/own)
# init.rc's nofile limit, which every process inherits: a desktop session's soft limit of 1024 makes the bionic linker answer
# EMFILE with "library ... not found" (hwui's EGL wrapper, the broker aborts); the broker also holds every session's descriptors
ulimit -Sn $(h=$(ulimit -Hn); [ "$h" = unlimited ] || [ $h -gt 32768 ] && echo 32768 || echo $h)
# no core files, as on a device: a crash is reported by debuggerd, not to the desktop's crash reporting (a HAL crash loop flooded it)
ulimit -c 0
. $B/layout.sh; ahl_layout ${AHL_HOME:?}
export AHL_REAL=$(readlink -f $AHL_HOME)   # for every sandbox of this world
# the WebView library's reservation in every zygote (frameworks/base webview-address-of-the-world): one address for all as on a device, below the libraries
[ "$(uname -m)" != x86_64 ] || export AHL_WEBVIEW_ADDRESS=$(printf '%x' $(( 0x200000000000 + ($(od -An -N4 -tu4 /dev/urandom) % 0x100000) * 0x200000 )))
# the apps' code copies of earlier versions, which keep removed versions' files
# (below a shared user id's directory only its packages', whose names have a dot: root/ there is the /data its apps change)
rm -rf --one-file-system $AHL_APPS/*/root/app $AHL_APPS/uid-*/*.*/root/app
V=$AHL_RUN/device; O=$(mktemp -d $AHL_HOME/old-XXXXXX); mv $V ${AHL_VIEW}* $O/ 2> /dev/null || true
rm -rf --one-file-system $AHL_HOME/old-* $AHL_HOME/venus-cache/mesa_shader_cache* & WP=${AHL_VIEW}pub; mkdir -p $V/socket $V/home $V/propviews ${AHL_VIEW}props ${AHL_VIEW}desktop $WP/linkerconfig $WP/product; chmod 700 $V
# WP: what every sandbox reads as one read-only view (ahl sandbox), with V/props and V/socket/desktop a view (layout.sh: AHL_VIEW)
$N/bin/links $WP $V/pub ${AHL_VIEW}props $V/props ${AHL_VIEW}desktop $V/socket/desktop
log() { echo "device-world: $*" >&2; }
# each is a mount point on a device: the broker's AHL_PATHS (jni/ahlpath.c) names them all
PATHS=
# world_link TARGET PATH...: links in the root and /dev of this sandbox
world_link() { local e l r=() n=("$@"); e=$($N/bin/links "$@" 2>&1) || { l=${e#links: }; l=${l%%: *}
  log "cannot make $l: the root or /dev of this sandbox is not writable"; exit 2; }
  for ((l = 1; l < ${#n[@]}; l += 2)); do r+=("${n[l]}"); done; mapfile -t e < <(readlink -f "${r[@]}")
  for l in "${!r[@]}"; do PATHS+=${PATHS:+:}${r[l]}=${e[l]}; done; }
world_link $DV/system /system $DV/vendor /vendor $DV/apex /apex $WP/product /product $DV/system/system_ext /system_ext \
  $WP/linkerconfig /linkerconfig ${AHL_VIEW}props /dev/__properties__ $V/socket /dev/socket
PATHS=$PATHS:/product=$(readlink -f $DV/system/product)   # /product's files are links into the system's (below)
# /product as the device build's plus the starter app as a privileged app (a device's installer and launcher), named by its device path so app sandboxes show it too
# (its directories are links as a whole but those the world adds to: a file below is the file itself, which MediaProvider opens with O_NOFOLLOW)
mkdir -p $WP/product/{etc/permissions,priv-app}; L=()
for d in etc/permissions etc priv-app .; do
  for f in /system/product/$d/*; do case $d/${f##*/} in etc/permissions|./etc|./priv-app) ;; *) L+=(${f/\/.\//\/} $WP/product/$d/${f##*/});; esac; done; done
$N/bin/links "${L[@]}"
S=${AHL_STARTER_APK:-$T/starter/ahl-settings.apk}; SI=
if [ -f $S ]; then mkdir $WP/product/priv-app/AhlSettings
  # -p: the same time at every start, else the PackageManager collects its certificates again and its cache entry is stale
  cp -p $S $WP/product/priv-app/AhlSettings/AhlSettings.apk; sha256sum < $S > $V/starter & SI=$!   # (read below)
  cp $B/etc/permissions/privapp-permissions-ahl-settings.xml $WP/product/etc/permissions/; fi
mkdir -p $AHL_LOG
# What the desktop has now, asked all at once; read below (answers). A service of the desktop that hangs or still starts does not hold the world up: its last answer
# (KNOWN) then counts, and what it says later counts at the next start (9 s: less than the time limits of the helpers and of gdbus, whose end is no answer)
ASK=() KNOWN=$AHL_SYS/system/ahl-desktop-has; mkdir -p $V/ask $KNOWN
ask() { local n=$1; shift; ASK+=($n); { env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout "$@" > $V/ask/$n.new 2>> $V/$n.log || [ $? != 124 ]; } && cp $V/ask/$n.new $KNOWN/$n.new && mv $KNOWN/$n.new $KNOWN/$n && mv $V/ask/$n.new $V/ask/$n & }
# answers: V/NAME of each question, 0.5 s later at most, 1 s where one was never answered before
answers() {
  local n end late=; end=$((${EPOCHREALTIME/[.,]/} + 500000))
  for n in ${ASK[@]}; do [ -e $KNOWN/$n ] || { end=$((end + 500000)); break; }; done
  while :; do late=; for n in ${ASK[@]}; do [ -e $V/ask/$n ] || late+=" $n"; done; [ -n "$late" ] && [ ${EPOCHREALTIME/[.,]/} -lt $end ] || break; sleep 0.01; done
  for n in ${ASK[@]}; do if [[ " $late " = *" $n "* ]]; then cat $KNOWN/$n; else cat $V/ask/$n; fi > $V/$n 2> /dev/null || true; done
  [ -z "$late" ] || log "the desktop did not answer yet:$late (their last answers count)"
}
for n in sensors bluetooth fprint nfc modem seat; do if [ -x $N/bin/ahl_$n ]; then ask $n 9 $N/bin/ahl_$n; else : > $V/$n; fi; done
if [ -x $N/bin/ahl_camera ]; then ask camera 9 env -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $N/bin/ahl_camera --probe; else : > $V/camera; fi
ask usb 9 gdbus call --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.portal.Usb.EnumerateDevices "@a{sv} {}"
ask print 9 gdbus call --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.Print version
# the linker configuration, plus the real paths of /data and /data/app: where they are symlinks (beside the broker) the
# linker checks an app's files by their real path (ART's dlopen of its oat/x86_64/base.odex)
linker_config() {
cp -r --no-preserve=mode $DV/linkerconfig/. $WP/linkerconfig/
local LC=($WP/linkerconfig/ld.config.txt $WP/linkerconfig/*/ld.config.txt)
sed -E -i 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data(/.*)?$#&\n\1 += '$(readlink -f $AHL_SYS)'\2#' ${LC[@]}
sed -E -i -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data$#&\n\1 += '$(readlink -f $AHL_HOME)'#' -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data/app$#&\n\1 += '$(readlink -f $AHL_REG)'#' \
  -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data/app(/.*)$#&\n\1 += '$(readlink -f $AHL_REG)'\2#' ${LC[@]}
# an APEX's program finds its ld.config.txt by its path under /apex taken from /proc/self/exe, which beside the broker is the
# real path: so the general file has every APEX's section too
{ grep -h '^dir\.' ${LC[@]:1}; cat ${LC[0]}; grep -hv '^dir\.' ${LC[@]:1}; } > $WP/linkerconfig/ld.config.all && mv $WP/linkerconfig/ld.config.all ${LC[0]}
}
linker_config & LCP=$!
# init's property loading in init's order (later values win; AHL's fixed values are the product's) and what init and servicemanager set at run time
declare -A PR; PK=()   # name -> value; the names in their order
prop() { [ -n "${PR[$1]+1}" ] || PK+=("$1"); PR[$1]=$2; }
while IFS= read -r l; do [[ $l != [^#]*=* ]] || prop "${l%%=*}" "${l#*=}"; done < <(cat $DV/system/build.prop $DV/system/system_ext/etc/build.prop $DV/vendor/build.prop $DV/system/product/etc/build.prop $T/data/build.prop 2> /dev/null)
prop ro.property_service.version 2; prop servicemanager.ready true
for k in cpu.abilist cpu.abilist32 cpu.abilist64 brand device manufacturer model name; do
  for part in product odm vendor system_ext system; do v=${PR[ro.$part.product.$k]}; [ -z "$v" ] || { prop ro.product.$k "$v"; break; }; done; done
# The world's build number (ro.build.version.incremental and every partition's) from what the world is made of: another content
# has other fingerprints, as a device after a system update, which makes the PackageManager take its upgrade path. Each of init's
# fingerprints gets it in place of the build's (Build.isBuildConsistent compares the system's with the vendor's)
[ -z "$SI" ] || { wait $SI; read -r SI < $V/starter; SI=${SI:0:16}; }
inc=${PR[ro.ahl.build.tree]}; [ -z "$inc" ] || { inc=$(sha256sum <<< "$inc $SI"); inc=${inc:0:16}; }
for part in "" system. vendor. product. system_ext. odm.; do b=ro.${part}build
  [ -n "${PR[$b.id]}" ] || continue
  f=${PR[$b.fingerprint]}
  if [ -z "$f" ]; then n=ro.product.$part; f="${PR[${n}brand]}/${PR[${n}name]}/${PR[${n}device]}:${PR[$b.version.release_or_codename]}/${PR[$b.id]}/${PR[$b.version.incremental]}:${PR[$b.type]}/${PR[$b.tags]}"
  elif [ -z "$inc" ]; then continue; fi
  if [ -n "$inc" ]; then prop $b.version.incremental $inc; IFS=/ read -r -a a <<< "$f"
    v=${a[4]#"${a[4]%%:*}"}; a[4]=$inc$v; printf -v f '%s/' "${a[@]}"; f=${f%/}; fi
  prop $b.fingerprint "$f"
done
# the system's language is the desktop's (persist.sys.locale): LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG name a locale, none for C/POSIX
posix_tag() { local v=${1%%[.@]*}; [ -n "$v" ] && [ "$v" != C ] && [ "$v" != POSIX ] && echo ${v//_/-}; }
loc=$(posix_tag "${LC_ALL:-${LC_MESSAGES:-$LANG}}") || loc=
if [ -n "$loc" ]; then for l in ${LANGUAGE//:/ }; do t=$(posix_tag $l) && { loc=$t; break; }; done; fi
# an earlier run's language stays until the broker changes it as a device's user would (ahl.DesktopState)
w=$(cat $AHL_SYS/system/ahl_locale 2>/dev/null) && [ -n "$loc" ] && [ -n "$w" ] && loc=$w
[ -z "$loc" ] || prop persist.sys.locale "$loc"
# the system's time zone is the desktop's (persist.sys.timezone): an Olson name in TZ, else the zone /etc/localtime links to; none: GMT
tz=${TZ#:}; [[ $tz = */* && $tz != /* ]] || { tz=$(readlink -f /etc/localtime 2>/dev/null) && tz=${tz#*/zoneinfo/}; } || tz=
[[ $tz != */* || $tz = /* ]] || prop persist.sys.timezone "$tz"
# the patch levels the KeyMint HAL reports (on a device: the vendor build.prop and the bootloader's bootconfig): the system's
for k in ro.vendor.build.security_patch ro.vendor.boot_security_patch; do [ -n "${PR[$k]}" ] || prop $k "${PR[ro.build.version.security_patch]}"; done
# init's ro.vendor.api_level where the vendor build.prop has none: the lower of the board's and the product's first api level, as a vendor api level; Codec2 reads it
[ -n "${PR[ro.vendor.api_level]}" ] || { f=${PR[ro.product.first_api_level]:-${PR[ro.build.version.sdk]}}
  [ -n "$f" ] && [ "$f" -ge 35 ] && f=$(( 202404 + (f - 35) * 100 ))
  b=; [ -z "${PR[ro.board.first_api_level]}" ] || b=${PR[ro.board.api_level]:-${PR[ro.board.first_api_level]}}
  [ -n "$b" ] && { [ -z "$f" ] || [ "$b" -lt "$f" ]; } && f=$b
  [ -z "$f" ] || prop ro.vendor.api_level $f; }
# adbd: none in the world, so stopped; running in a debuggable app's sandbox, where the broker serves its JDWP role (ART's adbconnection waits for it)
prop init.svc.adbd stopped
# A kernel without pressure stall information (Alpine's, unless started with psi=1): lmkd ends when it cannot set its triggers, and ActivityManagerService waits 3 s for it,
# its lock held, at each change of a process. Without thresholds lmkd sets none and serves
{ read -r l < /proc/pressure/memory; } 2> /dev/null || for k in partial complete; do prop ro.lmk.psi_${k}_stall_ms 0; done
# a CTS test world's adbd (ahl sandbox adbd): its properties are in the tree's test part, which the package does not have
[ -z "$AHL_TEST_ADBD" ] || [ ! -f $DV/test/adbd/build.prop ] || while IFS= read -r l; do [[ $l != [^#]*=* ]] || prop "${l%%=*}" "${l#*=}"; done < $DV/test/adbd/build.prop
# the starter's «Verbose logs» for the property service until the broker sets ahl.logs
LOGS=normal; { [ "$AHL_LOGS" = verbose ] || grep -qxF 'io.github.jimbambuli.ahl.settings logs verbose' $AHL_SYS/system/app-config 2> /dev/null; } && LOGS=verbose
prop ahl.logs $LOGS
for k in "${PK[@]}"; do printf '%s=%s\n' "$k" "${PR[$k]}"; done > $V/props.txt
cd /
# the property views an app's sandbox and the broker (system_server) show (V/propviews/DOMAIN): what AOSP's policy lets the domain read
PD="untrusted_app priv_app platform_app system_server"; VD=() L=()   # (views, as V/props)
for d in $PD; do VD+=(${AHL_VIEW}props-$d) L+=(${AHL_VIEW}props-$d $V/propviews/$d); done; mkdir "${VD[@]}"; $N/bin/links "${L[@]}"; wait $LCP
# the programs started here and the broker are the system's (uid 1000), whatever the desktop user's uid is (jni/ids_device.c); logd too: with a uid of its own all of the world's lines would seem its own to it
ID=(LD_PRELOAD=/system/lib64/libahl_d_ids.so AHL_UID=1000)
env -i PATH=/system/bin "${ID[@]}" AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=u:r:init:s0 AHL_LOGS=$LOGS \
  /system/bin/ahl_property_area serve $V/propviews $PD < $V/props.txt 2>> $AHL_LOG/device.log & PS=$!
# what the policy lets the apps' domains read of /proc, as the mounts of their sandboxes (ahl sandbox appzygote); in this sandbox' own tmpfs
/system/bin/ahl_proc_view /vendor/etc/selinux/precompiled_sepolicy /appviews untrusted_app priv_app platform_app 2>> $AHL_LOG/device.log & PVS=$!
# meanwhile, what nothing before the broker reads
# the GPU of system_server's own windows (hwui's RenderThread): a render server of its own (rust/sandbox/src/render.rs) at /dev/socket/venus
mkdir $V/venus; $N/bin/ahl sandbox render $V/venus & RS=$!; ln -s $V/venus/vtest /dev/socket/venus
# The system calls of an app's sandbox, as Flatpak's seccomp filter has them: only the socket families AF_UNSPEC, AF_UNIX, AF_INET,
# AF_INET6, AF_NETLINK (a device keeps the others from an app by SELinux, which the world has not), no namespaces and no mounts, for the zygote
# with its capabilities either (rust/sandbox/src/app.rs), and no set-user-id file, which another user of the computer could start where the data directory is not closed to him. The BPF program as bwrap takes it (--seccomp), x86_64 and aarch64 system calls only, ENOSYS for another architecture
{
  LD=0x20 JEQ=0x15 JGE=0x35 JSET=0x45 RET=0x06 ALLOW=0x7fff0000 ERRNO=0x00050000 BP=()   # BPF_LD|BPF_W|BPF_ABS, BPF_JMP|BPF_JEQ|BPF_K, JGE and JSET alike, BPF_RET|BPF_K; SECCOMP_RET_*
  ins() { local x; printf -v x '\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x' $(($1 & 255)) $(($1 >> 8)) $2 $3 $(($4 & 255)) $(($4 >> 8 & 255)) $(($4 >> 16 & 255)) $(($4 >> 24 & 255)); BP+=("$x"); }
  # A kernel that keeps no names of anonymous mappings (Fedora's) refuses them, and Scudo's malloc() then leaves EINVAL in the caller's errno: such a call succeeds, as on every device.
  # Whether it keeps them: the ones of a bionic program's own mappings
  NAMES=$((ERRNO | 0)); /system/bin/grep -qF '[anon:' /proc/self/maps && NAMES=$ALLOW
  # calls ARCH SOCKET CLONE PRCTL "OPEN..." "MODE..." REFUSED...: an architecture's part, which begins and ends with a decision of its own. OPEN (a call that makes a file) and MODE: NUMBER:ARGUMENT, its mode's
  # place in args, an OPEN's flags are the one before
  calls() { local a=$1 s=$2 c=$3 p=$4 o=$5 m=$6 n all=("${BP[@]}"); shift 6; BP=()
    ins $LD 0 0 0                                   # the call's number
    for n; do ins $JEQ 0 1 $n; ins $RET 0 0 $((ERRNO | 1)); done   # EPERM
    for n in $m; do ins $JEQ 0 4 ${n%:*}; ins $LD 0 0 $((16 + 8 * ${n#*:})); ins $JSET 0 1 0x800; ins $RET 0 0 $((ERRNO | 1)); ins $RET 0 0 $ALLOW; done   # S_ISUID
    for n in $o; do ins $JEQ 0 6 ${n%:*}; ins $LD 0 0 $((8 + 8 * ${n#*:})); ins $JSET 0 3 0x400040; ins $LD 0 0 $((16 + 8 * ${n#*:})); ins $JSET 0 1 0xc00; ins $RET 0 0 $((ERRNO | 1)); ins $RET 0 0 $ALLOW; done   # O_CREAT or O_TMPFILE with S_ISUID or S_ISGID
    for n in 435 437; do ins $JEQ 0 1 $n; ins $RET 0 0 $((ERRNO | 38)); done   # clone3, openat2, whose flags and mode are in memory: ENOSYS as an older kernel, callers then take clone and openat
    ins $JEQ 0 4 $p; ins $LD 0 0 16; ins $JEQ 0 1 0x53564d41; ins $RET 0 0 $NAMES; ins $RET 0 0 $ALLOW   # prctl(PR_SET_VMA)
    ins $JEQ 0 4 $c; ins $LD 0 0 16; ins $JSET 0 1 0x7e020000; ins $RET 0 0 $((ERRNO | 1)); ins $RET 0 0 $ALLOW   # clone with a CLONE_NEW* flag (args[0])
    ins $JEQ 1 0 $s; ins $RET 0 0 $ALLOW            # not socket
    ins $LD 0 0 16; for n in 0 1 2 10 16; do ins $JEQ 0 1 $n; ins $RET 0 0 $ALLOW; done; ins $RET 0 0 $((ERRNO | 97))   # the family (args[0]): EAFNOSUPPORT
    local part=("${BP[@]}"); BP=("${all[@]}"); ins $LD 0 0 4; ins $JEQ 0 ${#part[@]} $a; BP+=("${part[@]}"); }   # the architecture (seccomp_data.arch): another one's part follows
  # unshare, setns, mount, umount2, pivot_root, chroot; the same numbers everywhere: open_tree, move_mount, fsopen, fsconfig, fsmount, fspick, mount_setattr, open_tree_attr
  NR="428 429 430 431 432 433 442 467"
  ins $LD 0 0 0; ins $JGE 0 3 0x40000000; ins $LD 0 0 4; ins $JEQ 0 1 0xc000003e; ins $RET 0 0 $((ERRNO | 38))   # an x32 call
  # open, openat; chmod, fchmod, fchmodat, fchmodat2, creat, mknod, mknodat (io_uring: AOSP's own filter)
  calls 0xc000003e 41 56 157 "2:2 257:3" "90:1 91:1 268:2 452:2 85:1 133:1 259:2" 272 308 165 166 155 161 $NR   # AUDIT_ARCH_X86_64
  calls 0xc00000b7 198 220 167 "56:3" "52:1 53:2 452:2 33:2" 97 268 40 39 41 51 $NR                            # AUDIT_ARCH_AARCH64
  ins $RET 0 0 $((ERRNO | 38))
  printf -v x %s "${BP[@]}"; printf "$x" > $V/app-seccomp.bpf
}
# init.rc's /data directories the services expect, and /data/local/tmp, where a test's shell command writes for a service's to read:
# anr (the reports of apps that do not respond; ActivityManager keeps 64 of a day), misc/profman (`pm snapshot-profile`),
# misc/connectivityblobdb (WifiKeystore), app-metadata (an updated system app's safety label), cache (Environment.getDownloadCacheDirectory)
ahl_shared
mkdir -p $AHL_REG $AHL_APPS $AHL_SYS/system $AHL_SYS/tombstones $AHL_SYS/anr $AHL_SYS/cache $AHL_SYS/app-metadata $AHL_SYS/dalvik-cache $AHL_SYS/app-staging $AHL_SYS/fonts/files $AHL_SYS/fonts/config $AHL_SYS/misc/appcompat $AHL_SYS/misc/network_watchlist $AHL_SYS/misc/surfaceflinger $AHL_SYS/misc/adb $AHL_SYS/misc/profman $AHL_SYS/misc/connectivityblobdb $AHL_STORE $AHL_LOG $AHL_RUN/sock $AHL_SHELL/local/tmp
chmod 0751 $AHL_SYS/app-staging; chmod 0775 $AHL_SYS/anr $AHL_SYS/tombstones; chmod 0770 $AHL_SYS/cache $AHL_SYS/misc/profman $AHL_SYS/misc/connectivityblobdb; chmod 0700 $AHL_SYS/app-metadata $AHL_SYS/misc/surfaceflinger
[ -e $AHL_SYS/app ] && [ ! -L $AHL_SYS/app ] || ln -sfn $AHL_REG $AHL_SYS/app   # (anew: the data directory may have been moved)
# /data/resource-cache: idmap2d's idmaps, which every app reads
mkdir -p $AHL_SYS/resource-cache
# /data/user/0 is a relative link to /data/data as vold makes it, so that it resolves alike outside the sandbox; an older world's
# user/0 directory becomes data
[ -d $AHL_SYS/user/0 ] && [ ! -L $AHL_SYS/user/0 ] && [ ! -e $AHL_SYS/data ] && mv -T $AHL_SYS/user/0 $AHL_SYS/data
mkdir -p $AHL_SYS/data $AHL_SYS/user; [ -L $AHL_SYS/user/0 ] || ln -s ../data $AHL_SYS/user/0
# the global dalvik-cache of its ISA, where artd writes the code of read-only partitions; the broker is the system server without a zygote
ISA=$(uname -m); ISA=${ISA/aarch64/arm64}; mkdir -p $AHL_SYS/dalvik-cache/$ISA; chmod 0711 $AHL_SYS/dalvik-cache/$ISA
# the APEXes' data directories, which apexd and vold make on a device and modules assume (WifiConfigStore.createFile)
VD=(); for a in $DV/apex/*/; do n=${a%/}; n=${n##*/}; [ "${n#*@}" = "$n" ] || continue
  VD+=($AHL_SYS/misc/apexdata/$n $AHL_SYS/misc_de/0/apexdata/$n $AHL_SYS/misc_ce/0/apexdata/$n); done; mkdir -p "${VD[@]}"
world_link $AHL_SYS /data
# The shared storage, vold's emulated volume (StandIns.Vold): user N's at /data/media/N, storage/N of the data directory
# (AHL_STORE), with a device's links /storage/self/primary and /sdcard; an older world's storage/ content moves to storage/0
if [ ! -d $AHL_STORE/0 ]; then mkdir -p $AHL_STORE/.0
  for e in $AHL_STORE/* $AHL_STORE/.[!.]*; do [ -e "$e" ] && [ "$e" != $AHL_STORE/.0 ] && mv "$e" $AHL_STORE/.0/; done; mv $AHL_STORE/.0 $AHL_STORE/0; fi
[ -L $AHL_SYS/media ] && ln -sfn $AHL_STORE $AHL_SYS/media || { rmdir $AHL_SYS/media/0 $AHL_SYS/media 2> /dev/null; [ ! -e $AHL_SYS/media ] && ln -s $AHL_STORE $AHL_SYS/media; } \
  || { log "$AHL_SYS/media is not empty: the shared storage is $AHL_STORE"; exit 2; }
mkdir -p /storage/self; world_link $AHL_STORE /storage/emulated; ln -s /storage/emulated/0 /storage/self/primary; ln -s /storage/self/primary /sdcard
# The desktop's folders (XDG) are user 0's Download, Documents, Pictures, Music and Movies unless AHL Settings switched one off:
# the folder is then a symlink to the desktop's, shown to the system's packages alone (apps reach it through
# MediaProvider and friends, as scoped storage). The world's own folder is kept aside in storage/.world/0; nothing is copied;
# none where the desktop has no such folder (layout.sh xdg_dir). AHL_FOLDERS: shown (ANDROID=DESKTOP:...); AHL_DESKTOP_DIRS: all there are
AHL_FOLDERS=; AHL_DESKTOP_DIRS=; KW=$AHL_STORE/.world/0
for f in Download:DOWNLOAD:downloads Documents:DOCUMENTS:documents Pictures:PICTURES:pictures Music:MUSIC:music Movies:VIDEOS:videos; do n=${f%%:*} k=${f#*:} k=${k%:*} s=${f##*:} l=$AHL_STORE/0/${f%%:*}
  d=$(xdg_dir $k); [ -z "$d" ] || AHL_DESKTOP_DIRS+=${AHL_DESKTOP_DIRS:+:}$n=$d
  ! grep -qxF "io.github.jimbambuli.ahl.settings $s off" $AHL_SYS/system/app-config 2> /dev/null || d=
  if [ -n "$d" ] && [ ! -L $l ] && [ -e $l ] && [ -e $KW/$n ]; then log "folders: $n: $l and $KW/$n both there, the world's own"; d=; fi
  if [ -n "$d" ]; then
    [ -L $l ] || { [ ! -e $l ] || { mkdir -p $KW; mv -T $l $KW/$n; }; }
    ln -sfn -- "$d" $l; AHL_FOLDERS+=${AHL_FOLDERS:+:}/storage/emulated/0/$n=$d; log "folders: $n is the desktop's"
  elif [ -L $l ]; then unlink $l; if [ -d $KW/$n ]; then mv -T $KW/$n $l; else mkdir $l; fi
  fi
done
export AHL_FOLDERS AHL_DESKTOP_DIRS; [ -z "$AHL_FOLDERS" ] || PATHS+=:$AHL_FOLDERS
answers
# Sensors: those the desktop has now (native/sensors.c) are the world's sensors HAL list and hardware features, else none; later ones are dynamic sensors
for n in light proximity magnetic_field:compass; do
  if grep -qx ${n%:*} $V/sensors; then mkdir -p $WP/product/etc/permissions; n=${n#*:}
    printf '<permissions>\n    <feature name="android.hardware.sensor.%s" />\n</permissions>\n' $n > $WP/product/etc/permissions/android.hardware.sensor.$n.xml; fi
done
# Bluetooth: the adapter is the desktop's (BlueZ); the features bluetooth and bluetooth_le are the product's on every desktop
# (a named deviation as Wi-Fi's). V/bluetooth tells the broker whether an adapter exists and is powered; later ones need a restart
# Location: the network provider is AHL Settings' (the desktop's location or a place set by hand, ahl.HostLocation: mode desktop,
# manual, gps). The GPS feature only with mode gps and a place, or mode desktop on a satellite receiver (never with manual, so the
# two places never differ); a change of the mode is there with the next start
LF=$AHL_SYS/system/ahl-location
if [ -f $LF ] && { { grep -qx 'mode gps' $LF && grep -q '^lat ' $LF && grep -q '^lon ' $LF; } || { ! grep -q '^mode ' $LF && grep -qx 'gnss 1' $LF; }; }; then
  mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.location" />\n    <feature name="android.hardware.location.gps" />\n</permissions>\n' \
    > $WP/product/etc/permissions/android.hardware.location.gps.xml; fi
# Fingerprint: with a fprintd device now the world has android.hardware.fingerprint and AHL's fingerprint HAL, else none, as a
# device without a reader; a reader that comes later is there with the next start
if grep -qx fingerprint $V/fprint; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.fingerprint" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.fingerprint.xml; fi
# NFC: with a contactless smart card reader of pcscd's now the world has NFC, its app and AHL's NFC HAL, else none of it, as a device
# without NFC; a reader that comes later is there with the next start. No card emulation: none of its features
if grep -q '^nfc ' $V/nfc; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.nfc" />\n    <feature name="android.hardware.nfc.any" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.nfc.xml; fi
# whether its app is persistent follows from the feature as the PackageManager parses it (persistentWhenFeatureAvailable): not from its cache of a world of the other kind
n=$(grep -c '^nfc ' $V/nfc) || true; [ "$(cat $AHL_SYS/system/ahl_nfc 2> /dev/null)" = "${n/[1-9]*/1}" ] || { rm -f $AHL_SYS/system/package_cache/*/NfcNciApex*; echo "${n/[1-9]*/1}" > $AHL_SYS/system/ahl_nfc; }
# Cameras: with a PipeWire camera now the world has camera and camera.front, else neither; camera.external and camera.any stay
# (a later camera is listed at once, the two features need a restart)
if grep -qx camera $V/camera; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.camera" />\n    <feature name="android.hardware.camera.front" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.camera.xml
  # its recording profiles: the product's in a size the camera has (CamcorderProfile promises sizes the camera takes); MediaProfiles reads /product first
  awk 'FNR == NR { if ($1 == "size") has[$2] = 1; next } /<EncoderProfile / { b = ""; inb = 1; keep = 0 }
    inb && match($0, /width="[0-9]+" height="[0-9]+"/) { split(substr($0, RSTART, RLENGTH), a, "\""); keep = (a[2] "x" a[4]) in has }
    inb { b = b $0 "\n"; if (/<\/EncoderProfile>/) { inb = 0; if (keep) { printf "%s", b; n++ } }; next } { print } END { exit !n }' \
    $V/camera /vendor/etc/media_profiles_V1_0.xml > $V/profiles.xml && cp $V/profiles.xml $WP/product/etc/media_profiles_V1_0.xml \
    || log "camera: no recording profile in its sizes, all of the product's stay"; fi
# Telephony: with a ModemManager modem now the world has the telephony features and AHL's radio HAL (SIM, network, signal, SMS), else
# none; no calls or mobile data (the data connection is NetworkManager's). A modem that comes later needs a restart. The device's
# SMS/voice/data abilities are these features, its first API level being 35
if grep -qx modem $V/modem; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.telephony" />\n    <feature name="android.hardware.telephony.radio.access" />\n    <feature name="android.hardware.telephony.subscription" />\n    <feature name="android.hardware.telephony.messaging" />\n</permissions>\n' \
    > $WP/product/etc/permissions/android.hardware.telephony.xml; fi
# USB host: with a device of the desktop's USB portal now (a root hub counts) the world has android.hardware.usb.host and
# UsbService, else neither; each device is opened only with the user's yes
if grep -q '^(\[(' $V/usb; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.usb.host" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.usb.host.xml; fi
# Printing: with the desktop's Print portal the world has android.software.print and PrintManagerService (its dialog and printers are
# the desktop's), else neither: PrintManager.print() gives no job, as on a device without printing
if grep -q uint32 $V/print; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.software.print" />\n</permissions>\n' > $WP/product/etc/permissions/android.software.print.xml; fi
# waits at most $2 s for a socket (the property service makes every domain's views first) and no longer than its server $3 lives
await_socket() { local t0=$SECONDS; while [ ! -S $1 ] && [ $((SECONDS - t0)) -lt $2 ] && { [ -z "$3" ] || kill -0 $3 2> /dev/null; }; do sleep 0.01; done
  [ $((SECONDS - t0)) -lt 2 ] || log "$1 after $((SECONDS - t0)) s (load $(cut -d' ' -f1 /proc/loadavg))"; [ -S $1 ]; }
await_socket /dev/socket/property_service 60 $PS || { log "no property service ($(kill -0 $PS 2> /dev/null && echo "still starting after 60 s" || echo "ended"))"; exit 1; }
ln -s property_service /dev/socket/property_service_for_system
ENV=(); while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $DV/init.environ.rc; ENV+=(DOWNLOAD_CACHE=/data/cache)   # (init.rc's own export)
E0=(env -i PATH=/system/bin HOME=$V/home "${ID[@]}" "${ENV[@]}")
# (statsd does not run here; its socket is kept by logd)
$N/bin/discard /dev/socket/statsdw env -i PATH=/system/bin "${ID[@]}" /system/bin/logd 2>> $AHL_LOG/device.log &
# its sockets before any other service logs: init makes them before logd starts, a line of an earlier writer was dropped
await_socket /dev/socket/logdw 60 || log "no logd socket"
# init.rc: the levels of the SDK extensions from the APEXes' versions (build.version.extensions.*); beside it aconfigd (below)
{ "${E0[@]}" /apex/com.android.sdkext/bin/derive_sdk 2>> $AHL_LOG/device.log || log "derive_sdk: rc $?"
  "${E0[@]}" /apex/com.android.sdkext/bin/derive_classpath $WP/classpath.env 2>> $AHL_LOG/device.log; } & DS=$!
# aconfigd.rc: the flag storage the services read; maps and boot in WP, links where aconfigd writes; its overrides stay its own.
# Made in this sandbox's tmpfs and copied: aconfigd syncs each of its files to the disk, which these, made anew at every start, need not be
mkdir -p /metadata/aconfig/flags /metadata/aconfig/maps /metadata/aconfig/boot
"${E0[@]}" /system/bin/aconfigd-system platform-init 2>> $AHL_LOG/device.log || log "aconfigd-system platform-init: rc $?"
"${E0[@]}" /apex/com.android.configinfrastructure/bin/aconfigd-mainline init 2>> $AHL_LOG/device.log || log "aconfigd-mainline init: rc $?"
mkdir $WP/aconfig; mv /metadata/aconfig/maps /metadata/aconfig/boot $WP/aconfig/; mv /metadata $V/metadata
$N/bin/links $WP/aconfig/maps $V/metadata/aconfig/maps $WP/aconfig/boot $V/metadata/aconfig/boot; world_link $V/metadata /metadata
wait $DS
CP=(); while read -r k n v; do [ "$k" = export ] && CP+=("$n=$v"); done < $WP/classpath.env
printf '%s\n' "${ENV[@]}" "${CP[@]}" > $WP/environ
# what Vulkan and OpenGL ES the world has (below), asked meanwhile
$N/bin/ahl sandbox render-ready $V/venus $RS || exit 1
{ timeout 20 "${E0[@]}" /system/bin/ahl_vulkan_features > $V/vulkan 2>> $AHL_LOG/device.log || { r=$?; log "vulkan: not asked (rc $r)"; [ $r != 1 ] || echo "devices 0" > $V/vulkan; }; } & GPU=$!
{ timeout 20 "${E0[@]}" /system/bin/ahl_gles_version > $V/gles 2>> $AHL_LOG/device.log || { r=$?; log "gles: not asked (rc $r)"; [ $r != 1 ] || : > $V/gles.none; }; } & GPU+=" $!"
# The build compiles the boot classpath and system_server for ART's collector on userfaultfd. Where the kernel has none (Alpine's for x86-64) ART takes another one and leaves that code out:
# AOSP's odrefresh then compiles it for this kernel, once, as odsign has it do on a device; it sees by itself when an update of AHL makes it old
unset AHL_BOOT_IMAGE; BO=(); BI=$AHL_SYS/misc/apexdata/com.android.art/dalvik-cache; [ ! -L $BI ] || rm $BI
if $N/bin/ahl_check kernel 2> /dev/null | grep -qx "userfaultfd no"; then
  t=$(date +%s%N); mkdir -p $BI $AHL_SYS/misc/odrefresh
  odr() { local r=0; "${E0[@]}" "${CP[@]}" /apex/com.android.art/bin/odrefresh "$@" 2>> $AHL_LOG/device.log || r=$?; return $r; }
  r=0; odr --check || r=$?
  if [ $r = 79 ]; then   # kCompilationRequired. As for CompOS, whose files have no SELinux labels either: into a directory beside it, in its place once whole
    log "boot image: compiled for a kernel without userfaultfd, once"; [ ! -e $AHL_RUN/splash ] || echo first >> $AHL_RUN/splash
    PI=${BI%/*}/compos-pending; rm -rf --one-file-system $PI; r=0; odr --compilation-os-mode --dalvik-cache=compos-pending --force-compile || r=$?
    [ $r != 80 ] || { r=0; rm -rf --one-file-system $BI && mv $PI $BI && odr --check || r=$?; }   # kCompilationSuccess
  fi
  # what odsign then sets on a device: ART trusts the directory
  if [ $r = 0 ]; then export AHL_BOOT_IMAGE=1; "${E0[@]}" /system/bin/setprop odsign.verification.success 1 || log "boot image: setprop: rc $?"
    log "boot image: ready after $(( ($(date +%s%N) - t) / 1000000 )) ms, $(du -sm $BI | cut -f1) MB"
  else log "boot image: odrefresh: rc $r"; fi
else   # one of this start in a view, relocated at a random address: the broker and every zygote load it as it is and share its pages; else each would relocate its own
  rm -rf --one-file-system $BI; mkdir -p ${AHL_VIEW}boot ${BI%/*}; ln -s ${AHL_VIEW}boot $BI; t=$(date +%s%N)
  if AHL_BOOT_IMAGE=$("${E0[@]}" "${CP[@]}" /system/bin/relocate_boot_image /data/misc/apexdata/com.android.art/dalvik-cache 2>> $AHL_LOG/device.log) && [ -n "$AHL_BOOT_IMAGE" ]; then
    export AHL_BOOT_IMAGE; BO=(-Ximage:$AHL_BOOT_IMAGE -Xnorelocate); "${E0[@]}" /system/bin/setprop odsign.verification.success 1 || log "boot image: setprop: rc $?"
    log "boot image: relocated in $(( ($(date +%s%N) - t) / 1000000 )) ms"
  else unset AHL_BOOT_IMAGE; log "boot image: not relocated, each process relocates its own"; fi
fi
# as init.rc: SurfaceFlinger keeps its shaders there, and waits 5 s for this property
"${E0[@]}" /system/bin/setprop service.sf.cache_dir_available 1 || log "SurfaceFlinger's shader cache: setprop: rc $?"
# every process finds the service manager socket at the same path, fd 5; the broker is the service manager itself, its fd 5 only marks the path
: > $V/marker; ln -s /proc/self/fd/5 /dev/socket/rpc_servicemanager
# the broker keeps the desktop session's environment and AHL_*, plus the device's init environment, but no glibc loader variables
# (the bionic linker reads them too). Preloaded for it alone (AHL_PRELOAD_ONCE): thread priorities without rights (libahl_d_prio), /dev/uinput without the kernel (libahl_d_uinput) and
# the world's symlinks as mount points (AHL_PATHS), so that canonical paths stay under them as on a device. Its SELinux decisions
# (AHL_SELINUX_*) are not inherited by the processes it starts. PATH: its glibc helpers use the host's or runtime's /usr/bin.
# Vulkan: the features of what Vulkan in the world has (Mesa's Venus over this render server), asked before the PackageManager reads them; none without a GPU device
wait $GPU || true   # (above)
f=; while read -r k n; do case $k in level|version|compute) [ -n "$n" ] && [ "$n" -ge 0 ] && f="$f    <feature name=\"android.hardware.vulkan.$k\" version=\"$n\" />\n";; esac; done < $V/vulkan
[ -n "$f" ] && { mkdir -p $WP/product/etc/permissions; printf "<permissions>\n$f</permissions>\n" > $WP/product/etc/permissions/android.hardware.vulkan.xml; }
log "vulkan: $(tr '\n' ';' < $V/vulkan)"
# OpenGL ES: ro.opengles.version and the aep feature of what GLES in the world has (ANGLE on Venus), asked before system_server reads them; none where no context can be made
n=; while read -r k v; do [ "$k" = version ] && [[ $v =~ ^[0-9]+$ ]] && n=$v; done < $V/gles
# Without a context SurfaceFlinger ends again and again (a kernel without sync files, as a distribution's cloud kernel; a driver that lacks an extension): said at once
{ [ ! -e $V/gles.none ] && ! grep -qx "devices 0" $V/vulkan; } || { log "no window can show: Android's graphics do not run with the Vulkan driver of this computer ($(sed -n 's/^device \(.*\) api .*/\1/p' $V/vulkan | paste -sd, | grep . || echo none found)); in a virtual machine use the distribution's normal kernel, not its cloud kernel"; exit 1; }
[ -z "$n" ] || "${E0[@]}" /system/bin/setprop ro.opengles.version $n || log "gles: setprop: rc $?"
grep -qx 'aep 1' $V/gles && { mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.opengles.aep" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.opengles.aep.xml; }
log "gles: $(tr '\n' ';' < $V/gles) ro.opengles.version $(env -i /system/bin/getprop ro.opengles.version)" &
# the reader (ahl sandbox reader) keeps a read-only descriptor handed to an app of another uid group read only; ends with this sandbox
mkdir -p ${AHL_VIEW}reader ${AHL_VIEW}copies ${AHL_VIEW}fuse; export AHL_STORAGE=${AHL_VIEW}fuse/sock AHL_READER=${AHL_VIEW}reader/sock AHL_READER_COPIES=${AHL_VIEW}copies
$N/bin/ahl sandbox reader $AHL_READER >> $AHL_LOG/reader.log 2>&1 < /dev/null &
# a CTS test world (tests/cts): its adbd and test networks are the tree's test part, which the package does not have. TT: the broker's further preload, TC: its further classes
TT= TC=; [ -z "$AHL_TEST_ADBD$AHL_TEST_TAPS" ] || [ ! -f $DV/test/adbd/world.sh ] || . $DV/test/adbd/world.sh
wait $PVS || { log "no view of /proc for the apps' sandboxes (ahl_proc_view)"; exit 1; }
# /product as an app's sandbox mounts it: what is a link into the system's is mounted there, so that its canonical path is below /product
product_view() { local f; for f in $1/*; do if [ -d $f ] && [ ! -L $f ] && [ -n "$(find $f -type l -print -quit)" ]; then product_view $f; else printf '%s\n' --ro-bind $f /product${f#$WP/product}; fi; done; }
product_view $WP/product > /appviews/product
# from here on the property area is what AOSP's policy lets system_server read, and odsign's result, which AndroidRuntime reads as zygote before trusting the boot image
PV=$(readlink -f $V/propviews/system_server); ln ${AHL_VIEW}props/u:object_r:odsign_prop:s0 $PV/; ln -sfn $PV /dev/__properties__
# only the broker holds AHL_RUN/alive.lock (fd 6, not inherited): its sockets stay behind when it crashes, so a command in that
# time sees no broker, waits for this sandbox to end and starts the next one (ahl start_broker)
( flock 6; exec env -u LD_LIBRARY_PATH "${ID[1]}" ${ID[0]}:/system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_uinput.so$TT AHL_PRELOAD_ONCE=1 "AHL_PATHS=$PATHS:/dev/__properties__=$PV:/data/app=$(readlink -f $AHL_REG)" AHL_DESKTOP_HOME=$HOME HOME=$V/home "${ENV[@]}" "${CP[@]}" \
  PATH=$([ ! -d $T/bin ] || echo $T/bin:)/usr/bin:/bin:/system/bin AHL_B=$B AHL_N=$(readlink -f $T/own) \
  AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=u:r:system_server:s0 \
  /system/bin/app_process64 "${BO[@]}" -Djava.class.path=$B/broker.dex$TC /system/bin ahl.D broker $AHL_RUN/sock 5< $V/marker ) 6> $AHL_RUN/alive.lock &
bp=$!; trap : TERM   # SIGTERM (to all at a session's end): the wait returns, the broker writes and ends as below
wait -n $bp $PS || true
# a reboot of the world (AHL Settings' «Restart»: sys.powerctl "reboot,REASON"): ahl starts it anew after this one
case $("${E0[@]}" /system/bin/getprop sys.powerctl) in reboot,ahl-*) p=$("${E0[@]}" /system/bin/getprop sys.powerctl); echo "${p#reboot,ahl-}" > $AHL_RUN/restart; log "sys.powerctl: $p";; esac
# init's shutdown: the broker gets SIGTERM, as init sends its services, and 5 s
if kill -0 $bp 2> /dev/null; then log "sys.powerctl: the broker ends"; kill -TERM $bp; for i in $(seq 50); do kill -0 $bp 2> /dev/null || break; sleep 0.1; done; fi
log "the broker ended, ending the sandbox"
kill $(jobs -p) 2> /dev/null || true   # the reader and the render server have a pid namespace of their own and no reason to end by themselves
# a sandbox with its own pid namespace inside this one ends by itself now, and its bwrap reports that to the bwrap outside;
# killed from here it cannot, and the one outside would wait for ever, an orphan of the user's session. At most 5 s
ns=$(readlink /proc/self/ns/pid)
for i in $(seq 50); do o=; for p in /proc/[0-9]*/ns/pid; do q=$(readlink $p 2> /dev/null) && [ "$q" != "$ns" ] && o=1 && break; done; [ -z "$o" ] && break; sleep 0.1; done
# every process of this sandbox's pid namespace, not this shell
kill -KILL -1 2> /dev/null || true
