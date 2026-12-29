#!/bin/bash
# Smoke test "notesound": the sounds of notifications (ahl.DesktopSounds) with audtest's channels: the system's sound, a sound of the app (880 Hz), silent, low importance; an update, a group whose summary alerts, an insistent one.
# A desktop that plays them (capability "sound") gets the sound as a file with the notification and Android plays nothing; for one that does not Android plays, unless its Do Not Disturb is on or not known, as a stream of the
# desktop's notification sounds (media.role Notification), which KDE's Do Not Disturb mutes (route-settings). A private PipeWire's null sink, no real audio device.
# AHL_TEST_SOUND=pulse: a private PulseAudio in PipeWire's place, without the muted notification sounds (module-stream-restore's, which pactl cannot set).
# usage: notesound.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.audtest
world_bus; python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.log 2>&1 & NP=$!
world_pipewire
world_start "${SOUND_ENV[@]}"
install_apks $B/audtest.apk; sh package grant $P android.permission.POST_NOTIFICATIONS > $O/grant.txt 2>&1
start aud $P/.Main --ez notes true; waitfor "Displayed $P|TestNotify" 10; sleep 1
td() { gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method io.github.jimbambuli.ahl.TestNotify."$@" >> $O/drive.txt 2>&1; }
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!; T0=$(date +%s%3N)
# NAME NOTE [S]: the notification, then S s: "NAME start end", and the desktop's lines meanwhile in OUTDIR/n-NAME.txt
note() { local n=$(grep -c . $O/notify.log) s=$(date +%s%3N)
  sh activity broadcast -a $P.NOTE -p $P --es note $2 >> $O/drive.txt 2>&1; sleep ${3:-3}
  echo "$1 $((s - T0)) $(( $(date +%s%3N) - T0 ))" >> $O/times-note.txt; tail -n +$((n + 1)) $O/notify.log > $O/n-$1.txt; }
rm -f $O/times-note.txt; NW=$(ls $AHL_RUN/sounds 2>/dev/null | wc -l)
# a new world's system sound is there once MediaProvider's first scan has found it (ModernMediaScanner, as on a new device)
sounding() { sh settings get system notification_sound | grep -q '^content://'; }
await 60 sounding || echo "no system notification sound after 60 s" >> $O/drive.txt
td Mode true false
note d-default default   # soon after the world's start, with AOSP's notification cooldown; off from here on: it lowers and mutes the next ones of an app
UP=$(grep -acE 'Posting BOOT_COMPLETED user #0' $L); sh settings put system notification_cooldown_enabled 0 >> $O/drive.txt 2>&1
note d-own own; note d-once once; note d-again again; note d-silent silent; note d-low low; note d-group group
cp -r $AHL_RUN/sounds $O/sounds 2>/dev/null; note x1 end 1
td Mode false false
# [ROLE]: the desktop has a stream of Android's now (pw.json), of a notification
android_stream() { python3 -I - $O/pw.json $1 <<'PY'
import json, sys
try: d = json.load(open(sys.argv[1]))
except ValueError: sys.exit(1)
p = [o["properties"] if "properties" in o else o.get("info", {}).get("props", {}) for o in d if o.get("type", "PipeWire:Interface:Node") == "PipeWire:Interface:Node"]
sys.exit(not any(q.get("application.name") == "Android" and (len(sys.argv) < 3 or q.get("media.role") in ("Notification", "event")) for q in p))
PY
}
note a-own own; note a-silent silent; { for i in $(seq 25); do if [ -n "$PW_PA" ]; then pactl -f json list sink-inputs; else pw-dump; fi > $O/pw.json; android_stream && break; sleep 0.1; done; } & SP=$!; note a-again again; wait $SP; note a-group group
note a-loop loop 6; note x2 end 4; note a-after silent
td Mode false true
note i-own own; td Mode false false; note x3 end 1
sh notification post -t Markup markup '1 < 2 & <b>x</b>' >> $O/drive.txt 2>&1; sleep 1   # a text that is no markup
# what an app gives does not come: its provider does not answer, its image is of 30000 x 30000 pixels. Another app (the shell) notifies meanwhile
other() { local n=$(grep -c . $O/notify.log) s=$(date +%s%3N); sh notification post -t Other$1 $1 text >> $O/drive.txt 2>&1; sleep 3
  echo "$1 $((s - T0)) $(( $(date +%s%3N) - T0 ))" >> $O/times-note.txt; tail -n +$((n + 1)) $O/notify.log > $O/n-$1.txt; }
note big big 4; note late late 1; other o-late; sleep 3; tail -5 $O/notify.log > $O/n-late.txt
td Mode true false; note latesound latesound 1; other o-latesound; sleep 3; tail -5 $O/notify.log > $O/n-latesound.txt; td Mode false false
note x4 end 1; note a-latesound latesound 1; other o-play
sleep 4   # the stream of the sound before has ended: the setting is for new ones
[ -n "$PW_PA" ] || { pw-metadata -n route-settings 0 'restore.stream.Output/Audio.media.role:Notification' '{"mute":true,"volumes":[1.0],"channels":["MONO"]}' Spa:String:JSON > $O/mute.txt 2>&1; sleep 0.5
other m-own; }
sleep 0.5; kill $REC; wait $REC 2>/dev/null
world_stop; kill $NP 2>/dev/null
python3 -I - $O <<'PY' > $O/tones.txt
import sys, math, struct, glob, os, wave
o = sys.argv[1]
def tone(c, rate, f=880.0, n=4800):   # the seconds of the tone in it, and the greatest level
    t = 0; top = 0.0
    for i in range(0, len(c) - n, n):
        w = c[i:i + n]; k = 2 * math.cos(2 * math.pi * f / rate); a = b = 0.0
        for x in w: a, b = x + k * a - b, a
        top = max(top, max(map(abs, w)) / 32768); e = sum(x * x for x in w)
        if e > n * 100 and (a * a + b * b - k * a * b) * 2 / n / e > 0.5: t += 1
    return t * n / rate, top
d = open(o + '/out.raw', 'rb').read()
for l in open(o + '/times-note.txt'):
    name, s, e = l.split(); i, j = int(s) * 48 * 2, min(int(e) * 48 * 2, len(d)); c = struct.unpack('<%dh' % ((j - i) // 2), d[i:j]) if j > i else ()
    print(name, 'sink %.1f s of 880 Hz, peak %.4f' % tone(c, 48000))
for f in sorted(glob.glob(o + '/sounds/*.wav')):
    w = wave.open(f); c = struct.unpack('<%dh' % (w.getnframes() * w.getnchannels()), w.readframes(w.getnframes()))[::w.getnchannels()]
    print(os.path.basename(f), 'file %.1f s of 880 Hz, peak %.4f' % tone(c, w.getframerate(), n=w.getframerate() // 10))
PY
hint() { grep '^NOTIFY' $O/n-$1.txt | grep -v 'Summary|' | tail -1 | grep -oE '(sound-file=[^,]*|suppress-sound=True)'; }   # what the desktop was told
lvl() { awk -v n=$1 '$1 == n {print $NF}' $O/tones.txt; }; hz() { awk -v n=$1 '$1 == n {print $3}' $O/tones.txt; }
quiet() { awk -v v="$(lvl $1)" 'BEGIN {exit !(v != "" && v < 0.0005)}'; }; rings() { awk -v v="$(hz $1)" 'BEGIN {exit !(v >= 0.3)}'; }
wav() { basename "$(hint $1 | sed 's/^sound-file=//')"; }
chk "a desktop that plays sounds: the system's notification sound comes with the notification as a file ($(hint d-default)), also in the first 2 minutes after BOOT_COMPLETED" "[ '$UP' = 1 ] && [ -s \"$O/sounds/$(wav d-default)\" ] && [ '$(wav d-default)' != '$(wav d-own)' ]"
chk "... the app's own sound of its channel, an MP3 in its APK: a WAV file of it ($(grep "^$(wav d-own) " $O/tones.txt))" "grep -q '^$(wav d-own) file' $O/tones.txt && awk '\$1 == \"$(wav d-own)\" {exit !(\$3 >= 0.3)}' $O/tones.txt"
chk "... an update that alerts once is silent, one that alerts again has the sound and is shown anew" "[ '$(hint d-once)' = suppress-sound=True ] && [ '$(wav d-again)' = '$(wav d-own)' ] && grep -q '^CLOSE ' $O/n-d-again.txt"
chk "... silent and low channels: no sound ($(hint d-silent), $(hint d-low))" "[ '$(hint d-silent)' = suppress-sound=True ] && [ '$(hint d-low)' = suppress-sound=True ]"
chk "... a group that alerts with its summary: the child, which is shown, has the sound, once" "[ '$(wav d-group)' = '$(wav d-own)' ] && [ \$(grep -c '^NOTIFY' $O/n-d-group.txt) = 1 ]"
Q=; for n in d-default d-own d-again d-group; do quiet $n || Q="$Q $n $(lvl $n)"; done
chk "... Android plays none of them itself${Q:+:$Q}" "[ -z '$Q' ]"
chk "a desktop without sounds, not in Do Not Disturb: Android plays the channel's sound ($(hz a-own) s), again for an update ($(hz a-again) s), a group's ($(hz a-group) s), none of a silent channel" "rings a-own && rings a-again && rings a-group && quiet a-silent"
chk "... as a stream of the desktop's notification sounds (media.role Notification, PulseAudio's event, named Android)" "android_stream role"
chk "... an insistent one ($(hz a-loop) s) until it is cancelled" "rings a-loop && quiet a-after"
chk "... in Do Not Disturb (Inhibited): shown, no sound" "grep -q '^NOTIFY' $O/n-i-own.txt && quiet i-own && ! rings i-own"
[ -n "$PW_PA" ] || chk "... the desktop's notification sounds muted, as KDE's Do Not Disturb does: nothing is heard ($(lvl m-own))" "grep -q '^NOTIFY' $O/n-m-own.txt && quiet m-own"
chk "an image of 30000 x 30000 pixels: the notification comes with it, smaller, and the world goes on" "grep '|Note big|' $O/n-big.txt | grep -q 'image-data=128x128' && ! grep -q 'FATAL EXCEPTION' $O/broker.log"
chk "an app whose image does not come: shown without it after 5 s, another app's notification at once" "grep -q '|Othero-late|' $O/n-o-late.txt && ! grep -q '|Note late|' $O/n-o-late.txt && grep '|Note late|' $O/n-late.txt | grep -vq image-data"
chk "... whose sound does not come: silent after 5 s, another app's at once with its sound" "grep '|Othero-latesound|' $O/n-o-latesound.txt | grep -q sound-file && grep '|Note latesound|' $O/n-latesound.txt | grep -q suppress-sound=True"
chk "... where Android plays: another app's sound is heard ($(lvl o-play))" "awk -v v='$(lvl o-play)' 'BEGIN {exit !(v > 0.001)}'"
chk "a text with < and & reaches a desktop that reads markup as the same text" "grep '|Markup|' $O/notify.log | grep -qF '|1 &lt; 2 &amp; &lt;b&gt;x&lt;/b&gt;|'"
world_end
