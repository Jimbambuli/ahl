#!/bin/bash
# Smoke test "calls": calls of messenger apps through AOSP's Telecom, with calltest as call (a self-managed ConnectionService) and call2 (CallControl): an incoming call rings as the app's notification
# with Decline and Answer (a fake notification service), opens the app by its full-screen intent when no window of Android has the focus or the desktop is locked, is answered, declined and hung up;
# voice and microphone (a private PipeWire: null sinks and a pipe source, no real device), another app's music pauses, a second app's call; the world stays during a call.
# usage: calls.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.call; Q=${P}2; N=$O/notify.log
world_bus; python3 -I $B/notifyd.py $N > $O/notifyd.log 2>&1 & NP=$!
world_pipewire
rm -f $O/mic.fifo; mkfifo $O/mic.fifo; pactl load-module module-pipe-source source_name=mic file=$O/mic.fifo format=s16le rate=48000 channels=1 > /dev/null; pactl set-default-source mic
python3 -I -c "
import math, struct, time
f = open('$O/mic.fifo', 'wb')
block = b''.join(struct.pack('<h', int(12000 * math.sin(2 * math.pi * 330 * i / 48000))) for i in range(4800))
while True: f.write(block); f.flush(); time.sleep(0.1)" & MIC=$!
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/call.apk $B/call2.apk; added $P; added $Q
timeout 60 $T/own/bin/ahl sandbox am config put io.github.jimbambuli.ahl.settings background 30 > /dev/null 2>&1   # the shortest time without an open app (ahl.DeviceLife)
for p in $P $Q; do for r in POST_NOTIFICATIONS RECORD_AUDIO; do sh package grant $p android.permission.$r; done; done > $O/grant.txt 2>&1
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!; T0=$(date +%s%3N)
c() { sh activity broadcast --include-stopped-packages -n $1/$P.Cmd --es do $2 >> $O/drive.txt 2>&1; }   # PACKAGE COMMAND
td() { gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method io.github.jimbambuli.ahl.TestNotify."$@" >> $O/drive.txt 2>&1; }
calls() { grep -a 'AhlTest *: CALL ' $L | sed -E 's/^[^ ]+ [^ ]+ +([0-9]+) .*CALL /\1 /'; }   # "PID EVENT"
mark() { M=$(calls | grep -c .); NM=$(grep -c . $N); BM=$(grep -c . $O/broker.log); S=$(date +%s%3N); }
app() { calls | tail -n +$((M + 1)) | grep -qE "^${2:-[0-9]+} $1"; }   # EVENT [PID]: since the mark
note() { sed -n "s/^NOTIFY \([0-9]*\) [^|]*|$1|.*/\1/p" $N | tail -1; }   # TITLE: its last notification
noted() { tail -n +$((NM + 1)) $N | grep -qE "^NOTIFY [0-9]+ [^|]*\|$1\|"; }
step() { echo "$1 $((S - T0)) $(( $(date +%s%3N) - T0 ))" >> $O/times-step.txt; calls | tail -n +$((M + 1)) > $O/s-$1.txt; tail -n +$((NM + 1)) $N > $O/n-$1.txt; tail -n +$((BM + 1)) $O/broker.log > $O/b-$1.txt; mark; }
rm -f $O/times-step.txt; mark

# a call placed in the app's window, which is closed then: the call goes on, longer than the world stays with nothing to do (30 s)
start call2 $Q/$P.Main; c $Q dial; await 15 app active; await 10 app microphone; c $Q close; c $Q state; sleep 40; step stays
dumpsys telecom > $O/telecom.txt 2>&1
c $Q hangup; await 10 app ended; sleep 1; c $Q state; sleep 1; step stayed
# an incoming call, no window of Android there: it rings and its window opens; answered and hung up in the notification
c $P ring; await 15 app ringing; await 10 app 'window opened'; sleep 4; step ring
td Action $(note Anna) action1; await 10 app 'window answer'; await 10 app microphone; c $P state; sleep 3; step answer
UM=$(pactl load-module module-null-sink sink_name=plug rate=48000 channels=2 sink_properties="device.bus=usb device.form_factor=headset alsa.card=3 alsa.device=0 device.description=Plug")
await 15 app 'endpoint 3 '; sleep 1; c $P state; sleep 1; step plugged
pactl unload-module $UM; await 10 app 'endpoint 4 '; sleep 1; step unplugged
td Action $(note Anna) action0; await 10 app ended; sleep 1; c $P state; sleep 2; step hangup
# its window has the focus: the notification alone; declined there. The desktop plays the sound, without Do Not Disturb told (GNOME)
start call $P/.Main; sleep 1; td Mode true false; td Unknown; mark
c $P ring; await 15 app ringing; sleep 5; step focused
td Action $(note Anna) action0; await 10 app ended; sleep 2; step declined
td Mode false false
# the desktop's screen saver is on (locked): the window again
saver() { python3 -I -c '
from gi.repository import Gio, GLib
I = Gio.DBusNodeInfo.new_for_xml("<node><interface name=\"org.freedesktop.ScreenSaver\"><method name=\"GetActive\"><arg type=\"b\" direction=\"out\"/></method></interface></node>").interfaces[0]
c = Gio.bus_get_sync(Gio.BusType.SESSION, None)
c.register_object("/org/freedesktop/ScreenSaver", I, lambda c, s, p, i, m, a, v: v.return_value(GLib.Variant("(b)", (True,))), None, None)
Gio.bus_own_name_on_connection(c, "org.freedesktop.ScreenSaver", 0, None, None)
GLib.MainLoop().run()' & SAV=$!; }
saver; asleep() { dumpsys power | grep -q 'mWakefulness=Asleep'; }; await 10 asleep; mark
c $P ring; await 15 app ringing; await 10 app window; sleep 1; step locked
c $P decline; await 10 app ended; await 10 asleep && echo asleep > $O/again.txt; kill $SAV; sleep 2; step unlocked
# the music of another app pauses for the call
start call2 $Q/$P.Main; c $Q music; sleep 2; mark; c $P dial; await 10 app active; await 5 app 'music focus -'; sleep 3; step ducked
c $P hangup; await 10 app ended; await 5 app 'music focus 1'; sleep 2; step resumed
# a second app's call: Telecom asks whether it ends the first, which cannot be held; then one that can
c $P dial; await 10 app active; mark; c $Q ring; await 10 app ringing; sleep 2; step second
td Action $(sed -n 's/^NOTIFY \([0-9]*\) [^|]*|Calltest2 call from Berta|.*/\1/p' $N | tail -1) action0; await 10 app 'telecom answer'; sleep 3; step switched
c $Q hangup; await 10 app ended; sleep 1; mark
c $P dialhold; await 10 app active; mark; c $Q ring; await 10 app ringing; await 10 noted Berta; td Action $(note Berta) action1; await 10 app 'telecom hold'; sleep 3; step held
c $Q hangup; sleep 1; c $P hangup; sleep 2; dumpsys telecom > $O/telecom-end.txt 2>&1; dumpsys audio > $O/audio-end.txt 2>&1; step end
# the desktop minimizes a call's window, the user goes on in another app: the call goes on, the app starts its services and the microphone anew; then a recording without a service
window() { grep -aoE "hwc3-wayland: task [0-9]+: app ${1//./\\.} " $L | tail -1 | grep -oE '[0-9]+: app' | cut -d: -f1; }
minimize() { local t=$(window $1); sh ahl.desktop_tasks request $t minimize >> $O/drive.txt 2>&1; await 10 grep -q "desktop tasks: state $t.* away" $O/broker.log && echo $1 >> $O/minimized.txt; }
start call2 $Q/$P.Main; c $Q dial; await 15 app active; await 10 app microphone; rm -f $O/minimized.txt; minimize $Q; start call $P/.Main; c $Q later; mark; sleep 24; step minimized
c $Q hangup; await 10 app ended; mark; c $P record; await 10 app microphone; minimize $P; mark; sleep 14; step recorded
kill $REC; wait $REC 2>/dev/null
world_stop; kill $MIC $NP 2>/dev/null
python3 -I - $O <<'PY2' > $O/tones.txt
import sys, math, struct
o = sys.argv[1]; d = open(o + '/out.raw', 'rb').read()
def tone(c, f, n=4800):   # the seconds of the tone in it
    t = 0
    for i in range(0, len(c) - n, n):
        w = c[i:i + n]; k = 2 * math.cos(2 * math.pi * f / 48000); a = b = 0.0
        for x in w: a, b = x + k * a - b, a
        if (a * a + b * b - k * a * b) * 2 / n / n > 10000: t += 1
    return t / 10
for l in open(o + '/times-step.txt'):
    name, s, e = l.split(); i, j = max(0, int(s)) * 96, min(int(e) * 96, len(d)); c = struct.unpack('<%dh' % ((j - i) // 2), d[i:j]) if j > i else ()
    print(name, 'ring %.1f voice %.1f music %.1f of %.1f s' % (tone(c, 880), tone(c, 440), tone(c, 1500), len(c) / 48000))
PY2
hz() { awk -v n=$1 -v c=$2 '$1 == n {for (i = 2; i < NF; i++) if ($i == c) print $(i + 1)}' $O/tones.txt; }   # STEP ring|voice|music: its seconds
ge() { awk -v a="$1" -v b=$2 'BEGIN {exit !(a != "" && a >= b)}'; }; no() { awk -v a="$1" 'BEGIN {exit !(a != "" && a <= 0.6)}'; }
pid2() { sed -n 's/^\([0-9]*\) control$/\1/p' $O/s-second.txt | tail -1; }   # call2's process
s() { grep -qE "$2" $O/s-$1.txt; }; n() { grep -qE "$2" $O/n-$1.txt; }
chk "Telecom is there: the feature, a self-managed account for each way" "s stays 'feature true account true' && s ring 'feature true account true'"
chk "a call whose window is closed goes on: 40 s without a window the voice plays ($(hz stays voice) s) and the world stays" "ge '$(hz stays voice)' 38 && s stayed 'ended'"
chk "... its audio: mode in communication, the microphone is heard; normal again after it" "s stays 'state mode 3 ' && s stays 'microphone [0-9]+ peak [0-9]{4}' && s stayed 'state mode 0 '"
chk "an incoming call: the notification with the caller, Decline and Answer, critical (it stays)" "n ring '^NOTIFY .*\|Anna\|.*action0,Decline,action1,Answer\|.*urgency=2'"
chk "... it rings until answered ($(hz ring ring) s), its window opens: no window of Android had the focus" "ge '$(hz ring ring)' 2 && s ring 'window opened'"
chk "answered in the notification: the ringing ends ($(hz answer ring) s), voice ($(hz answer voice) s) and microphone, an ongoing call's notification that does not stay in the way" "no '$(hz answer ring)' && ge '$(hz answer voice)' 2 && s answer 'microphone [0-9]+ peak [0-9]{4}' && s answer 'state mode 3 ' && n answer 'action0,Hang Up\|.*urgency=[01]'"
chk "a USB headset comes and goes in the call: Telecom's endpoint and the communication device; the voice plays on at the desktop's default sink ($(hz plugged voice) s)" "s plugged 'endpoint 3 ' && s plugged 'state mode 3 device 22/' && ge '$(hz plugged voice)' 1 && s unplugged 'endpoint 4 '"
chk "hung up in the notification: ended, the audio mode normal again, the notification gone" "s hangup ended && s hangup 'state mode 0 ' && n hangup '^CLOSE '"
chk "its window has the focus: the notification alone, no window sent; the desktop plays the ringtone again and again" "s focused ringing && ! s focused window && [ \$(grep -c '^NOTIFY .*sound-file=' $O/n-focused.txt) -ge 2 ]"
chk "... declined there: ended, no ringing after it" "s declined ended && n declined '^CLOSE ' && ! grep -A9 '^CLOSE ' $O/n-declined.txt | grep -q '^NOTIFY'"
chk "the desktop locked: the call's window is sent; the display sleeps again after the call" "s locked 'window opened' && [ -s $O/again.txt ]"
chk "another app's music pauses for the call ($(hz ducked music) s of it) and goes on after it ($(hz resumed music) s)" "s ducked 'music focus -2' && ge '$(hz ducked voice)' 2 && no '$(hz ducked music)' && s resumed 'music focus 1$' && ge '$(hz resumed music)' 1.5"
chk "a second app's call during one that cannot be held: Telecom's notification says that answering ends it" "n second '\|Calltest2 call from Berta\|Answering will end your Calltest call\|\|action0,Answer,action1,Decline'"
chk "... answered there: the first ends, the second is active and has the microphone" "s switched 'telecom disconnect' && s switched 'telecom answer' && ge '$(hz switched voice)' 1 && s switched '^$(pid2) microphone [0-9]+ peak [0-9]{4}'"
chk "... during one that can be held: it is held, the second has the microphone" "s held 'telecom hold' && s held 'answer ok' && s held '^$(pid2) microphone [0-9]+ peak [0-9]{4}'"
chk "after all calls: none left in Telecom, the audio mode normal, no crash" "grep -q 'mCalls: *$' $O/telecom-end.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $L"
chk "a call whose window is minimized goes on ($(hz minimized voice) s of voice), its microphone is heard" "grep -qx $Q $O/minimized.txt && ge '$(hz minimized voice)' 15 && [ \$(sed '/ again/,\$d' $O/s-minimized.txt | grep -cE 'microphone [0-9]+ peak [0-9]{4}') -ge 10 ]"
chk "... its app starts its services anew by itself, a music app's next title and the call's with the microphone" "s minimized 'player foreground next' && s minimized ' foreground\$' && ! s minimized 'again .*Exception' && [ \$(sed '1,/ again\$/d' $O/s-minimized.txt | grep -cE 'microphone [0-9]+ peak [0-9]{4}') -ge 5 ]"
chk "a recording goes on in a minimized window" "grep -qx $P $O/minimized.txt && [ \$(grep -cE 'microphone [0-9]+ peak [0-9]{4}' $O/s-recorded.txt) -ge 20 ] && ! s recorded 'peak [0-9]{1,2}\$'"
cat $O/tones.txt
world_end
