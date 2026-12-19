#!/bin/bash
# Smoke test "devhal": the HALs of the device world on the device-ART path (AHL draft 7.1 §3, §7, §18), started as
# ahl starts the broker there (broker/device-world.sh, in a sandbox like the one of part device):
#  - the device build's HALs (allocator, health, lights, power: bionic, the world's vendor/etc/init and vintf) start on the
#    first lookup of a declared instance (ahl.Hals, box.sh hal), each in a sandbox of its own as its init user, and add
#    their instances over the broker's service manager; the first lookup is one of the system services of the list
#    (data/system-services.txt: PowerManagerService, LightsService, BatteryService, SurfaceFlinger), before the shell's;
#  - the list's native services (surfaceflinger, keystore2) start before its steps, as init starts them;
#  - AHL's audio HAL (ahl_audio_hal, data/ahl_audio_hal.rc and .xml) starts with them as a glibc program of the world's
#    host/ part: the runtime's libc, libahlprio.so for thread priorities, the PipeWire socket the launcher names
#    (AHL_PIPEWIRE: a private PipeWire here, never the user's), no bionic preload and none of the device world's environment;
#    it adds IModule/default, IModule/r_submix, IConfig/default and IHalAdapterVendorExtension/default as uid audioserver;
#  - the shell (uid 2000) finds every instance; every HAL ends with the broker;
#  - the HALs' transport, RPC binder in the place of the kernel's (device/test/bin/ahl_rpcbinder, a program of its own with the
#    world's host libbinder and its sessions' connections, patch frameworks/native 0023): a call with a reply is answered while
#    the far side handles a oneway call (the audio HAL's calls come through the broker's connections, which carry audioserver's
#    oneway callbacks to AudioService too), and a process takes further calls while a thread of it is in a callback that calls back;
#    a Parcel that a proxy written by hand filled without naming its target arrives as written (patches frameworks/native 0007, 0027),
#    also from a process with many sessions and no default one, whose Parcels belong to no session (the broker; patch 0028);
#    a death recipient is told on a thread of its own, never on the thread of a call that finds its peer gone (patch 0044);
#  - the libraries preloaded into the broker and the native services (libahl_d_prio, libahl_d_owner) resolve the C library's
#    functions they stand in front of at load, not at a call (device/test/bin/ahl_preload).
# The sound itself through the audio HAL into PipeWire needs a client of IModule (audioserver: AHL draft 7.1 §4, the list of services switched on).
# usage: devhal.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
# the data directory: short, its sockets' paths (run/sock/UID.sock) have at most 108 bytes
H=$(mktemp -d /tmp/ahl-devhal.XXXXXX)
# a private PipeWire (its own runtime directory, no session bus, no system bus)
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg PIPEWIRE_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
pipewire > $O/pipewire.log 2>&1 & PW=$!
for i in $(seq 100); do [ -S $O/xdg/pipewire-0 ] && break; sleep 0.1; done
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H --setenv AHL_PIPEWIRE $O/xdg/pipewire-0)   # udmabuf, /dev/dri (the render servers), /sys: as ahl (world_sandbox)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash /app/ahl/broker/device-world.sh > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
# a command's lock as box.sh am holds it: the broker without apps stays meanwhile (ahl.DeviceLife)
exec 9> $H/run/cmd.lock; flock -s 9
sleep 1; grep 'hals: started' $O/broker.log > $O/started-before.txt
# the shell's lookups (box.sh am cmd dumpsys NAME), each until the instance is there (servicemanager's waitForService)
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
NAMES="android.hardware.light.ILights/default android.hardware.power.IPower/default android.hardware.health.IHealth/default
  android.hardware.graphics.allocator.IAllocator/default android.hardware.audio.core.IModule/default android.hardware.audio.core.IModule/r_submix
  android.hardware.audio.core.IConfig/default android.media.audio.IHalAdapterVendorExtension/default"
: > $O/lookup.txt
for n in $NAMES; do
  for i in $(seq 20); do
    timeout 30 bash $B/box.sh am cmd dumpsys $n > $O/dumpsys.out 2>&1 && { echo "found $n after $i" >> $O/lookup.txt; break; }
    sleep 0.5
  done
done
cat $O/dumpsys.out >> $O/lookup.txt
hp=$(pgrep -s $BW -x ahl_audio_hal | head -1)
if [ -n "$hp" ]; then tr '\0' '\n' < /proc/$hp/environ > $O/audio-hal.env; cp /proc/$hp/maps $O/audio-hal.maps; tr '\0' ' ' < /proc/$hp/cmdline > $O/audio-hal.cmdline; fi
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
added() { grep -q "hals: $1 added by uid $2" $O/broker.log; }
chk "the broker serves in the device ART" "grep -q 'broker: serving /' $O/broker.log"
# the services of class early_hal and hal in the world's vendor/etc/init (ahl.Hals starts all of them on the first lookup)
awk '$1 == "service" {n = $2} $1 == "class" && n != "" && ($2 == "hal" || $2 == "early_hal") {print n; n = ""}' $(readlink -f $T/device)/vendor/etc/init/*.rc | sort > $O/hal-services.txt
# a HAL the world does not declare is not started (ahl.Hals: the GNSS HAL without the world's GPS, decision F-R26)
grep -q 'hals: no GPS in this world' $O/broker.log && sed -i '/^vendor.gnss-ahl$/d' $O/hal-services.txt
grep -v '^#' $B/system-services.txt | awk '$1 == "native" {print $2}' | sort > $O/native-services.txt
# init's lazy services not in the list (an rc service with "interface aidl NAME" in the world's system rc files or an APEX's etc):
# started when NAME is first asked for (ahl.Hals.startLazy), artd by the boot dexopt of the first start (step updatepackages)
D=$(readlink -f $T/device)
awk '$1 == "service" {n = $2} $1 == "interface" && $2 == "aidl" && n != "" {print n}' $D/system/etc/init/*.rc $D/system_ext/etc/init/*.rc $D/apex/*/etc/*.rc 2>/dev/null \
  | sort -u | comm -23 - $O/native-services.txt > $O/lazy-services.txt
# what started before the shell's lookups, by service name (a HAL's program may be in an APEX: the audio effects HAL)
sed 's/.*started \([^ ]*\) .*/\1/' $O/started-before.txt | sort > $O/started-names.txt
chk "the list's native services started before its steps (beside them only init's lazy services asked for)" "[ -s $O/native-services.txt ] && [ \"\$(comm -23 $O/started-names.txt $O/hal-services.txt | comm -23 - $O/lazy-services.txt)\" = \"\$(cat $O/native-services.txt)\" ]"
chk "the HALs started when the list's services first looked up an instance, before the shell's lookups" "[ \"\$(comm -12 $O/started-names.txt $O/hal-services.txt)\" = \"\$(cat $O/hal-services.txt)\" ]"
chk "the world's HALs are declared (its VINTF fragments)" "grep 'hals: declared' $O/broker.log | grep -q 'android.hardware.light.ILights/default' && grep 'hals: declared' $O/broker.log | grep -q 'android.hardware.audio.core.IModule/default'"
chk "lights: started on the lookup, its instance added as nobody" "added android.hardware.light.ILights/default 9999"
chk "power: likewise" "added android.hardware.power.IPower/default 9999"
chk "health: likewise, as system" "added android.hardware.health.IHealth/default 1000"
chk "allocator (minigbm): likewise, as system" "added android.hardware.graphics.allocator.IAllocator/default 1000"
chk "audio HAL: IModule/default, IModule/r_submix, IConfig/default, IHalAdapterVendorExtension/default added as audioserver" \
  "added android.hardware.audio.core.IModule/default 1041 && added android.hardware.audio.core.IModule/r_submix 1041 && added android.hardware.audio.core.IConfig/default 1041 && added android.media.audio.IHalAdapterVendorExtension/default 1041"
chk "the shell finds every instance" "[ \$(grep -c '^found ' $O/lookup.txt) = 8 ]"
chk "each HAL process started once (and each lazy service asked for)" "[ \$(grep -c 'hals: started' $O/broker.log) = \$(( \$(cat $O/hal-services.txt $O/native-services.txt | wc -l) + \$(sed -n 's/.*hals: started \\([^ ]*\\) .*/\\1/p' $O/broker.log | sort -u | comm -12 - $O/lazy-services.txt | wc -l) )) ]"
chk "audio HAL: a glibc process of the world's host/ part (the runtime's libc, no bionic)" \
  "grep -q '/host/bin/ahl_audio_hal' $O/audio-hal.cmdline && grep -q '/libc.so.6' $O/audio-hal.maps && ! grep -q '/bionic/libc.so' $O/audio-hal.maps"
chk "... thread priorities through libahlprio.so, the launcher's PipeWire, nothing of the device world's environment" \
  "grep -q '/libahlprio.so' $O/audio-hal.maps && grep -qx 'PIPEWIRE_REMOTE=$O/xdg/pipewire-0' $O/audio-hal.env && ! grep -qE '^(ANDROID_|BOOTCLASSPATH|AHL_)' $O/audio-hal.env"
# with a /dev of its own: without /dev/binder, as the world's processes, whatever this machine has. Its results (stdout) apart
# from libbinder's log (stderr): a log line without its end would hide the start of the result written after it
DV=$(readlink -f $T/device); LD_LIBRARY_PATH=$DV/host/lib64 timeout 60 bwrap --dev-bind / / --dev /dev $DV/test/bin/ahl_rpcbinder > $O/rpcbinder.txt 2> $O/rpcbinder.err; echo "rc $?" >> $O/rpcbinder.txt
# a client that releases a binder of the server at moments that are a matter of timing otherwise (rpcrace.py, ways late and
# window; frameworks-native-0037): the test program as the server whose handlers wait for the client (ahl_rpcbinder serve)
RS=$O/rpcserve.sock; rm -f $RS $O/rpcserve.in; mkfifo $O/rpcserve.in
LD_LIBRARY_PATH=$DV/host/lib64 timeout 120 bwrap --dev-bind / / --dev /dev $DV/test/bin/ahl_rpcbinder serve $RS < $O/rpcserve.in > $O/rpcserve.txt 2> $O/rpcserve.err & RP=$!
exec 8> $O/rpcserve.in; for i in $(seq 100); do grep -qx serving $O/rpcserve.txt && break; sleep 0.1; done
timeout 100 python3 -I $(dirname $0)/rpcrace.py $RS 25 late window > $O/rpcpeer.txt 2>&1; echo "python $?" >> $O/rpcpeer.txt
exec 8>&-; wait $RP; echo "rc $?" >> $O/rpcserve.txt; rm -f $O/rpcserve.in
chk "RPC binder: calls with a reply are answered while a oneway call is handled, the oneway calls arrive in order" "grep -q '^rpcbinder oneway: .* (held throughout: yes); 64 of 64 notes, in order' $O/rpcbinder.txt"
chk "RPC binder: ... the same while the session adds connections" "grep -q '^rpcbinder oneway while the session grows: .* (held throughout: yes); 64 of 64 notes, in order' $O/rpcbinder.txt"
chk "RPC binder: a oneway call to another binder beside a held oneway call is handled at once" "grep -q '^rpcbinder oneway to another binder beside a held oneway call, in a session at its start: handled at once' $O/rpcbinder.txt"
chk "RPC binder: a session starts with two steps of connections for the client's calls (8 for calls with a reply, 2 for oneway calls) and one for the server's (4, 1); calls nested deeper than that add none" \
  "grep -q '^rpcbinder on demand: a session of at most 20 connections in each direction starts with 10 for the client.s calls and 5 for the server.s: yes' $O/rpcbinder.txt && grep -q '^rpcbinder on demand: 12 calls nested in each other to and fro: 12 handlers ran, no connection added' $O/rpcbinder.txt"
chk "RPC binder: more calls with a reply at once than a session has connections for: it adds them up to its limit of 16 + 4, in both directions, never more, and keeps them; their threads have the first ones' name and nice value" \
  "grep -q '^rpcbinder on demand: 20 calls with a reply at once: 16 in their handlers at once, 20 connections for the client.s calls then (yes), their threads with the first ones. nice value (yes); all 20 answered, the connections stay (yes)' $O/rpcbinder.txt && grep -q '^rpcbinder on demand: 20 calls of the server with a reply at once: 16 in their handlers at once, 20 connections for the server.s calls then (yes), their threads with the first ones. name and nice value (yes); all 20 answered' $O/rpcbinder.txt"
chk "RPC binder: 10 chains at once over a forwarding process and back arrive, from sessions at their start" "grep -q '^rpcbinder on demand: 10 chains at once .*: 10 arrived at once, 10 answered' $O/rpcbinder.txt"
chk "RPC binder: connections that cannot be added (the socket's path gone, no descriptor left): the calls wait for a free one, nothing aborts; with descriptors again the session grows" \
  "grep -q '^rpcbinder on demand: the socket.s path removed, 10 calls with a reply at once: the ones beyond the connections wait, none added, all 10 answered' $O/rpcbinder.txt && grep -q '^rpcbinder on demand: no descriptor left, 9 calls with a reply at once: the one beyond the connections waits; with descriptors again and one more call: connections added, all 10 answered' $O/rpcbinder.txt"
chk "RPC binder: a session shut down and a process forked while connections are added: no abort, the child's call on the inherited session refused" \
  "grep -q '^rpcbinder on demand: 20 sessions shut down while they add connections: no abort; a process forked meanwhile: the child.s call refused, the parent.s session grows (yes), all 11 answered' $O/rpcbinder.txt"
chk "RPC binder: while a server's factory is still making a session's root object, another client's session is set up at once (the server's lock is not held meanwhile)" \
  "grep -q '^rpcbinder root object: a session whose root object the server is still making (its factory waits), another client.s session meanwhile: set up at once ([0-9]* ms, the first still waiting: yes); the first one.s then: set up\$' $O/rpcbinder.txt"
chk "RPC binder: a call whose server's process ends while it handles it returns an error; the death recipient is told on another thread than the caller's (as the kernel's binder: a thread of the pool), after the caller let go of the lock it held over the call (frameworks-native-0044)" \
  "grep -q '^rpcbinder death: a call whose server.s process ends while it handles it (recipient linked; the client.s thread for the server.s calls busy meanwhile: yes): returned an error; the death recipient told on another thread than the caller.s, after the caller let go of its lock\$' $O/rpcbinder.txt"
chk "RPC binder: 25 times a binder released between the ends of two calls on it that ran at once: the session ended when the second call's reference was settled, the server went on (the next session served)" \
  "[ \$(grep -c '^late [0-9]*: session ended served\$' $O/rpcpeer.txt) = 25 ] && [ \$(grep -c 'Call on a binder the far side released' $O/rpcserve.err) -ge 25 ]"
chk "RPC binder: 25 times a command on another connection between the end of a session's state and its shutdown: the session ended, the server answered on another session meanwhile and served the next one" \
  "[ \$(grep -c '^window [0-9]*: session ended served\$' $O/rpcpeer.txt) = 25 ] && [ \$(grep -c 'Error during processing command without shutdown' $O/rpcserve.err) -ge 25 ]"
chk "... the peer's rounds all went through, the server ended by itself afterwards (no abort)" "grep -qx 'python 0' $O/rpcpeer.txt && grep -qx served $O/rpcserve.txt && grep -qx 'rc 0' $O/rpcserve.txt"
chk "RPC binder: a process takes further calls while a thread of it is in a callback that calls back (one incoming thread would not)" \
  "grep -q '^rpcbinder nested: 20 incoming .*: further calls taken at once' $O/rpcbinder.txt && grep -q '^rpcbinder nested: 1 incoming .*waiting there.*: further calls not taken' $O/rpcbinder.txt && grep -qx 'rc 0' $O/rpcbinder.txt"
chk "RPC binder: a hand-written proxy's Parcel (no target named) arrives as written when it was made for the process's session or for another one (binders, file descriptor), or has the kernel's format without objects" \
  "grep -q '^rpcbinder hand-written: unmarked Parcels: made for the process.s session, with objects: arrived; made for another session, with objects: arrived; .*; the kernel.s format without objects: arrived; ' $O/rpcbinder.txt"
chk "... and does not carry a proxy of another session into the target's session; the kernel's format with objects is refused" \
  "grep -q '^rpcbinder hand-written: .*; a proxy of that session in it: refused; .*; with objects: refused\$' $O/rpcbinder.txt"
chk "RPC binder: a Parcel of no session (a process without the kernel's binder and with many sessions: binders, file descriptor, their length before them) is read back in the process and arrives as written at two sessions, more than once, and after it was appended to another" \
  "grep -q '^rpcbinder without session: .*: read back and appended in the process: as written; sent to two sessions and to the first again: arrived, arrived, arrived; appended to another Parcel and sent: arrived; the target.s own proxy in it: arrived; ' $O/rpcbinder.txt"
chk "... and carries a proxy of another session into the target's session only from a process that forwards: as its forwarder" \
  "grep -q '^rpcbinder without session: .*; a proxy of the other session in it: refused; from a process that forwards: the target reaches that session.s service\$' $O/rpcbinder.txt"
chk "RPC binder: data appended into the bytes of an object of a Parcel (a file descriptor, a binder) is refused, after it the object stays (CTS BinderAcquireObjectTest, written for the kernel's 24-byte objects)" \
  "grep -q '^rpcbinder objects: .*: 5 of 5 refused; appended after a file descriptor: the descriptor and the data read back\$' $O/rpcbinder.txt"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
# the preloaded libraries of the broker and the native services (libahl_d_prio, libahl_d_owner) in a bionic program of the
# test (device/test/bin/ahl_preload: its dlsym is the one they call, and refuses as a sandbox' kernel does)
timeout 30 bwrap --unshare-all --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/apex /apex --ro-bind $AHL_RUN/device/pub/linkerconfig /linkerconfig \
  --proc /proc --dev /dev --ro-bind $AHL_RUN/device/props /dev/__properties__ --ro-bind $DV/test /test --clearenv \
  --setenv LD_PRELOAD /system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_owner.so /test/bin/ahl_preload > $O/preload.txt 2>&1; echo "rc $?" >> $O/preload.txt
chk "the preloaded libraries resolve the C library's functions while the process has one thread, none at a call (dlsym takes the linker's lock)" \
  "grep -qE '^dlsym: before main [1-9][0-9]*, after 0\$' $O/preload.txt && grep -qx 'rc 0' $O/preload.txt"
chk "... and each call the kernel refuses succeeds without effect (niceness, scheduling policy, wake-up alarm clock, a file's owner)" \
  "[ \$(grep -cE '^(setpriority|sched_setscheduler|timerfd_create|chown|lchown|fchown|fchownat): rc 0\$' $O/preload.txt) = 14 ]"
# the HAL processes: their launchers (bwrap, spawn) name their socket (the world's /dev/socket/hal-NAME.sock), and what runs under those
tree() { local p; for p in "$@"; do echo $p; tree $(pgrep -P $p); done; }
HP=$(tree $(pgrep -s $BW -f "/dev/socket/hal-") | sort -u | xargs); echo "HAL processes: $HP" >> $O/lookup.txt
exec 9>&-
kill -KILL -- -$BW 2>/dev/null; sleep 1
alive() { local p; for p in "$@"; do kill -0 $p 2>/dev/null && return 0; done; return 1; }
chk "every HAL ended with the broker" "[ -n '$HP' ] && ! pgrep -s $BW > /dev/null && ! alive $HP"
kill $PW 2>/dev/null; wait $PW 2>/dev/null
cp -r $H/log $O/log 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt $O/rpcbinder.txt $O/rpcbinder.err; exit $ok
