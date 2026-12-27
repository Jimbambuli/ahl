#!/bin/bash
# Smoke test "device": the device-ART path as ahl starts it (broker/device-world.sh), in a sandbox like the world's (broker/host.sh) (writable tmpfs root and /dev, read-only /usr, no capabilities, tree at /app/ahl): symlink world, property service, logd, derive_classpath and the broker in the device ART up to "broker: serving".
# Checks the device boot image is mapped (ART silently runs without one if it rejects it), no linker refusal, and under nice 19 a priority the kernel refuses (RLIMIT_NICE 0) succeeds without effect (libahl_d_prio).
# usage: device.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; H=$O/home; mkdir -p $H
rm -f $O/bootimage.txt   # of an earlier run in this OUTDIR (build keeps its log directory)
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H)   # udmabuf, /dev/dri (the render servers), /sys: as ahl (world_sandbox)
# the tree at /app/ahl with real directories: the linker checks a library's namespace at its realpath, which the world's ld.config.txt permits (components/device.sh)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 600); do grep -q "broker: serving /" '$O'/broker.log && break; kill -0 $w || break; sleep 0.1; done
  for p in /proc/[0-9]*; do [ "$(readlink $p/exe)" = /app/ahl/device/system/bin/app_process64 ] && tr "\0" " " < $p/cmdline | grep -q "ahl.D broker" \
    && grep -oE "[^/ ]+[.]art$" $p/maps | LC_ALL=C sort -u > '$O'/bootimage.tmp && mv '$O'/bootimage.tmp '$O'/bootimage.txt; done   # the broker only, whole
  wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 600); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
for i in $(seq 50); do [ -s $O/bootimage.txt ] && break; sleep 0.1; done
for i in $(seq 50); do grep -q 'ahl: niceness .* refused' $O/broker.log && break; sleep 0.1; done
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART" "grep -q 'broker: serving /' $O/broker.log"
chk "property service, logd and derive_classpath ran" "[ -s $H/run/device/pub/classpath.env ] && grep -q 'serving /dev/socket/property_service' $H/log/device.log"
chk "the broker runs with the device build's boot image" "[ -s $O/bootimage.txt ] && [ -z \"\$(LC_ALL=C ls $T/device/system/framework/x86_64/ | grep '^boot.*[.]art$' | LC_ALL=C comm -23 - $O/bootimage.txt)\" ]"
chk "a refused thread priority succeeds without effect" "grep -q 'ahl: niceness .* refused' $O/broker.log && ! grep -q 'Cannot set priority' $O/broker.log"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/device.log"
kill -KILL -- -$BW 2>/dev/null; sleep 1
chk "every process ended with the broker" "! pgrep -f 'ahl.D broker /data/app $H' > /dev/null && ! pgrep -f 'ahl_property_area serve' -s $BW > /dev/null"
cat $O/summary.txt; exit $ok
