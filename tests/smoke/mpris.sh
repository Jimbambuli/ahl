#!/bin/bash
# Smoke test "mpris": an app's media session as a player of the desktop (ahl.DesktopMedia, MPRIS 2 on the test's own session
# bus, world_bus): systest's step mediasession makes a session (metadata, paused, its actions) and activates it; then
#  - the app is a player: its name org.mpris.MediaPlayer2.io.github.Jimbambuli.ApkStarter.PACKAGE, org.mpris.MediaPlayer2
#    with the app's label and desktop entry, org.mpris.MediaPlayer2.Player with the session's state, metadata and actions;
#  - the desktop's PlayPause, Seek and Next (its media widget, its media keys) reach the session's callbacks, the new state
#    comes back (PropertiesChanged, a Seeked); Stop: the app ends its session and the player is gone.
# usage: mpris.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.systest; N=org.mpris.MediaPlayer2.io.github.Jimbambuli.ApkStarter.$P
world_bus
world_start
install_apks $B/systest.apk
gdbus monitor --session --dest $N > $O/monitor.txt 2>&1 & MON=$!
start systest $P/.Main --es io.github.jimbambuli.ahl.steps mediasession
waitfor 'SYS mediasession active' 60
names() { gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.ListNames; }
for i in $(seq 100); do names | grep -q "'$N'" && break; sleep 0.1; done
names > $O/names.txt
m() { gdbus call --session --dest $N --object-path /org/mpris/MediaPlayer2 --method "$@"; }
m org.freedesktop.DBus.Properties.GetAll org.mpris.MediaPlayer2 > $O/root.txt 2>&1
m org.freedesktop.DBus.Properties.GetAll org.mpris.MediaPlayer2.Player > $O/player1.txt 2>&1
m org.mpris.MediaPlayer2.Player.PlayPause > $O/calls.txt 2>&1; waitfor 'SYS mediasession onPlay' 10; sleep 0.5
m org.freedesktop.DBus.Properties.Get org.mpris.MediaPlayer2.Player PlaybackStatus > $O/status2.txt 2>&1
m org.mpris.MediaPlayer2.Player.Seek 30000000 >> $O/calls.txt 2>&1; waitfor 'SYS mediasession onSeekTo' 10
m org.mpris.MediaPlayer2.Player.Next >> $O/calls.txt 2>&1; waitfor 'SYS mediasession onSkipToNext' 10
m org.mpris.MediaPlayer2.Player.Stop >> $O/calls.txt 2>&1; waitfor 'SYS mediasession released' 10
for i in $(seq 100); do names | grep -q "'$N'" || break; sleep 0.1; done
names > $O/names-after.txt; sleep 0.5; kill $MON 2>/dev/null
world_stop
applog $P > $O/app.log
chk "the app with an active media session is a player of the desktop ($N)" "grep -q \"'$N'\" $O/names.txt"
chk "... its label and desktop entry (org.mpris.MediaPlayer2), no track list, raised by its session's activity" "grep -q \"'Identity': <'Systest'>\" $O/root.txt && grep -q \"'DesktopEntry': <'$P'>\" $O/root.txt && grep -q \"'HasTrackList': <false>\" $O/root.txt && grep -q \"'CanRaise': <true>\" $O/root.txt"
chk "... the session's state and metadata (org.mpris.MediaPlayer2.Player)" "grep -q \"'PlaybackStatus': <'Paused'>\" $O/player1.txt && grep -q \"'xesam:title': <'Titel ä'>\" $O/player1.txt && grep -q \"'xesam:artist': <\\['Künstlerin'\\]>\" $O/player1.txt && grep -q \"'mpris:length': <int64 90000000>\" $O/player1.txt && grep -q \"'Position': <int64 1000000>\" $O/player1.txt"
chk "... what it can, from the session's actions" "grep -q \"'CanPlay': <true>\" $O/player1.txt && grep -q \"'CanSeek': <true>\" $O/player1.txt && grep -q \"'CanGoNext': <true>\" $O/player1.txt && grep -q \"'CanGoPrevious': <false>\" $O/player1.txt"
chk "PlayPause of the desktop plays (the session's onPlay), the new state comes back (PropertiesChanged)" "grep -q 'SYS mediasession onPlay' $O/app.log && grep -q \"<'Playing'>\" $O/status2.txt && grep -q \"PropertiesChanged ('org.mpris.MediaPlayer2.Player', {'PlaybackStatus': <'Playing'>\" $O/monitor.txt"
chk "Seek by 30 s from where it plays (onSeekTo), the jump is a Seeked" "grep 'SYS mediasession onSeekTo' $O/app.log | awk '{ exit !(\$NF >= 32000 && \$NF < 33000) }' && grep -q 'org.mpris.MediaPlayer2.Player.Seeked (int64 3[23][0-9]\{6\},)' $O/monitor.txt"
chk "Next (onSkipToNext)" "grep -q 'SYS mediasession onSkipToNext' $O/app.log"
chk "Stop (onStop): the app ends its session, the player is gone" "grep -q 'SYS mediasession released' $O/app.log && ! grep -q \"'$N'\" $O/names-after.txt"
world_end
