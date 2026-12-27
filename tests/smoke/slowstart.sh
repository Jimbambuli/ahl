#!/bin/bash
# slowstart.sh TREE OUTDIR: a start that takes minutes (broker/ahl): while the broker lives no command gives up, removes its sockets or starts a second one;
# one that ends is said at once; the limit is 180 s. The render server's wait too. The command line is the tree's, the world a stand-in (slowstart.py) that serves when the test says so.
# No real waiting: the commands' `sleep` only counts and takes 2 ms, so 400 polls (40 s to them) pass in seconds.
T=$(readlink -f $1) O=$2; mkdir -p $O; O=$(readlink -f $O); : > $O/summary.txt; ok=0
SELF=$(dirname "$(readlink -f "$0")")
X=$(mktemp -d /tmp/ahl-slow.XXXXXX)   # (a socket's path is short)
chk() { local r="ok    "; eval "$2" || { r="FAIL  " ok=1; }; echo "$r $1" | tee -a $O/summary.txt; }
mkdir -p $X/tree/broker $X/tree/own/bin $X/bin $X/w $X/run $X/home
cp $T/broker/{ahl,layout.sh,ask} $X/tree/broker/
# the graphics device is a file of the test's (the machine's /dev/udmabuf is not the matter, nor may its absence fail the other checks)
sed -i "s#\[ -e /dev/udmabuf \]#[ -e $X/gfx ]#; s#-r /dev/udmabuf#-r $X/gfx#; s#-w /dev/udmabuf#-w $X/gfx#" $X/tree/broker/ahl; : > $X/gfx
# the native world's sandbox is not the matter here
cat > $X/tree/broker/host.sh <<E
host_ready() { :; }; host_scope() { :; }; session_env() { :; }
world_sandbox() { python3 -I $SELF/slowstart.py $X/w; }
E
printf '#!/bin/bash\necho "$1" >> %s\nexec /usr/bin/sleep 0.002\n' $X/polls > $X/bin/sleep
printf '#!/bin/bash\necho $$ >> %s\nwhile /usr/bin/sleep 0.05; do grep -qE "^app" /dev/stdin && exit; grep -qE "^error" /dev/stdin && [ ! -e %s ] && exit; done\n' $X/splashes $X/unread > $X/tree/own/bin/ahl_splash
chmod +x $X/bin/sleep $X/tree/own/bin/ahl_splash
export PATH=$X/bin:$PATH XDG_RUNTIME_DIR=$X/run HOME=$X/home XDG_DATA_HOME=$X/home/.local/share AHL_HOME=$X/d WAYLAND_DISPLAY=none
unset DISPLAY AHL_TREE AHL_CLI DBUS_SESSION_BUS_ADDRESS
A=$X/tree/broker/ahl
polls() { wc -l < $X/polls; }
until_() { local e=$((SECONDS + $1)); shift; until eval "$*"; do [ $SECONDS -lt $e ] || return 1; /usr/bin/sleep 0.02; done; }
worlds() { cat $X/w/worlds 2> /dev/null | wc -l; }
polled() { local n=$(($(polls) + 400)); until_ 60 "[ \$(polls) -gt $n ]"; }
end_world() { kill -KILL $(cat $X/w/worlds 2> /dev/null) 2> /dev/null; until_ 10 "flock -n $X/d/broker.lock true"; rm -f $X/w/*; }
trap 'kill -KILL $(cat $X/w/worlds $X/splashes 2> /dev/null) 2> /dev/null; cp $X/d/log/broker.log $O/ 2> /dev/null; rm -r --one-file-system $X' EXIT
: > $X/polls; : > $X/splashes
chk "a start may take 180 s" "grep -qx 'START_S=180' $A"

# two commands at once, the world serves after more polls than 30 s have
$A start a.first > $O/first.txt 2>&1 & C1=$!
$A start a.second > $O/second.txt 2>&1 & C2=$!
chk "a world starts" "until_ 20 '[ \$(worlds) = 1 ]'"
polled
chk "after 40 s without an answer both commands still wait, with the splash screen" "kill -0 $C1 && kill -0 $C2 && kill -0 \$(head -1 $X/splashes)"
touch $X/w/go; wait $C1; r1=$?; wait $C2; r2=$?
chk "once it serves both are answered ($r1, $r2)" "[ $r1$r2 = 00 ] && grep -q '^start a.first' $O/first.txt && grep -q '^start a.second' $O/second.txt"
chk "one world, one splash screen" "[ \$(worlds) = 1 ] && [ \$(wc -l < $X/splashes) = 1 ]"
end_world

# the command that started the world is gone (its terminal closed): the next one waits for this world
setsid $A start a.first > $O/gone.txt 2>&1 & C1=$!
until_ 20 '[ $(worlds) = 1 ]'; kill -KILL -- -$C1; wait $C1 2> /dev/null
$A start a.second > $O/joined.txt 2>&1 & C2=$!
polled
chk "the next command waits for the world of one that was killed" "kill -0 $C2 && [ \$(worlds) = 1 ]"
touch $X/w/go; wait $C2; r2=$?
chk "... and is answered by it ($r2)" "[ $r2 = 0 ] && [ \$(worlds) = 1 ] && grep -q '^start a.second' $O/joined.txt"
end_world

# the world ends while it starts
$A start a.first > $O/died.txt 2>&1 & C1=$!
until_ 20 '[ $(worlds) = 1 ]'; t=$SECONDS; touch $X/w/die; wait $C1; r1=$?
chk "a broker that ends is said at once ($r1 after $((SECONDS - t)) s)" "[ $r1 = 1 ] && [ $((SECONDS - t)) -le 2 ] && grep -q 'the Android services did not start' $O/died.txt"
end_world

# its message stands until the user closes it: the next command starts the world meanwhile, the message stays its own
touch $X/unread; : > $X/splashes
$A start a.first > $O/message.txt 2>&1 & C1=$!
until_ 20 '[ $(worlds) = 1 ]'; touch $X/w/die; until_ 10 "grep -q 'did not start' $O/message.txt"; rm -f $X/w/*
$A start a.second > $O/meanwhile.txt 2>&1 & C2=$!
chk "a message that stands does not hold the next start" "until_ 10 '[ \$(worlds) = 1 ]' && kill -0 $C1 && kill -0 \$(head -1 $X/splashes)"
touch $X/w/go; wait $C2; r2=$?
chk "... the next command is answered, the message still stands ($r2)" "[ $r2 = 0 ] && grep -q '^start a.second' $O/meanwhile.txt && kill -0 $C1 && kill -0 \$(head -1 $X/splashes)"
rm $X/unread; wait $C1; r1=$?
chk "... closed, its command ends with the error ($r1)" "[ $r1 = 1 ] && ! grep -q '^start a.first' $O/message.txt && [ -z \"\$(find $X/d -name 'failed*')\" ]"
end_world

# worlds that end for a restart: SurfaceFlinger's end (zygote) brings the next one, ever later while they end soon
$A start a.first > $O/restart.txt 2>&1 & C1=$!
until_ 20 '[ $(worlds) = 1 ]'; touch $X/w/go; wait $C1; : > $X/polls
for i in 2 3 4 5; do touch $X/w/zygote.restart; until_ 20 "[ \$(worlds) = $i ]"; until_ 20 "grep -q serving $X/d/log/broker.log"; done
R=$(grep -xE '0|5|10|20|40|60' $X/polls | tr '\n' ' ')
chk "a world whose SurfaceFlinger ends is followed by the next, ever later ($(worlds) worlds, pauses $R)" "[ \$(worlds) = 5 ] && [ '$R' = '0 5 10 20 ' ]"
$A start a.second > $O/restarted.txt 2>&1; r2=$?
chk "... which answers commands ($r2)" "[ $r2 = 0 ] && [ \$(worlds) = 5 ] && grep -q '^start a.second' $O/restarted.txt"
B5=$(ps -o ppid= -p $(tail -1 $X/w/worlds) | tr -d ' ')
kill -TERM $B5; touch $X/w/zygote.restart; until_ 10 "flock -n $X/d/broker.lock true"
chk "one that ends with the session is not" "[ \$(worlds) = 5 ] && flock -n $X/d/broker.lock true"
end_world

# the limit, as 1 s
sed -i 's/^START_S=180$/START_S=1/' $A
$A start a.first > $O/limit.txt 2>&1; r1=$?
$A start a.second > $O/limit2.txt 2>&1; r2=$?
chk "at the limit both commands say so ($r1, $r2)" "[ $r1$r2 = 11 ] && grep -q 'did not answer within 1 s' $O/limit.txt && grep -q 'did not answer within 1 s' $O/limit2.txt"
chk "... and leave the one world alone" "[ \$(worlds) = 1 ] && kill -0 \$(cat $X/w/worlds)"
touch $X/w/go; until_ 10 "[ -S $X/d/run/sock/shell.sock ]"
$A start a.third > $O/third.txt 2>&1; r1=$?
chk "... which answers the next command when it serves ($r1)" "[ $r1 = 0 ] && [ \$(worlds) = 1 ] && grep -q '^start a.third' $O/third.txt"
end_world

# the render server of a sandbox: waited for while it lives, more polls than 5 s have
. $T/broker/render-server.sh; mkdir -p $X/rs
/usr/bin/sleep 100 & RENDER_SERVER=$!
render_server_ready $X/rs 2> $O/render.txt & R=$!
until_ 60 "[ \$(polls) -gt $(($(polls) + 1000)) ]"
chk "a render server that takes longer than 10 s is still waited for" "kill -0 $R"
python3 -I -c "import socket; socket.socket(socket.AF_UNIX).bind('$X/rs/vtest')"; wait $R; r1=$?
chk "... until its socket is there ($r1)" "[ $r1 = 0 ]"
rm $X/rs/vtest; echo gone > $X/rs/server.log; kill $RENDER_SERVER; wait $RENDER_SERVER 2> /dev/null; t=$SECONDS
render_server_ready $X/rs 2> $O/render2.txt; r1=$?
chk "one that ended is said at once ($r1 after $((SECONDS - t)) s)" "[ $r1 = 1 ] && [ $((SECONDS - t)) -le 1 ] && grep -q 'no socket: gone' $O/render2.txt"

# a sandbox's start that ended while it moved a package's data into the app's root (box.sh in a Flatpak: group, place): the next one goes on, nothing is lost
eval "$(sed -n '/^    plain() {/,/^      place \$AHL_APPS/p' $T/broker/box.sh)"
AHL_APPS=$X/apps d=$X/apps/sys G=$X/apps/sys/pkg CP=misc/profiles/cur/0
whole() { [ "$(cat $AHL_APPS/$1/ce/f $AHL_APPS/$1/de/f $AHL_APPS/$1/prof/f | tr '\n' ' ')" = "ce de prof " ] && [ -L $AHL_APPS/$1 ] && [ -f $d/root/data/$1/f ] && [ -f $d/root/user_de/0/$1/f ]; }
for p in p.ce p.de p.pkg; do mkdir -p $AHL_APPS/$p/{ce,de,prof}; for k in ce de prof; do echo $k > $AHL_APPS/$p/$k/f; done; done
mkdir -p $d/root/data $d/root/user_de/0 $d/root/$CP $G
( group p.ce p.de p.pkg ) > $O/move.txt 2>&1
chk "a package's data is moved into the root" "whole p.ce && whole p.de && whole p.pkg"
rm $AHL_APPS/p.ce/ce $AHL_APPS/p.de/de $AHL_APPS/p.pkg   # as after a move without its link
( group p.ce p.de p.pkg ) > $O/move2.txt 2>&1; r1=$?
chk "a move that was interrupted goes on at the next start ($r1)" "[ $r1 = 0 ] && whole p.ce && whole p.de && whole p.pkg && [ ! -s $O/move2.txt ]"
rm $AHL_APPS/p.ce/ce $AHL_APPS/p.de/de $AHL_APPS/p.pkg/prof; mkdir -p $AHL_APPS/p.ce/ce/cache $AHL_APPS/p.de/de/{cache,code_cache} $AHL_APPS/p.pkg/prof   # and installd's anew
( group p.ce p.de p.pkg ) > $O/move3.txt 2>&1; r1=$?
chk "... also when installd has made the directories anew ($r1)" "[ $r1 = 0 ] && whole p.ce && whole p.de && whole p.pkg && [ ! -s $O/move3.txt ]"
rm $AHL_APPS/p.ce/ce; mkdir $AHL_APPS/p.ce/ce; echo other > $AHL_APPS/p.ce/ce/g
( group p.ce ) > $O/move4.txt 2>&1; r1=$?
chk "... but data in both places is not chosen from ($r1)" "[ $r1 = 1 ] && [ -f $AHL_APPS/p.ce/ce/g ] && [ -f $d/root/data/p.ce/f ] && grep -q 'data at' $O/move4.txt"
# Android's graphics need /dev/udmabuf: one that is missing or not open to the user is said at once (terminal, splash screen), no world starts
end_world; chmod 000 $X/gfx
$A start a.first > $O/gfx1.txt 2>&1; r1=$?; s1=$(cat $X/d/run/splash.last 2> /dev/null)
chk "a graphics device the user cannot open: said at once, no world ($r1)" "[ $r1 = 1 ] && [ \$(worlds) = 0 ] && grep -q 'udmabuf is not open to you.*TAG+=\"uaccess\"' $O/gfx1.txt && grep -q '^error .*udmabuf is not open to you' <<< \"\$s1\""
rm -f $X/gfx
$A start a.first > $O/gfx2.txt 2>&1; r2=$?
chk "... one that is missing too ($r2)" "[ $r2 = 1 ] && [ \$(worlds) = 0 ] && grep -q 'udmabuf is missing.*modprobe udmabuf' $O/gfx2.txt"
exit $ok
