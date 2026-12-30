#!/bin/bash
# Smoke test "limits": what an app may ask for beyond any use, or a provider that never answers, does not end or stop the world, on world.sh with a test desktop session (app hello, ahl.hello.Limits).
# A very long title, service names, a clip whose type has a line break, a clip whose provider hangs, a sensitive clip and its clearing (wl-paste), a drag shadow of 6000 x 6000 px, a program that outlives its stopped app.
# usage: limits.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello
WORLD_MAX_S=280 world_start
install_apks $B/hello.apk
start main $P/.Main; waitfor 'HELLO onResume' 30; waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "keyboard focus on task $T1\$" 10
step() { sh activity broadcast -a $P.LIMITS -p $P --es step $1 >> $O/broadcast.txt 2>&1; waitfor "HELLO limits $1" 10; }
clip() { sh activity broadcast -a $P.CLIP -p $P --es "$@" >> $O/broadcast.txt 2>&1; }
bwait() { await $2 grep -qE "$1" $O/broker.log; }
paste() { timeout 5 wl-paste "$@" 2>&1; }
alive() { kill -0 $BW 2>/dev/null && timeout 20 $T/own/bin/ahl sandbox am cmd cmd activity get-current-user 2>/dev/null | grep -qx 0; }
# more descriptors of the user's programs under way than the session's soft limit of open files: the kernel lets a process under that limit send none (200 and 100 here, no other program feels it)
python3 -I -c '
import array, socket
f = open("/dev/null"); a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
a.sendmsg([b"x"], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", [f.fileno()] * 200))])
print("sent", flush=True); input()' < <(sleep 60) > $O/underway.txt 2>&1 & UW=$!
await 10 grep -q sent $O/underway.txt; (ulimit -Sn 100; sh package path $P) > $O/underway-path.txt 2>&1; kill $UW
sh activity broadcast -a $P.LIMITS -p $P --es step names > $O/names.txt 2>&1; waitfor 'HELLO limits names done' 60
clip file break$T1.png; waitfor "HELLO clip set file break" 10; sleep 3
clip file hang.txt; waitfor 'HELLO clip set file hang.txt' 10; sleep 1; T0=$(date +%s)
clip set after-hang; bwait 'desktop clipboard: the clip to the desktop: 10 bytes of text' 20; TH=$(( $(date +%s) - T0 ))
clip file hang.txt; clip set after-second; bwait 'desktop clipboard: the clip to the desktop: 12 bytes of text' 20
# a click gives the world's selection its serial (Wayland: only an input of the user sets one)
spectacle -b -n -f -o $O/shot-one.png > /dev/null 2>&1; F=$T/own/bin/fakein
area() { python3 -I $B/windowshot.py $O/shot-$1.png $2 | awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}'; }
read -r X Y W Q < <(area one 2a7f62); [ -n "$Q" ] && $F abs $((X + W / 2)) $((Y + Q / 2)) sleep 80 btn 272 1 sleep 60 btn 272 0 sleep 300
clip set open-word; bwait 'the clip to the desktop: 9 bytes of text' 10; sleep 1; paste -l > $O/types-open.txt; paste -n > $O/open.txt
step secret; bwait 'the clip to the desktop: 11 bytes of text' 10; sleep 1; paste -l > $O/types-secret.txt; paste -n > $O/secret.txt; paste -n -t x-kde-passwordManagerHint > $O/hint.txt
step clear; sleep 2; paste -l > $O/types-clear.txt
step huge; sleep 1; spectacle -b -n -f -o $O/shot-huge.png > /dev/null 2>&1
read -r X Y W Q < <(area huge 13a7e5)
if [ -n "$Q" ]; then
  a=(abs $((X + 60)) $((Y + Q / 2)) sleep 80 btn 272 1 sleep 80); for i in 1 2 3 4; do a+=(abs $((X + 60 - 3 * i)) $((Y + Q / 2)) sleep 30); done
  a+=(sleep 600); for i in $(seq 30); do a+=(abs $((X + 48 - 4 * i)) $((Y + Q / 2)) sleep 16); done
  $F "${a[@]}" sleep 400; bwait "an app's drag's shadow [0-9]+x[0-9]+ touched" 15; $F btn 272 0 sleep 300
fi
alive; A=$?
step title; sleep 2
step orphan; world_pids '^/system/bin/sleep 9871$' > $O/orphan.txt; sh activity force-stop $P
await 25 world_none '^/system/bin/sleep 9871$'; world_pids '^/system/bin/sleep 9871$' > $O/orphan-left.txt
bwait "system zygote: AOSP's zygote of uid $(uidof $P) ended: no process of its app left" 5
world_stop; kill $(world_pids '^/system/bin/sleep 9871$') 2> /dev/null
chk "a shell command while 200 descriptors are under way, more than its session's limit of open files (100): $(tail -1 $O/underway-path.txt | cut -c1-60)" "grep -q sent $O/underway.txt && grep -q '^package:/data/app/' $O/underway-path.txt"
chk "a title of 60000 bytes: the desktop's connection stands" "grep -q 'HELLO limits title' $L $WL/*.log && ! grep -q \"compositor's connection broke\|Data too big\" $L"
chk "service names no service can have are not noted, others at most 4096 times ($(grep -c 'may not find limits.name' $O/broker.log))" \
  "grep -q 'HELLO limits names done' $L $WL/*.log && ! grep -q 'may not find long' $O/broker.log && [ \$(grep -c 'may not find limits.name' $O/broker.log) -lt 4097 ] && grep -q 'may not find limits.name1\$' $O/broker.log"
chk "a clip's type with a line break: no line of the app reaches the bridge" "grep -q 'HELLO clip set file break' $L $WL/*.log && ! grep -q 'app io.forged' $L"
chk "a clip whose provider never answers: the next one goes to the desktop ($TH s later)" \
  "grep -q 'no answer of its provider in time' $O/broker.log && grep -q 'the clip to the desktop: 10 bytes of text' $O/broker.log && [ '$TH' -le 15 ]"
chk "... the same provider again is not waited for" "grep -q 'its provider still owes an earlier file' $O/broker.log && grep -q 'the clip to the desktop: 12 bytes of text' $O/broker.log"
chk "a clip on the desktop, without a hint for clipboard histories" "grep -qx open-word $O/open.txt && ! grep -q x-kde-passwordManagerHint $O/types-open.txt"
chk "a sensitive clip: with the hint, its content secret" "grep -qx secret-word $O/secret.txt && grep -qx x-kde-passwordManagerHint $O/types-secret.txt && grep -qx secret $O/hint.txt"
chk "Android's clip cleared: the desktop has none ($(head -1 $O/types-clear.txt))" "! grep -q text/plain $O/types-clear.txt && [ -s $O/types-clear.txt ]"
chk "a drag shadow of 6000 x 6000 px: smaller on the desktop, held at its place, the world goes on" "grep -q \"an app's drag's shadow 2048x2048 touched at 1024,512, \" $O/broker.log && [ $A = 0 ]"
chk "a program the stopped app had started ends with its sandbox" "[ -s $O/orphan.txt ] && [ ! -s $O/orphan-left.txt ]"
chk "the system services have the heap of system_server (dalvik.vm.heapsize)" "grep -q 'broker: serving .* heap_mb=512 ' $O/broker.log"
world_end
