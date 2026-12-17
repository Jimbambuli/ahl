#!/bin/bash
# Smoke test "zygend": an app's zygote and sandbox live as long as the app's processes (AHL 8.3 §6.4, F2.3; ahl.SystemZygote
# AppZygote.idle), on the world with a desktop session of its own (world.sh):
#  - hello started, force-stopped (ActivityManagerService ends its process) and started again within the grace period: the
#    same zygote forks it; stopped again: its zygote ends after the grace period, and its sandbox with it; the next start
#    starts a new one;
#  - the WebView app: its renderer, an isolated process forked for the WebView zygote, keeps the zygote as long as it lives;
#    with the app stopped its zygote ends as well;
#  - a background start (a broadcast to prov's manifest receiver, as BOOT_COMPLETED): its process starts the zygote anew, the
#    receiver runs each time;
#  - a provider of another app (prov's, which hello uses at its start): hello started again gets it, ActivityManagerService
#    finds its process alive (ContentProviderHelper: the process' uid is the one it was started for, frameworks-base-0022);
#  - idmap2d as on a device: it starts without failing (its /data/resource-cache, as init.rc makes it), OverlayManagerService's
#    IdmapDaemon stops it 10 s after its last use (ctl.stop, init.svc.idmap2d stopped) and starts it again when an overlay needs
#    it (the install of an overlay of hello), which then has its idmap;
#  - init's control messages only from a sender AOSP's policy lets send them: from a process without a context, or in
#    untrusted_app's or shell's domain, ctl.start does not start idmap2d; in system_server's, ctl.stop is taken (a process
#    beside the broker in the world's sandbox, the only one that reaches the property service: its starter gives it the
#    context, AHL_SELINUX_CONTEXT).
# usage: zygend.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; PW=io.github.jimbambuli.ahl.web; PV=io.github.jimbambuli.ahl.prov
# beside the broker: ctl.start idmap2d from processes of three contexts (propset.py), once the test asks (ctl-go); then
# ctl.stop of the stopped idmap2d in system_server's domain, which may (system_server.te: ctl_default_prop)
cat > $O/ctlin.sh <<EOI
for i in \$(seq 4000); do [ -e $O/ctl-go ] && break; sleep 0.1; done
for c in none u:r:untrusted_app:s0:c512,c768 u:r:shell:s0; do e=(); [ \$c = none ] || e=(AHL_SELINUX_CONTEXT=\$c)
  echo "\$c: result \$(env -i "\${e[@]}" /usr/bin/python3 -I /app/ahl/broker/propset.py ctl.start idmap2d)"; done > $O/ctl.txt 2>&1
echo "system_server stop: result \$(env -i AHL_SELINUX_CONTEXT=u:r:system_server:s0 /usr/bin/python3 -I /app/ahl/broker/propset.py ctl.stop idmap2d)" >> $O/ctl.txt 2>&1
touch $O/ctl-done
EOI
WORLD_MAX_S=400 world_start --setenv AHL_WORLD_IN "bash $O/ctlin.sh"
install_apks $B/hello.apk $B/web.apk $B/prov.apk
U=$(uidof $P); UW=$(uidof $PW); UV=$(uidof $PV)
zyg() { grep -c "system zygote: AOSP's zygote of $1 uid" $O/broker.log; }        # PACKAGE: its zygotes started
ended() { grep -c "system zygote: AOSP's zygote of uid $1 ended: no process of its app left" $O/broker.log; }   # UID
waitend() { for i in $(seq 300); do [ $(ended $1) -ge $2 ] && return 0; sleep 0.1; done; return 1; }   # UID N: within 30 s
sbx() { pgrep -f -- "--bind $AHL_APPS/$1/root /data " > /dev/null; }   # PACKAGE: its sandbox (bwrap, box.sh appzygote) of this world is there
start main1 $P/.Main; sh activity force-stop $P; sleep 2; start main2 $P/.Main; Z2=$(zyg $P)
sh activity force-stop $P; waitend $U 1; E1=$(ended $U); sleep 1; sbx $P; S1=$?
start main3 $P/.Main; Z3=$(zyg $P); sbx $P; S3=$?
start web $PW/.Main; waitfor 'WEB TARGET link' 60; sleep 2; RW=$(grep -c "isolated uid 99[0-9]* of $PW" $O/broker.log)
sh activity force-stop $PW; waitend $UW 1; EW=$(ended $UW)
sh activity broadcast -n $PV/io.github.jimbambuli.ahl.hello.Rcv -a $PV.WAKE > $O/bc1.txt 2>&1; waitfor "RCV $PV got $PV.WAKE" 30
EV=$(ended $UV); sh activity force-stop $PV; waitend $UV $((EV + 1)); ZV0=$(zyg $PV)
sh activity broadcast -n $PV/io.github.jimbambuli.ahl.hello.Rcv -a $PV.WAKE > $O/bc2.txt 2>&1; waitfor "RCV $PV got $PV.WAKE" 30 2
ZV=$(zyg $PV); RV=$(applog $PV | grep -c "RCV $PV got $PV.WAKE")
for i in $(seq 300); do grep -q 'hals: idmap2d stopped' $O/broker.log && break; sleep 0.1; done
touch $O/ctl-go; for i in $(seq 100); do [ -e $O/ctl-done ] && break; sleep 0.1; done; sleep 1
CS=$(sed -n '/hals: idmap2d stopped/,$p' $O/broker.log | grep -c 'hals: started idmap2d')   # 0: none of them started it
install_apks $B/hellooverlay.apk; sh overlay list $P > $O/overlays.txt 2>&1   # OverlayManagerService has idmap2d make its idmap
for i in $(seq 100); do sed -n '/hals: idmap2d stopped/,$p' $O/broker.log | grep -q 'hals: started idmap2d' && break; sleep 0.1; done
# the overlay enabled (OverlayManagerService): hello's next sandbox applies it (the idmap in /data/resource-cache, the
# overlay's APK), its resource is the overlay's
EH=$(ended $U); sh activity force-stop $P; sh overlay enable $P.overlay > $O/overlay-enable.txt 2>&1; sh overlay list $P >> $O/overlays.txt 2>&1
waitend $U $((EH + 1))   # its zygote ends after the grace period (10 s): the next one starts with the overlay
start main4 $P/.Main; waitfor 'HELLO resource overlaid=hello overlaid' 30
world_stop
chk "hello started again within the grace period: the same zygote forks it" "grep -q '^Status: ok' $O/start-main2.txt && [ '$Z2' = 1 ]"
chk "... and gets prov's provider again: no existing provider 'is crashing' (its process' uid the recorded one)" "[ \$(applog $P | grep -c 'HELLO service provider call = ping') -ge 2 ] && ! grep -q 'is crashing' $L"
chk "hello stopped: its zygote ends after the grace period (10 s), its sandbox with it" "[ '$E1' = 1 ] && [ '$S1' = 1 ] && [ '$S3' = 0 ]"
chk "... the next start starts a new zygote, which forks hello" "grep -q '^Status: ok' $O/start-main3.txt && [ '$Z3' = 2 ]"
chk "the WebView app's renderer, an isolated process of the app, forked by its zygote; the app stopped: its zygote ends" "[ '$RW' -ge 1 ] && [ '$EW' = 1 ]"
chk "a background start (a broadcast to prov's receiver) after its zygote ended: a new zygote, the receiver ran each time" "[ '$ZV' = \$(( $ZV0 + 1 )) ] && [ '$RV' -ge 2 ] && [ \$(ended $UV) -gt '$EV' ]"
chk "idmap2d started without failing (its /data/resource-cache there)" "! grep -q 'Executable: /system/bin/idmap2d' $L && ! grep -q 'idmap2d.*will not write' $L"
chk "idmap2d stopped by IdmapDaemon after its last use (ctl.stop)" "grep -q 'hals: idmap2d stopped' $O/broker.log"
chk "... started again for the idmap of an overlay installed (ctl.start), the overlay has its idmap" "grep -q '^\[.\] $P.overlay' $O/overlays.txt && sed -n '/hals: idmap2d stopped/,\$p' $O/broker.log | grep -q 'hals: started idmap2d'"
chk "the overlay enabled: hello's resource is the overlay's in its process (the idmap in /data/resource-cache and the overlay's APK in its sandbox)" "grep -q '^\[x\] $P.overlay' $O/overlays.txt && applog $P | grep -q 'HELLO resource overlaid=hello overlaid'"
chk "... before: its own" "applog $P | grep -q 'HELLO resource overlaid=hello\$'"
chk "ctl.stop from a sender in system_server's domain: taken" "grep -qx 'system_server stop: result 0' $O/ctl.txt"
chk "ctl.start from a sender without a context, in untrusted_app or shell: refused (init's policy check: PROP_ERROR_HANDLE_CONTROL_MESSAGE), idmap2d not started" "[ \$(grep -c ': result 32$' $O/ctl.txt) = 3 ] && [ '$CS' = 0 ] && [ \$(grep -c \"invalid permissions to perform 'start' on 'idmap2d'\" $WL/device.log) = 3 ]"
world_end
