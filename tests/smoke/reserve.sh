#!/bin/bash
# Smoke test "reserve": the sandbox kept ahead for the app used most (ahl.Reserve), on world.sh with a test desktop session.
# Covers: nothing runs in it but its zygote, ActivityManagerService knows no process of it, the app's start takes it; one whose app has lost INTERNET or has other code since is
# discarded, the start gets a new one with what the app may have now; none for an app that was stopped, none once switched off.
# usage: reserve.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; Q=io.github.jimbambuli.ahl.isoaside; QS=io.github.jimbambuli.ahl.isoshare; N=io.github.jimbambuli.ahl.isotest.NsProbe
WORLD_MAX_S=400 world_start
install_apks $B/hello.apk $B/isoshare.apk $B/isoaside.apk
U=$(uidof $P); UQ=$(uidof $Q)
zyg() { grep -c "system zygote: AOSP's zygote of $1 uid" $O/broker.log; }   # PACKAGE: its zygotes started
said() { [ $(grep -cE "$1" $O/broker.log) -gt ${2:-0} ]; }
kept() { grep -c "reserve: a sandbox for $1\$" $O/broker.log; }
box() { pgrep -o -f -- "--bind $AHL_APPS/$1/root /data "; }   # DIRECTORY: its sandbox' first process
net() { tr '\0' ' ' < /proc/$(box $1)/cmdline | grep -q -- ' --share-net ' && echo net || echo none; }
below() { local p q n; for p in $(pgrep .); do q=$p; while [ "${q:-0}" -gt 1 ]; do [ $q = $1 ] && { n=$(tr '\0' ' ' < /proc/$p/cmdline | sed 's/ .*//; s/.*\///'); [ "$n" != app_process64 ] || n=$(cat /proc/$p/comm); echo "$n"; break; }
  q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done | grep . | sort | uniq -c; }   # PID: the programs below it, of a copy of the zygote's its name
known() { dumpsys activity processes | grep -cE "ProcessRecord\{[^}]* [0-9]+:$1/"; }   # PACKAGE: its processes in ActivityManagerService

# hello is used most; another app in between: AOSP counts no launch of the app that was in front last, nor one that finds the window open
for i in 1 2 3 4; do start p$i $P/.Main; sh activity stop-app $P; [ $i = 4 ] || { start q$i $Q/$N; sh activity stop-app $Q; }; done
await 60 said "reserve: a sandbox for $P\$"; sleep 14   # (longer than an idle zygote's grace)
BOX=$(box $P); below ${BOX:-0} > $O/kept.txt; KNOWN=$(known $P); Z1=$(zyg $P); F1=$(grep -c "system zygote: $P uid" $O/broker.log)
start taken $P/.Main; Z2=$(zyg $P); BOX2=$(box $P); FORK=$(grep "system zygote: $P uid" $O/broker.log | tail -1 | grep -o '([0-9]* ms)')
# hello runs: the next one's. Its uid has INTERNET by isoshare alone
await 60 said "reserve: a sandbox for $Q\$"; NET1=$(net uid-$UQ); K1=$(box uid-$UQ)
sh package uninstall $QS > $O/uninstall.txt 2>&1
start rights $Q/$N; NET2=$(net $Q); K2=$(box $Q)
# other code
BEFORE=$(kept $P); sh activity stop-app $P; await 60 said "reserve: a sandbox for $P\$" $BEFORE; Z3=$(zyg $P)
INSTALL_ARGS=-r install_apks $B/hello.apk; start code $P/.Main; Z4=$(zyg $P)
# stopped by the user, then switched off
BEFORE=$(kept $P); sh activity stop-app $P; await 60 said "reserve: a sandbox for $P\$" $BEFORE; K3=$(kept $P)
sh activity force-stop $P; await 60 said "zygote of uid $U ended: no longer kept ahead"; S1=$?; box $P > /dev/null; S2=$?
start again $P/.Main; sh activity stop-app $P; await 60 said "reserve: a sandbox for $P\$" $K3; S3=$?
E1=$(grep -c 'ended: no longer kept ahead' $O/broker.log)
timeout 60 $T/own/bin/ahl sandbox am config put io.github.jimbambuli.ahl.settings reserve off > $O/off.txt 2>&1
await 30 said 'ended: no longer kept ahead' $E1; S4=$?; K4=$(grep -c 'reserve: a sandbox for' $O/broker.log); start off $P/.Main; sh activity stop-app $P; sleep 25
K5=$(grep -c 'reserve: a sandbox for' $O/broker.log)
world_stop
chk "after its use ended the app used most has a sandbox ahead, which stays" "[ -n '$BOX' ] && [ '$BOX' = '$BOX2' ]"
chk "nothing is in it but its zygote, the process that waits for a start of the native one, and what the sandbox is made of ($(tr -s ' \n' ' ' < $O/kept.txt))" \
  "grep -q ' 1 zygote64\$' $O/kept.txt && grep -q ' 1 zygote_next-ini\$' $O/kept.txt && ! grep -qvE ' (zygote64|zygote_next-ini|bwrap|virgl_test_server)\$' $O/kept.txt"
chk "ActivityManagerService knows no process of it" "[ '$KNOWN' = 0 ]"
chk "the app's start takes it: no other zygote, forked in ${FORK:-?}" "grep -q '^Status: ok' $O/start-taken.txt && [ '$Z1' = '$Z2' ]"
chk "the next app's while that one runs, with the network its uid has by the other app of it" "[ -n '$K1' ] && [ '$NET1' = net ]"
chk "that app removed: the sandbox with the network is discarded unused at the start" "grep -q 'zygote of uid $UQ ended: its app has other rights' $O/broker.log && [ -n '$K2' ] && [ '$K1' != '$K2' ]"
chk "... the app starts in one without the network" "grep -q '^Status: ok' $O/start-rights.txt && [ '$NET2' = none ]"
chk "an update: the one with the code before is discarded unused at the start" "grep -q 'zygote of uid $U ended: its app has other code' $O/broker.log && grep -q '^Status: ok' $O/start-code.txt && [ '$Z4' = $((Z3 + 1)) ]"
chk "the app stopped by the user: its sandbox ends, none is made for it" "[ '$S1' = 0 ] && [ '$S2' = 1 ]"
chk "... again after its next use" "[ '$S3' = 0 ]"
chk "switched off: it ends, and none is made any more" "[ '$S4' = 0 ] && [ '$K4' = '$K5' ]"
world_end
