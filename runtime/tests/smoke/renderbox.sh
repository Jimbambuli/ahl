#!/bin/bash
# Smoke test "renderbox": what a render server, which works on what an app sends it, may ask of the kernel (rust/sandbox/src/filter.rs render): renderbox.py runs in its sandbox, in
# the place of ahl_check, once as with a driver whose calls are measured, once as with another one (a device file AHL does not know). And the driver of this machine answers under both.
# No world is started.
# usage: renderbox.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); H=$(mktemp -d /tmp/ahl-renderbox.XXXXXX); mkdir -p $H/{home,xdg,ahl,tree}; chmod 700 $H/xdg
export HOME=$H/home XDG_RUNTIME_DIR=$H/xdg AHL_HOME=$H/ahl LANG=C.UTF-8 PATH=$T/bin:$PATH
unset WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS AHL_GPU_DEVICES AHL_TREE AHL_B AHL_N AHL_RUN AHL_REAL VK_DRIVER_FILES VK_ICD_FILENAMES
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
trap 'rm -rf --one-file-system $H' EXIT
for f in $T/*; do [ ${f##*/} = own ] || ln -s $(readlink -f $f) $H/tree/${f##*/}; done
cp -r $(readlink -f $T/own) $H/tree/own; chmod -R u+w $H/tree/own; cp $(dirname $(readlink -f $0))/renderbox.py $H/tree/own/bin/ahl_check; chmod +x $H/tree/own/bin/ahl_check
# of this machine's cards: is each driver one that is measured?
other=; for d in /sys/class/drm/renderD*/device/driver; do case $(basename "$(readlink $d)") in amdgpu | i915 | msm* | '') ;; *) other=1 ;; esac; done; ! ls /dev/nvidia* /dev/kgsl* > /dev/null 2>&1 || other=1
driver() { AHL_TREE=$1 timeout 60 $1/own/bin/ahl sandbox driver; }
driver $H/tree > $O/measured.txt 2> $O/measured.err; AHL_GPU_DEVICES=/dev/zero driver $H/tree > $O/other.txt 2> $O/other.err
driver $T > $O/driver.txt 2>&1; AHL_GPU_DEVICES=/dev/zero driver $T > $O/driver-other.txt 2>&1
is() { local f=$O/$1.txt e=$2 n; shift 2; for n; do grep -qx "$n $e" $f || { echo "$n: $(sed -n "s/^$n //p" $f), not $e"; return 1; }; done; }
large="bpf perf_event_open userfaultfd keyctl io_uring_setup process_vm_readv ptrace mount"
goes="socket-unix chmod thread program"
if [ -z "$other" ]; then
  chk "a driver that is measured: no call the kernel has large code for ($(is measured ENOSYS $large clone3 unshare-user))" "is measured ENOSYS $large clone3 unshare-user > /dev/null"
  chk "... sockets of the kind it has alone" "is measured EAFNOSUPPORT socket-inet socket-netlink > /dev/null"
else echo "ok   a card here whose driver is not measured: the other filter alone" >> $O/summary.txt; fi
chk "another driver: neither ($(is other EPERM $large unshare-user))" "is other EPERM $large unshare-user > /dev/null && is other ENOSYS clone3 > /dev/null"
for f in measured other; do
  chk "$f: threads, programs, files and sockets with a path go ($(is $f 0 $goes))" "is $f 0 $goes > /dev/null"
  chk "$f: no file with a set-user-id bit" "is $f EPERM chmod-setuid > /dev/null"
done
chk "the machine's driver answers under both: $(grep -m1 -E "^(gpu|cpu) " $O/driver.txt)" "grep -qE '^(gpu|cpu) ' $O/driver.txt && diff $O/driver.txt $O/driver-other.txt > /dev/null"
cat $O/summary.txt; exit $ok
