#!/bin/bash
# Smoke test "devhal": the HALs of the device world on the device-ART path, started as ahl starts the broker (ahl world).
# Covers lazy HAL start on first lookup in their own sandboxes, the native services before the steps, AHL's audio HAL with its helper, RPC binder transport and the preloaded libraries.
# The sound itself through the audio HAL into PipeWire needs a client of IModule (audioserver).
# usage: devhal.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
H=$(mktemp -d /tmp/ahl-devhal.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg PIPEWIRE_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
. $B/pwprivate.sh; pw_private $O nosession; PW=$PW_D
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H --setenv AHL_PIPEWIRE $O/xdg/pipewire-0)   # /dev/dri (the render servers), /sys: as ahl (world_sandbox)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" /app/ahl/own/bin/ahl world > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
exec 9> $H.outside/cmd.lock; flock -s 9
sleep 1; grep 'hals: started' $O/broker.log > $O/started-before.txt
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
NAMES="android.hardware.power.IPower/default android.hardware.health.IHealth/default
  android.hardware.graphics.allocator.IAllocator/default android.hardware.audio.core.IModule/default android.hardware.audio.core.IModule/r_submix
  android.hardware.audio.core.IConfig/default"
: > $O/lookup.txt
for n in $NAMES; do
  for i in $(seq 20); do
    timeout 30 $T/own/bin/ahl sandbox am cmd dumpsys $n > $O/dumpsys.out 2>&1 && { echo "found $n after $i" >> $O/lookup.txt; break; }
    sleep 0.5
  done
done
cat $O/dumpsys.out >> $O/lookup.txt
ours() { local p=$1; while [ "${p:-0}" -gt 1 ]; do [ $p = $BW ] && return 0; p=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$p/status 2>/dev/null); done; return 1; }   # below the broker's bwrap (HALs: sessions of their own)
hp=$(for p in $(pgrep -f '^/vendor/bin/hw/ahl_audio_hal'); do ours $p && echo $p; done | head -1) ap=$(pgrep -s $BW -x ahl_audio_pipew | head -1)
[ -z "$ap" ] || { tr '\0' '\n' < /proc/$ap/environ > $O/audio-helper.env; cp /proc/$ap/maps $O/audio-helper.maps; readlink /proc/$ap/ns/{user,net,mnt,ipc} > $O/audio-helper.ns; { readlink /proc/$ap/ns/pid; sed -n "s/^Seccomp_filters:\t//p" /proc/$ap/status; grep -c " /proc" /proc/$ap/mountinfo; } > $O/audio-helper.confined; awk '{print $5}' /proc/$ap/mountinfo | grep -vE "^/((usr|proc|dev|etc)(/.*)?)?\$" | sort > $O/audio-helper.mounts; }
if [ -n "$hp" ]; then tr '\0' '\n' < /proc/$hp/environ > $O/audio-hal.env; cp /proc/$hp/maps $O/audio-hal.maps; readlink /proc/$hp/ns/{pid,net,mnt} > $O/audio-hal.ns; readlink /proc/$BW/ns/{pid,net,mnt} > $O/world.ns; ls /proc/$hp/root/run /proc/$hp/root$O > $O/audio-hal.root 2>&1; tr '\0' ' ' < /proc/$hp/cmdline > $O/audio-hal.cmdline; fi
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
added() { grep -q "hals: $1 added by uid $2" $O/broker.log; }
chk "the broker serves in the device ART" "grep -q 'broker: serving /' $O/broker.log"
# the vendor's HALs init starts with their class, and those it starts only for their interface ("disabled": lazy ones)
awk 'function put() { if (n != "" && hal) print n > (off ? L : H); n = "" } FNR == 1 {put()} $1 == "service" {put(); n = $2; hal = off = 0} $1 == "class" && ($2 == "hal" || $2 == "early_hal") {hal = 1}
  $1 == "disabled" {off = 1} END {put()}' H=$O/hal-services.tmp L=$O/hal-lazy.tmp $(readlink -f $T/device)/vendor/etc/init/*.rc; sort $O/hal-services.tmp > $O/hal-services.txt
grep -q 'hals: no GPS in this world' $O/broker.log && sed -i '/^vendor.gnss-ahl$/d' $O/hal-services.txt
# the NFC HAL comes with a contactless reader (ahl world), so with the feature; this sandbox has no pcscd, the part nfc has worlds with a reader and without
NFC=$(timeout 30 $T/own/bin/ahl sandbox am cmd cmd package has-feature android.hardware.nfc 2> /dev/null | tail -1); [ "$NFC" = true ] || sed -i '/^vendor.nfc-ahl$/d' $O/hal-services.txt
grep -v '^#' $B/system-services.txt | awk '$1 == "native" {print $2}' | sort > $O/native-services.txt
# init's lazy services not in the list: started when NAME is first asked for (ahl.Hals.startLazy); artd by the boot dexopt of the first start
D=$(readlink -f $T/device)
awk '$1 == "service" {n = $2} $1 == "interface" && $2 == "aidl" && n != "" {print n}' $D/system/etc/init/*.rc $D/system_ext/etc/init/*.rc $D/apex/*/etc/*.rc 2>/dev/null \
  | cat - $O/hal-lazy.tmp | sort -u | comm -23 - $O/native-services.txt > $O/lazy-services.txt
sed 's/.*started \([^ ]*\) .*/\1/' $O/started-before.txt | sort > $O/started-names.txt
chk "the list's native services started before its steps (beside them only init's lazy services asked for)" "[ -s $O/native-services.txt ] && [ \"\$(comm -23 $O/started-names.txt $O/hal-services.txt | comm -23 - $O/lazy-services.txt)\" = \"\$(cat $O/native-services.txt)\" ]"
chk "the HALs started when the list's services first looked up an instance, before the shell's lookups" "[ \"\$(comm -12 $O/started-names.txt $O/hal-services.txt)\" = \"\$(cat $O/hal-services.txt)\" ]"
chk "the NFC HAL started if and only if the world has NFC (feature: $NFC)" "case $NFC in true) grep -q 'hals: started vendor.nfc-ahl ' $O/broker.log;; false) ! grep -q 'hals: started vendor.nfc-ahl ' $O/broker.log;; *) false;; esac"
chk "the world's HALs are declared (its VINTF fragments)" "grep 'hals: declared' $O/broker.log | grep -q 'android.hardware.power.IPower/default' && grep 'hals: declared' $O/broker.log | grep -q 'android.hardware.audio.core.IModule/default'"
chk "power: started on the lookup, its instance added as nobody" "added android.hardware.power.IPower/default 9999"
chk "health: likewise, as system" "added android.hardware.health.IHealth/default 1000"
chk "allocator (minigbm): likewise, as system" "added android.hardware.graphics.allocator.IAllocator/default 1000"
chk "audio HAL: IModule/default, IModule/r_submix, IConfig/default added as audioserver" \
  "added android.hardware.audio.core.IModule/default 1041 && added android.hardware.audio.core.IModule/r_submix 1041 && added android.hardware.audio.core.IConfig/default 1041"
chk "the shell finds every instance" "[ \$(grep -c '^found ' $O/lookup.txt) = 6 ]"
chk "each HAL process started once (and each lazy service asked for)" "[ \$(grep -c 'hals: started' $O/broker.log) = \$(( \$(cat $O/hal-services.txt $O/native-services.txt | wc -l) + \$(sed -n 's/.*hals: started \\([^ ]*\\) .*/\\1/p' $O/broker.log | sort -u | comm -12 - $O/lazy-services.txt | wc -l) )) ]"
chk "audio HAL: a vendor program (bionic), in hal_audio_default" \
  "grep -q '^/vendor/bin/hw/ahl_audio_hal' $O/audio-hal.cmdline && grep -q '/bionic/libc.so' $O/audio-hal.maps && ! grep -q '/libc.so.6' $O/audio-hal.maps && grep -q 'hals: started vendor.audio-hal-aidl .* in u:r:hal_audio_default:s0' $O/broker.log"
chk "... in a sandbox of its own: no process, network or file of the world's outside, no PipeWire, no bus" \
  "[ -s $O/audio-hal.ns ] && ! grep -qxFf $O/world.ns $O/audio-hal.ns && ! grep -qE '^(PIPEWIRE|DBUS|XDG|WAYLAND)' $O/audio-hal.env && ! grep -q 'libpipewire' $O/audio-hal.maps && ! grep -q pipewire-0 $O/audio-hal.root"
chk "... its audio helper beside it, on the launcher's PipeWire alone" \
  "grep -q '/libpipewire-0.3.so' $O/audio-helper.maps && grep -qx 'PIPEWIRE_REMOTE=$O/xdg/pipewire-0' $O/audio-helper.env && ! grep -qE '^LD_' $O/audio-helper.env"
chk "... in a sandbox of its own, too: no namespace of the world's, of its files AHL's own programs and PipeWire's socket; but its pid namespace, without /proc and with a filter more ($(tr '\n' ' ' < $O/audio-helper.confined))" \
  "[ -s $O/audio-helper.ns ] && ! grep -qxFf $O/world.ns $O/audio-helper.ns && ! grep -qE '^(XDG|WAYLAND|AHL_HOME|AHL_RUN)' $O/audio-helper.env && [ \"\$(grep -vx \"\$(readlink -f $T/own)\\|/app/ahl/own\" $O/audio-helper.mounts)\" = $O/xdg/pipewire-0 ] && [ \"\$(sed 1d $O/audio-helper.confined | tr '\\n' ' ')\" = '2 0 ' ]"
# whose an app bus is (ahl.audio_devices, code 2) the broker tells the HAL's process alone: not the shell, nor another process at the HAL's own socket (its uid, another pid)
DV=$(readlink -f $T/device)
ask() { timeout 30 bwrap --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $H/run/device/pub/linkerconfig /linkerconfig \
  --proc /proc --dev /dev --ro-bind $H/run/device/props /dev/__properties__ --bind $1 /dev/socket/rpc_servicemanager --tmpfs /data --ro-bind $DV/test/bin /data/nativetest64/ahl \
  --clearenv /data/nativetest64/ahl/ahl_rpcbinder bus bus0; }
ask $H/run/device/socket/hal-vendor.audio-hal-aidl.sock > $O/bus-uid.txt 2>&1; ask $H/run/sock/shell.sock > $O/bus-shell.txt 2>&1
chk "whose an app bus is: refused to another process of the HAL's uid at its own socket, and to the shell; nothing in the answer" \
  "grep -q '^bus: .*, 0 bytes' $O/bus-uid.txt && grep -q 'audio devices: refused pid [0-9]* the app of a bus' $O/broker.log && grep -qE '^bus: (no service|.*, 0 bytes)' $O/bus-shell.txt"
# with a /dev of its own, without /dev/binder; results (stdout) apart from libbinder's log (stderr), whose unterminated line would hide the start of a result
DV=$(readlink -f $T/device)
# (/dev/socket/rpc_servicemanager: only looked for, libbinder then goes on without /dev/binder)
RB=(bwrap --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $H/run/device/pub/linkerconfig /linkerconfig
  --proc /proc --dev /dev --ro-bind /dev/null /dev/socket/rpc_servicemanager --ro-bind $H/run/device/props /dev/__properties__ --tmpfs /tmp --bind $O $O --tmpfs /data --ro-bind $DV/test/bin /data/nativetest64/ahl --clearenv /data/nativetest64/ahl/ahl_rpcbinder)
timeout 60 "${RB[@]}" > $O/rpcbinder.txt 2> $O/rpcbinder.err; echo "rc $?" >> $O/rpcbinder.txt
# a client that releases a binder at timing-dependent moments (rpcrace.py; frameworks/native rpc-session-ends-within-a-command): the test program serves with handlers that wait for the client
RS=$O/rpcserve.sock; rm -f $RS $O/rpcserve.in; mkfifo $O/rpcserve.in
timeout 120 "${RB[@]}" serve $RS < $O/rpcserve.in > $O/rpcserve.txt 2> $O/rpcserve.err & RP=$!
exec 8> $O/rpcserve.in; for i in $(seq 100); do grep -qx serving $O/rpcserve.txt && break; sleep 0.1; done
timeout 100 python3 -I $(dirname $0)/rpcrace.py $RS 25 late window > $O/rpcpeer.txt 2>&1; echo "python $?" >> $O/rpcpeer.txt
timeout 100 python3 -I $(dirname $0)/rpcrace.py $RS 3 unread orphans >> $O/rpcpeer.txt 2>&1; echo "python $?" >> $O/rpcpeer.txt
exec 8>&-; wait $RP; echo "rc $?" >> $O/rpcserve.txt; rm -f $O/rpcserve.in
chk "RPC binder: calls with a reply are answered while a oneway call is handled, the oneway calls arrive in order" "grep -q '^rpcbinder oneway: .* (held throughout: yes); 64 of 64 notes, in order' $O/rpcbinder.txt"
chk "RPC binder: ... the same while the session adds connections" "grep -q '^rpcbinder oneway while the session grows: .* (held throughout: yes); 64 of 64 notes, in order' $O/rpcbinder.txt"
chk "RPC binder: a service that keeps no reference calls a binder oneway, which it is given again and again: all calls arrive, in their order; also with a call with a reply behind them, and given by two threads at once" \
  "[ \$(grep -c '^rpcbinder renewed.*: 128 of 128 oneway calls arrived, 0 beside another one, 0 out of turn' $O/rpcbinder.txt) = 2 ] && grep -q '^rpcbinder renewed at once: .*: all oneway calls arrived' $O/rpcbinder.txt"
chk "RPC binder: a service gets its caller's SELinux context, over a forwarding process the original caller's; none for a caller without one" \
  "grep -qF \"rpcbinder callers: direct '1000 u:r:middle:s0'; over a forwarding process '1001 u:r:far:s0:c1,c2', oneway '1001 u:r:far:s0:c1,c2', without a context '1001 -', not trusted '1000 u:r:middle:s0'\" $O/rpcbinder.txt"
chk "RPC binder: after a oneway call refused for its size, the oneway calls on its binder arrive, in order" "grep -q '^rpcbinder refused oneway: a oneway call of [0-9]* bytes: refused; then 4 of 4 oneway calls arrived, in order' $O/rpcbinder.txt"
chk "RPC binder: a descriptor in a range appended to another Parcel is read back there" "grep -q '^rpcbinder appended descriptor: the second of two descriptors appended alone: read back' $O/rpcbinder.txt"
chk "RPC binder: a frozen state callback on a proxy is taken and removed, the process goes on" "grep -q '^rpcbinder frozen callback: added ok, removed ok, the next call answered' $O/rpcbinder.txt"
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
chk "RPC binder: a call whose server's process ends while it handles it returns an error; the death recipient is told on another thread than the caller's (as the kernel's binder: a thread of the pool), after the caller let go of the lock it held over the call (frameworks/native rpc-hooks)" \
  "grep -q '^rpcbinder death: a call whose server.s process ends while it handles it (recipient linked; the client.s thread for the server.s calls busy meanwhile: yes): returned an error; the death recipient told on another thread than the caller.s, after the caller let go of its lock\$' $O/rpcbinder.txt"
chk "RPC binder: 25 times a binder released between the ends of two calls on it that ran at once: both answered, the session lives on until a call on the binder now gone" \
  "[ \$(grep -c '^late [0-9]*: answered 0 0, the root answered, then session ended served\$' $O/rpcpeer.txt) = 25 ]"
chk "RPC binder: 25 times the last binder released on two connections at once with more commands behind: the session ended, the server served the next one; some commands met the state just ended ($(grep -c 'Error during processing command without shutdown' $O/rpcserve.err))" \
  "[ \$(grep -c '^window [0-9]*: session ended served\$' $O/rpcpeer.txt) = 25 ] && grep -q 'Error during processing command without shutdown' $O/rpcserve.err"
chk "RPC binder: 3 times a peer that reads the releases of its binders late has them all; one that reads none any more: its session ended, the server served the next one" \
  "[ \$(grep -c '^unread [0-9]*: 20000 releases read late, then not: session ended served\$' $O/rpcpeer.txt) = 3 ]"
chk "RPC binder: 3 times more obituaries than are kept, of binders that never come: the latest one still finds its binder, one without an obituary lives" \
  "[ \$(grep -c '^orphans [0-9]*: dead 1, another one 0 served\$' $O/rpcpeer.txt) = 3 ]"
chk "... the peer's rounds all went through, the server ended by itself afterwards (no abort)" "[ \$(grep -cx 'python 0' $O/rpcpeer.txt) = 2 ] && grep -qx served $O/rpcserve.txt && grep -qx 'rc 0' $O/rpcserve.txt"
chk "RPC binder: a process that forwards binders keeps nothing of the sessions it sent them to that ended" "grep -q '^rpcbinder sessions gone: .*: 200 taken, nothing kept (yes, ' $O/rpcbinder.txt"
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
chk "RPC binder: a reply as large as the kernel's binder takes arrives (keystore2's list of long aliases), a larger one is refused, the session goes on" \
  "grep -q '^rpcbinder large: a reply of [0-9]* bytes: arrived; of [0-9]* bytes, .*: refused; the next call: answered\$' $O/rpcbinder.txt"
chk "RPC binder: a Parcel is sent again as over the kernel's binder: twice to its session, to another one, oneway, received and handed on, filled anew (frameworks/native rpc-hooks)" \
  "grep -q '^rpcbinder sent again: .*twice to its session: arrived; to another one: arrived; to the first again: arrived; oneway twice: arrived; handed on by the handler that received it: arrived; a received reply sent on twice: arrived; emptied, filled and sent twice: arrived\$' $O/rpcbinder.txt"
chk "... a target that does not take it answers with an error; its binders and descriptors are released afterwards" \
  "grep -q '^rpcbinder sent again: .*: refused, then to its own session: arrived; afterwards its binder and descriptors: released\$' $O/rpcbinder.txt"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
# the preloaded libraries (libahl_d_prio, libahl_d_owner) in a bionic test program (ahl_preload: its dlsym is the one they call)
timeout 30 bwrap --unshare-all --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/apex /apex --ro-bind $AHL_RUN/device/pub/linkerconfig /linkerconfig \
  --proc /proc --dev /dev --ro-bind $AHL_RUN/device/props /dev/__properties__ --ro-bind $DV/test /test --clearenv \
  --setenv LD_PRELOAD /system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_owner.so /test/bin/ahl_preload > $O/preload.txt 2>&1; echo "rc $?" >> $O/preload.txt
chk "the preloaded libraries resolve the C library's functions while the process has one thread, none at a call (dlsym takes the linker's lock)" \
  "grep -qE '^dlsym: before main [1-9][0-9]*, after 0\$' $O/preload.txt && grep -qx 'rc 0' $O/preload.txt"
chk "... and each call the kernel refuses succeeds without effect (niceness, scheduling policy, wake-up alarm clock, a file's owner)" \
  "[ \$(grep -cE '^(setpriority|sched_setscheduler|timerfd_create|chown|lchown|fchown|fchownat): rc 0\$' $O/preload.txt) = 14 ]"
# (with a kernel that keeps no names of anonymous mappings, as Fedora's, malloc() between the call and the message left EINVAL)
for l in none ids; do
  timeout 30 bwrap --unshare-all --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/apex /apex --ro-bind $AHL_RUN/device/pub/linkerconfig /linkerconfig \
    --proc /proc --dev /dev --clearenv $([ $l = none ] || echo "--setenv LD_PRELOAD /system/lib64/libahl_d_$l.so") /system/bin/ls /missing > $O/errno-$l.txt 2>&1
done
chk "a system program's errno outlives a malloc(): $(cat $O/errno-ids.txt) (without libahl_d_ids: $(cat $O/errno-none.txt))" "grep -q 'No such file or directory' $O/errno-ids.txt"
tree() { local p; for p in "$@"; do echo $p; tree $(pgrep -P $p); done; }
HP=$(tree $(pgrep -s $BW -f "/dev/socket/hal-") | sort -u | xargs); echo "HAL processes: $HP" >> $O/lookup.txt
exec 9>&-
kill -KILL -- -$BW 2>/dev/null; sleep 1
alive() { local p; for p in "$@"; do kill -0 $p 2>/dev/null && return 0; done; return 1; }
chk "every HAL ended with the broker" "[ -n '$HP' ] && ! pgrep -s $BW > /dev/null && ! alive $HP"
kill $PW 2>/dev/null; wait $PW 2>/dev/null
cp -r $H/log $O/log 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt $O/rpcbinder.txt $O/rpcbinder.err; exit $ok
