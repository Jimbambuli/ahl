#!/bin/bash
# Smoke test "broker": two apps (hello headless, prov) between each other through the unchanged system services of the device world (world.sh, no desktop).
# Covers permission checks and signatures (no signature spoofing), prov's providers (uid, private refused), broadcasts, started and bound service, per-app pid namespace, settings as an app reads them.
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.hello; PV=io.github.jimbambuli.ahl.prov
world_start
install_apks $B/hello.apk $B/prov.apk
U=$(uidof $P); UV=$(uidof $PV)
{ sh package grant $P android.permission.CAMERA; sh package grant $P android.permission.FAKE_PACKAGE_SIGNATURE; } > $O/grant.txt 2>&1   # the user's decisions
start main $P/.Main --ez io.github.jimbambuli.ahl.headless true
# what the checks look at arrives after the app's own steps (bound service, broadcasts): at most 30 s
for i in $(seq 300); do applog $P | grep -q 'HELLO service connected' && applog $P | grep -q 'PING x=pending' && applog $P | grep -q 'ordered result from' && break; sleep 0.1; done
for i in $(seq 20); do dumpsys activity providers $PV > $O/providers.txt 2>&1; grep -qE "proc=ProcessRecord\{.*:$PV/" $O/providers.txt && break; sleep 0.3; done
for i in $(seq 100); do dumpsys activity services $PV > $O/services.txt 2>&1; grep -q 'ServiceRecord.*Svc' $O/services.txt || break; sleep 0.3; done
world_stop
{ applog $P; grep -a 'HELLO ' $L; } > $O/app.log
chk "the apps are installed through PackageManagerService, hello started through ActivityManagerService (am start -W)" "[ \$(grep -c '^Success' $O/install.txt) = 2 ] && [ -n '$U' ] && [ -n '$UV' ] && grep -q '^Status: ok' $O/start-main.txt && grep -q 'HELLO onResume' $O/app.log"
chk "permission checks as the user decided: CAMERA granted, RECORD_AUDIO not" "grep -q 'checkSelfPermission(android.permission.CAMERA) = GRANTED' $O/app.log && grep -q 'checkSelfPermission(android.permission.RECORD_AUDIO) = DENIED' $O/app.log"
chk "a provider of prov: published by prov's process" "grep -qE 'ContentProviderRecord\\{.* $PV/$P.Prov' $O/providers.txt && grep -qE 'proc=ProcessRecord\\{.*:$PV/' $O/providers.txt"
chk "... getType, query with the caller's uid, call" "grep -q 'service provider getType = vnd.android.cursor.item/vnd.ahl.answer' $O/app.log && grep -q 'service provider query = answer=42 caller $U' $O/app.log && grep -q 'service provider call = ping/x from uid $U ' $O/app.log"
chk "... a private provider refused" "grep -q 'provider private: SecurityException' $O/app.log"
chk "each app's pid namespace: only its app's processes visible" "grep -qE 'own pid [0-9]+ uid $U processes visible [1-9]\$' $O/app.log"
chk "broadcasts: registered, through a PendingIntent, ordered to prov's manifest receiver with its result" "grep -q 'broadcast registered got $P.PING x=direct' $O/app.log && grep -q 'broadcast registered got $P.PING x=pending' $O/app.log && grep -q 'ordered result from $PV' $O/app.log"
chk "a started and bound service of prov answers with the caller's uid" "grep -qE 'service connected $P.Svc answers uid $U ' $O/app.log"
chk "... and is stopped after" "[ -s $O/services.txt ] && ! grep -q 'ServiceRecord.*Svc' $O/services.txt"
chk "settings as an app reads them; writing system settings refused" "grep -qE 'settings screen_off_timeout=2147483647 window_animation_scale=1.0 android_id=set \\([0-9a-f]{16}\\) system write SecurityException' $O/app.log"
chk "signatures as apps see them; no signature spoofing (FAKE_PACKAGE_SIGNATURE not granted)" "grep -q 'signature $P signatures a40da80a59d170ca signingInfo a40da80a59d170ca' $O/app.log && grep -q 'checkSelfPermission(android.permission.FAKE_PACKAGE_SIGNATURE) = DENIED' $O/app.log"
world_end
