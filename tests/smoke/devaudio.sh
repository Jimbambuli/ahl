#!/bin/bash
# Smoke test "devaudio": sound on the device-ART path, the broker started as ahl starts it (ahl world), with a private PipeWire whose default sink is a null sink "out" (AHL_PIPEWIRE).
# AHL_TEST_SOUND=pulse: a private PulseAudio in PipeWire's place (AHL_PULSE); the app's node is its sink input then.
# apprun plays 440 Hz through AAudio onto its own app bus of the audio HAL; checks the PipeWire node, desktop mute, level at the default media volume, audioserver restart.
# the sound server's socket stays when the server ends, as with systemd (listening.py)
[ -n "${SOUND_LISTENS:-}" ] || { mkdir -p $2/xdg/pulse; chmod 700 $2/xdg $2/xdg/pulse; s=$(readlink -f $2)/xdg/pipewire-0; [ "${AHL_TEST_SOUND:-}" != pulse ] || s=$(readlink -f $2)/xdg/pulse/native
  SOUND_LISTENS=1 exec python3 -I $(dirname $(readlink -f $0))/listening.py $s 20 bash "$0" "$@"; }
PW_PREFIX=(bash -c 'LISTEN_PID=$$ LISTEN_FDS=1 exec "$@" 3<&20 20<&-' bash)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker; DV=$(readlink -f $T/device)
PKG=io.github.jimbambuli.ahl.apprun
rm -f $O/done
H=$(mktemp -d /tmp/ahl-devaudio.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home $O/cfg/wireplumber/wireplumber.conf.d; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/cfg PIPEWIRE_RUNTIME_DIR=$O/xdg PULSE_RUNTIME_PATH=$O/xdg/pulse
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN PIPEWIRE_REMOTE
. $B/pwprivate.sh; server() { sound_private $O; PW1=$PW_D PW2=$PW_W PW3=$PW_U; pw_null_sink out rate=48000 channels=2; }; server; PA=$PW_PA
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  "${SOUND_ENV[@]}" --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as part sysserv, with the sound server
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
# on an audioserver TimeCheck or a failed tone: the stacks of the audio HAL and audioserver before the processes end (OUTDIR/stacks-*.txt)
ours() { local p=$1; while [ -n "$p" ] && [ "$p" -gt 1 ]; do [ $p = $BW ] && return 0; p=$(cut -d' ' -f4 /proc/$p/stat 2>/dev/null); done; return 1; }   # below the broker's bwrap (HALs: sessions of their own)
stacks() {
  [ -e $O/stacks-taken ] && return; echo "$1" > $O/stacks-taken
  # eu-stack (gdb cannot read the device build's libraries); addresses resolved with eu-addr2line against the process' maps
  local p a f off
  for p in $(pgrep -f '^/apex/com.android.hardware.audio/bin/hw/ahl_audio_hal') $(pgrep -f '/ahl_audio[a-z_]* serve') $(pgrep -x audioserver); do ours $p || continue
    cp /proc/$p/maps $O/maps-$p.txt
    { echo "== $(cat /proc/$p/comm) pid $p: $1"; for f in /proc/$p/task/*; do echo "${f##*/} $(cat $f/comm) $(cut -d' ' -f3 $f/stat) $(cat $f/wchan)"; done
      timeout 60 eu-stack -p $p 2>&1 | while read -r n a rest; do
        [[ $n == \#* ]] || { echo "$n $a $rest"; continue; }
        read -r f off < <(awk -v a=$a 'BEGIN {x = strtonum(a) - 1} {split($1, r, "-"); if (x >= strtonum("0x" r[1]) && x < strtonum("0x" r[2])) {printf "%s 0x%x\n", $6, x - strtonum("0x" r[1]) + strtonum("0x" $3); exit}}' $O/maps-$p.txt)
        local h=${f/#\/app\/ahl/$T}; h=${h/#\/system/$DV/system}; h=${h/#\/apex/$DV/apex}; h=${h/#\/vendor/$DV/vendor}; h=${h/#\/lib64//usr/lib64}
        echo "$n $a $rest  $( [ -f "$h" ] && eu-addr2line -f -C -i -e $h $off 2>/dev/null | paste -sd' ' | cut -c1-300) ($f)"
      done; } > $O/stacks-$p.txt
  done
  for p in $(pgrep -f 'ahl.D broker'); do ours $p && kill -QUIT $p; done   # the broker's service manager: ART writes its threads to the logcat
}
( for i in $(seq 1800); do [ -e $O/done ] && break; grep -aq 'TimeCheck timeout' $O/logcat.txt 2>/dev/null && { stacks "TimeCheck"; break; }; sleep 0.1; done ) & TC=$!
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
sh package install -S $(stat -c %s $B/apprun.apk) < $B/apprun.apk > $O/install.txt 2>&1; added $PKG
sh activity start-activity -W -n $PKG/.Run > $O/start.txt 2>&1
U=$(sed -n "s/.*system zygote: $PKG uid \([0-9]*\) seq .*/\1/p" $O/broker.log | head -1)
for i in $(seq 300); do grep -q "app audio: uid $U on bus" $O/broker.log && break; sleep 0.1; done
AF=$AHL_APPS/$PKG/ce/files; mkdir -p $AF   # the app's files directory (its /data/user/0/PKG/files)
parecord -d out.monitor --file-format=wav $O/out.wav & REC=$!
inputs() { pactl -f json list sink-inputs; }   # PulseAudio's word for an app's node
( sleep 3; if [ -n "$PA" ]; then inputs > $O/inputs.json; pactl -f json list clients > $O/clients.json; pactl list short sinks > $O/sinks.txt
  else pw-cli ls Node > $O/nodes.txt; pw-link -l > $O/links.txt; pw-dump > $O/dump.json; fi 2>&1 ) & DUMP=$!
apprun() {   # apprun NAME BOUND PROG ARGS...: the test program libPROG.so as a process of the app (tests/apps/apprun: a child of
  # runs in a child of the app's main process, as an app runs a shipped executable; output and "rc N" in $O/NAME.txt (rc 124: not done in BOUND s)
  local n=$1 b=$2 p=$3 i; shift 3; rm -f $AF/$n.rc
  sh activity start-activity -W --activity-single-top -n $PKG/.Run --es prog $p --es name $n --esa args "$(IFS=,; echo "$*")" >> $O/run.txt 2>&1
  for i in $(seq $((b * 10))); do [ -e $AF/$n.rc ] && break; sleep 0.1; done
  { cat $AF/$n.txt 2>/dev/null; cat $AF/$n.rc 2>/dev/null || echo "rc 124"; } > $O/$n.txt
}
apprun apptone 60 ahl_apptone 8 440
grep -qx 'rc 0' $O/apptone.txt || stacks "the app's tone failed"
wait $DUMP; sleep 1; kill $REC; wait $REC 2>/dev/null
for p in $(pgrep -x audioserver); do ours $p && kill -KILL $p; done
for i in $(seq 300); do [ $(grep -c "IModule/default added by uid 1041" $O/broker.log) = 2 ] && break; sleep 0.1; done
# AudioService gave the new audioserver its policies again, the app's bus among them
for i in $(seq 60); do timeout 20 $T/own/bin/ahl sandbox am cmd dumpsys media.audio_policy 2> /dev/null | grep -q "RULE_MATCH_UID $U" && { echo again > $O/bus-again.txt; break; }; sleep 0.5; done
( sleep 2; if [ -n "$PA" ]; then inputs > $O/inputs2.json; else pw-cli ls Node > $O/nodes2.txt; fi 2>&1 ) & DUMP=$!
apprun apptone2 60 ahl_apptone 4 440
wait $DUMP
parecord -d out.monitor --file-format=wav $O/mute.wav & REC=$!
( for i in $(seq 100); do pactl -f json list sink-inputs > $O/sink-inputs.json 2>&1
    SI=$(python3 -I -c "import json, sys; print(next((str(i['index']) for i in json.load(open(sys.argv[1])) if i['properties'].get('node.name') == 'android.app.$U' or '$PA' and i['properties'].get('android.uid') == '$U'), ''))" $O/sink-inputs.json 2>/dev/null)
    [ -n "$SI" ] && break; sleep 0.1; done
  echo "sink input $SI" > $O/mute.txt; [ -n "$SI" ] && pactl set-sink-input-mute $SI 1 >> $O/mute.txt 2>&1 ) & MUTE=$!
apprun apptone3 60 ahl_apptone 5 440
wait $MUTE; sleep 0.5; kill $REC; wait $REC 2>/dev/null
# the desktop's sound server ends: the app plays on to nothing; no stream may stay in state ERROR, whose every burst the HAL refuses and logs (34 MB in 40 min)
HL=$O/logcat.txt   # (the HAL's log)
l0=$(wc -l < $HL)
kill $PW3 $PW2 $PW1 2>/dev/null; wait $PW3 $PW2 $PW1 2>/dev/null; sleep 1
T4=$(date +%s%N); apprun apptone4 60 ahl_apptone 4 440; echo "ms $(( ($(date +%s%N) - T4) / 1000000 ))" >> $O/apptone4.txt
sleep 2; { echo "refused $(grep -ac 'can not be handled in the state ERROR' $HL)"; echo "silent $(grep -ac 'no sound server: played to nothing' $HL)"; echo "lines $(($(wc -l < $HL) - l0))"; } > $O/nosound.txt
# the sound server is back: the app's next tone is heard, once the stream that played to nothing is in standby (AudioFlinger's, after 3 s)
sleep 3; server; parecord -d out.monitor --file-format=wav $O/back.wav & REC=$!; apprun apptone5 60 ahl_apptone 5 440; sleep 0.5; kill $REC; wait $REC 2>/dev/null
# the same program started at the app's socket (not by the system zygote nor as an app child): the broker refuses it a service manager, it fails as such a client on a device, without a crash
V=$H/run/device; X=$(find $AHL_REG -name libahl_apptone.so | head -1); T0=$(date +%s%N)
[ -n "$X" ] && timeout 60 bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL \
  --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $V/pub/linkerconfig /linkerconfig \
  --proc /proc --dev /dev --ro-bind $V/props /dev/__properties__ --bind $H/run/sock/$U.sock /dev/socket/rpc_servicemanager \
  --bind-try $V/socket/logdw /dev/socket/logdw --dev-bind /dev/null /dev/hwbinder --tmpfs /data --ro-bind $X /data/local/tmp/apptone \
  --unshare-user --uid $U --gid $U --clearenv --setenv PATH /system/bin /data/local/tmp/apptone 1 440 > $O/outsider.txt 2>&1
echo "rc $? after $(( ($(date +%s%N) - T0) / 1000000 )) ms" >> $O/outsider.txt
for w in out mute back; do python3 -I - $O/$w.wav > $O/freq-$w.txt <<'PY'
import sys, wave, struct, math, cmath
w = wave.open(sys.argv[1]); r = w.getframerate(); ch = w.getnchannels(); d = w.readframes(w.getnframes())
s = struct.unpack('<%dh' % (len(d) // 2), d)[0::ch]
sec = [s[i:i + r] for i in range(0, len(s) - r + 1, r)]
print('wav', r, 'Hz', ch, 'ch', len(s), 'frames')
for k, c in enumerate(sec):   # RMS and the strongest of 200..2000 Hz (DFT in 20 Hz steps over the second)
    rms = math.sqrt(sum(x * x for x in c) / len(c))
    best = max(range(200, 2001, 20), key=lambda f: abs(sum(c[j] * cmath.exp(-2j * math.pi * f * j / r) for j in range(0, r, 8))))
    print('second', k, 'rms', int(rms), 'peak frequency', best if rms > 20 else '-')
PY
done; cp $O/freq-out.txt $O/freq.txt
sed -n 's/.*system services: step \([a-z_]*\) \(ok\|FAILED\) \([0-9]*\) ms.*/\1 \2 \3/p' $O/broker.log > $O/steps.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "audioserver starts as a native service of the list (uid audioserver)" "grep -q 'hals: started audioserver (/system/bin/audioserver) as uid 1041' $O/broker.log"
chk "AudioService runs as the list's step audio, no stand-in audio" "grep -qx 'audio ok [0-9]*' $O/steps.txt && ! grep -q 'stand-in: audio ' $O/broker.log"
chk "no step failed" "[ -s $O/steps.txt ] && ! grep -q ' FAILED ' $O/steps.txt"
chk "audioserver reaches the audio HAL (its modules)" "grep -q 'hals: started vendor.audio-hal-aidl' $O/broker.log && grep -q 'IModule/default added by uid 1041' $O/broker.log"
chk "the system server finds the audio HAL's uid for its pid (getUidForPid: the broker's record of its start), not the kernel's" "grep -qE 'IModule/default added by uid 1041 pid [1-9][0-9]* \(getUidForPid 1041\)' $O/broker.log"
chk "the effects HAL of the vendor APEX in hal_audio_default (the label its image gives it)" "grep -q 'hals: started vendor.audio-effect-hal-aidl .* in u:r:hal_audio_default:s0' $O/broker.log"
chk "the app is installed and started through PMS and AMS" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: $PKG uid $U seq [0-9]* forked' $O/broker.log"
chk "the app's uid gets an app bus (dynamic audio policy)" "[ -n '$U' ] && grep -q 'app audio: uid $U on bus[0-9]*' $O/broker.log"
chk "a process of the app plays through AudioTrack and audioserver, no underrun" "grep -q 'apptone: open' $O/apptone.txt && grep -q 'frames written, 0 underruns' $O/apptone.txt && grep -qx 'rc 0' $O/apptone.txt"
[ -n "$PA" ] || chk "the app's own PipeWire node android.app.UID" "grep -q 'node.name = \"android.app.$U\"' $O/nodes.txt"
if [ -n "$PA" ]; then python3 -I - $O $U > $O/client.txt 2>&1 <<'PY'
import json, sys
o, u = sys.argv[1:]
def of(f): return [i for i in json.load(open(o + '/' + f)) if i['properties'].get('android.uid') == u]
sinks = {l.split()[0]: l.split()[1] for l in open(o + '/sinks.txt')}; clients = of('clients.json')
for i in of('inputs.json'):
    print('input on', sinks.get(str(i['sink'])), 'role', i['properties'].get('media.role'), 'in the app client', str(i['client']) in [str(c['index']) for c in clients])
for c in clients: print('client', c['index'], '|'.join(str(c['properties'].get(k)) for k in ('application.name', 'application.id', 'application.icon_name', 'android.uid', 'android.package')))
print('again', len(of('inputs2.json')))
PY
else python3 -I - $O/dump.json $U > $O/client.txt 2>&1 <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); props = lambda o: o.get('info', {}).get('props', {})
node = next((o for o in d if o['type'].endswith(':Node') and props(o).get('node.name') == 'android.app.' + sys.argv[2]), None)
client = node and next((o for o in d if o['type'].endswith(':Client') and o['id'] == props(node).get('client.id')), None)
others = [o for o in d if o['type'].endswith(':Client') and props(o).get('android.uid') and o is not client]
if client:
    p = props(client)
    print('client', client['id'], '|'.join(str(p.get(k)) for k in ('application.name', 'application.id', 'application.icon_name', 'android.uid', 'android.package')))
print('node', '|'.join(str(props(node).get(k)) for k in ('application.name', 'application.id')) if node else 'none', 'other app clients', len(others))
PY
fi
[ -z "$PA" ] || chk "one sink input for the app, at the default sink, of the app's own client, without a role (the server would keep one volume for all apps with it)" "[ \$(grep -c '^input ' $O/client.txt) = 1 ] && grep -qx 'input on out role None in the app client True' $O/client.txt"
chk "... of a client of its own named as the app on the desktop: Apprun, its windows' app id, its icon ($(grep -m1 '^client' $O/client.txt))" "grep -qx 'client [0-9]* Apprun|$PKG|io.github.Jimbambuli.AHL.$PKG|$U|$PKG' $O/client.txt"
[ -n "$PA" ] || chk "the app's node is linked to the sink while it plays" "grep -A1 '^android.app.$U:output_F[LR]' $O/links.txt | grep -q 'out:playback_F[LR]'"
chk "the recording has the tone: 440 Hz in at least 5 seconds" "[ \$(grep -c 'peak frequency 440$' $O/freq.txt) -ge 5 ]"
chk "at the default media volume (15 of 15) the level is unchanged, 0 dB (RMS 4200 to 5100)" "[ \$(awk '\$7 == 440 && \$4 >= 4200 && \$4 <= 5100' $O/freq.txt | wc -l) -ge 5 ]"
chk "a process at the app's socket that the system zygote did not start: refused without waiting for a fork that is not on its way, it finds no audio service and ends with AAudio's error after its waits for the services (rc 1, no abort, under 40 s)" \
  "grep -aq 'refused at the socket of uid $U: not forked by the system zygote' $O/logcat.txt && grep -aq '^apptone: openStream AAUDIO_ERROR_' $O/outsider.txt && [ \$(sed -n 's/^rc 1 after \\([0-9]*\\) ms\$/\\1/p' $O/outsider.txt) -lt 40000 ]"
started() { [ "$(grep -c "hals: started $1 " $O/broker.log)" = 2 ]; }
chk "the sound server ended: the app plays on to nothing in real time (4 s: 3.5 to 15 s), no underrun, no stream in ERROR, said once per stream start" \
  "grep -q 'frames written, 0 underruns' $O/apptone4.txt && grep -qx 'rc 0' $O/apptone4.txt && [ \$(sed -n 's/^ms //p' $O/apptone4.txt) -ge 3500 ] && [ \$(sed -n 's/^ms //p' $O/apptone4.txt) -le 15000 ] && grep -qx 'refused 0' $O/nosound.txt && ! grep -qx 'silent 0' $O/nosound.txt"
chk "audioserver killed: started again, with the audio HALs its rc file names" "grep -q 'hals: audioserver exited, restarting' $O/broker.log && started audioserver && started vendor.audio-hal-aidl && started vendor.audio-effect-hal-aidl"
chk "... the app has its bus again" "grep -qx again $O/bus-again.txt"
chk "... a process of the app plays again, no underrun" "grep -q 'apptone: open' $O/apptone2.txt && grep -q 'frames written, 0 underruns' $O/apptone2.txt && grep -qx 'rc 0' $O/apptone2.txt"
if [ -n "$PA" ]; then chk "... on the app's own sink input" "grep -qx 'again 1' $O/client.txt"; else chk "... on the app's own PipeWire node" "grep -q 'node.name = \"android.app.$U\"' $O/nodes2.txt"; fi
chk "the sound server started again: the app's next tone is heard" "grep -qx 'rc 0' $O/apptone5.txt && [ \$(grep -c 'peak frequency 440$' $O/freq-back.txt) -ge 3 ]"
chk "muted in the desktop's mixer (its sink input $(head -1 $O/mute.txt | cut -d' ' -f3)): silent while the app plays on, no underrun" "grep -q '^sink input [0-9]' $O/mute.txt && grep -q 'frames written, 0 underruns' $O/apptone3.txt && grep -qx 'rc 0' $O/apptone3.txt && [ \$(grep -c 'peak frequency 440' $O/freq-mute.txt) -le 1 ] && [ \$(grep -c '^second' $O/freq-mute.txt) -ge 3 ]"
touch $O/done; wait $TC; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -as $BW > $O/leftover.txt"
kill $PW3 $PW2 $PW1 2>/dev/null; wait $PW3 $PW2 $PW1 2>/dev/null
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt $O/apptone.txt $O/apptone2.txt $O/freq.txt $O/freq-mute.txt; exit $ok
