#!/bin/bash
# Smoke test "otheruid": the world of a desktop user whose uid is not 1000, Android's uid of the system, natively. Parts of this list run again in a user
# namespace with one uid, so that the kernel, the buses and the files have it as they have that user's: 1001 with a primary group of another number,
# 10000, Android's first app uid, and the uid Android gives an app installed here, which the desktop user must not be taken for
# usage: otheruid.sh TREE OUTDIR   env AHL_SETTINGS_APK (part lock)    exit 0 if all checks hold (OUTDIR/summary.txt); each part's own output is in OUTDIR/PART-UID (pkg: pUID)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; ok=0; : > $O/summary.txt
export AHL_LOGS=verbose
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
# as UID GID COMMAND...: the user's namespace, with the user's entries in passwd and group
N=$(id -un)
as() { local u=$1 g=$2; shift 2
  bwrap --die-with-parent --unshare-user --uid $u --gid $g --dev-bind / / --ro-bind-data 11 /etc/passwd --ro-bind-data 12 /etc/group "$@" \
    11< <(grep -v "^$N:" /etc/passwd; echo "$N:x:$u:$g::$HOME:/bin/bash") 12< <(grep -vE "^$N:|^[^:]*:[^:]*:$g:" /etc/group; echo "$N:x:$g:"); }
# part UID GID NAME WHAT: a part's script under that uid
part() { local d=$O/$3-$1 l=$LANG r s
  s=("$B/$3.sh" "$T" "$d"); [ $3 != pkg ] || { d=$O/p$1; s=("$B/pkg.sh" "$T" "$d" "$B/pkgtest.sh"); l=de_DE.UTF-8; }   # (p: its data directory is below, whose path may have 78 bytes)
  mkdir -p $d; as $1 $2 env LANG=$l bash "${s[@]}" > $d.txt 2>&1; r=$?
  chk "uid $1: $4 ($3)$([ $r = 0 ] || grep -h '^FAIL' $d.txt | sort -u | head -3 | sed 's/^FAIL/;/' | cut -c1-120 | tr '\n' ' ')" "[ $r = 0 ]"; }
# the library alone (jni/ids_device.c): KERNEL-UID's file, a file of another user, a change of owner to the system's and to an app's uid
DV=$(readlink -f $T/device); echo x > $O/file
lib() { as $1 $2 bwrap --unshare-user --uid $1 --gid $2 --ro-bind $DV/system /system --ro-bind $DV/apex /apex --ro-bind $DV/linkerconfig /linkerconfig --proc /proc --dev /dev --bind $O /o --ro-bind /etc/hostname /other \
  --clearenv --setenv PATH /system/bin --setenv LD_PRELOAD /system/lib64/libahl_d_ids.so ${3:+--setenv AHL_UID $3} /system/bin/sh -c \
  'echo "id $(id -u) $(id -g)"; echo "file $(stat -c "%u %g" /o/file)"; echo "other $(stat -c %u /other)"; chown 1000:1000 /o/file && echo "system ok"; chown 10123 /o/file 2> /dev/null || echo "app refused"' 2>&1; }
lib 10000 10000 1000 > $O/lib.txt; lib 1001 100 1000 > $O/lib2.txt; lib 10000 10000 > $O/lib3.txt
chk "the library: the kernel's uid 10000 and what it owns read as 1000, another user's file does not; the owner may be the system, not an app" \
  "[ \"\$(tr '\n' ';' < $O/lib.txt)\" = 'id 1000 1000;file 1000 1000;other 65534;system ok;app refused;' ]"
chk "... the same with the uid 1001 and the group 100" "cmp -s $O/lib.txt $O/lib2.txt"
chk "... without AHL_UID the kernel's are kept" "grep -qx 'id 10000 10000' $O/lib3.txt && grep -qx 'file 10000 10000' $O/lib3.txt"
part 1001 100 pkg "apps installed, started from their entries, a WebView app, removed"
part 1001 100 persist "restarts on the same data"
L=$O/p1001/run/ahl.outside/log/broker.log
chk "uid 1001: the broker is the system's uid 1000, every step of its start ok, its own services have that uid by its pid" \
  "grep -q 'broker pid [0-9]* uid 1000 ' $L && ! grep -q 'system services: step [a-z_]* FAILED' $L && grep -q 'IHealth/default added by uid 1000 pid [0-9]* (getUidForPid 1000)' $L"
part 10000 10000 pkg "apps installed, started from their entries, a WebView app, removed"
part 10000 10000 shell "the shell's commands"
part 10000 10000 iso "isolated processes"
part 10000 10000 webview "a WebView with its renderer"
part 10000 10000 audiotrack "sound"
part 10000 10000 keyctx "keystore2 decides by the caller, an app reaches its own keys alone"
part 10000 10000 lock "the screen lock and keys bound to it"
part 10000 10000 pidns "two apps apart from each other and from the system"
uid_of() { grep -hoE "zygote of io.github.jimbambuli.ahl.isoapp uid [0-9]+" $1/broker.log | sed 's/.* //' | head -1; }
A=$(uid_of $O/pidns-10000)
chk "an installed app's uid is known: $A" "[ '${A:-0}' -gt 10000 ]"
part ${A:-10050} ${A:-10050} pidns "the same with the desktop user's uid the number Android gives one of the two apps"
chk "... it was that app's: $A" "[ -n '$A' ] && [ \"\$(uid_of $O/pidns-$A)\" = $A ]"
cat $O/summary.txt; exit $ok
