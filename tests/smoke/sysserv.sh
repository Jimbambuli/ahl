#!/bin/bash
# Smoke test "sysserv": the device-ART broker's system services, started as ahl starts the broker (sandbox as part device).
# Covers AOSP services in SystemServer order, install/start of hello through unchanged PMS/AMS, fonts, privapp permission allowlist, app config provider, installd/apexservice stand-ins.
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done   # of an earlier run in this OUTDIR (build keeps its log directory): the sandbox would end at once
H=$(mktemp -d /tmp/ahl-sysserv.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # udmabuf, /dev/dri (the render servers), /sys: as ahl (world_sandbox); the starter app: its stand-in
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the world's log (logd), read in the sandbox while it runs
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
sh package install -S $(stat -c %s $B/hello.apk) < $B/hello.apk > $O/install.txt 2>&1
sh package install -S $(stat -c %s $B/mod.apk) < $B/mod.apk >> $O/install.txt 2>&1
sh package list packages > $O/packages.txt 2>&1
for s in game advanced_protection blob_store media_metrics security_state app_function app_search vibrator_manager dreams voiceinteraction virtualdevice textclassification \
  speech_recognition texttospeech people country_detector file_integrity hardware_properties healthconnect ranging; do
  timeout 60 bash $B/box.sh am cmd dumpsys $s > $O/service.txt 2>&1; grep -q "Can't find service" $O/service.txt && echo "$s missing" || echo "$s found"; done > $O/services.txt
sed -n 's/^ro.control_privapp_permissions=//p' $AHL_RUN/device/props.txt > $O/privapp.txt   # what the property service serves
sh package list packages -f io.github.jimbambuli.ahl.settings > $O/starter.txt 2>&1; sh package dump io.github.jimbambuli.ahl.settings | grep -a -m1 'privateFlags=' >> $O/starter.txt 2>&1
sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main > $O/start.txt 2>&1
for i in $(seq 300); do grep -rqs 'HELLO onResume' $H/log $O/logcat.txt && break; sleep 0.1; done
sleep 2; timeout 60 bash $B/box.sh am cmd dumpsys SurfaceFlinger > $O/sf.txt 2>&1   # its frames meanwhile
grep -rhs 'HELLO on' $H/log $O/logcat.txt > $O/hello.txt
sh activity start-activity -W -n io.github.jimbambuli.ahl.mod/.Main > $O/start-mod.txt 2>&1   # its checks 1.5 s after onCreate
for i in $(seq 300); do grep -rqs 'MOD font map' $H/log $O/logcat.txt && break; sleep 0.1; done
grep -rhs 'MOD font' $H/log $O/logcat.txt > $O/fonts.txt
grep -rhs 'MOD RO fontmap' $H/log $O/logcat.txt | sort -u > $O/rofd.txt   # the font map as RoFd finds it (AHL 8.3 §15)
[ -S ${AHL_VIEW}reader/sock ] && echo serving > $O/reader.txt   # the reader (box.sh reader) while the world runs
# the starter's settings of an app (shell config -> AhlAppConfig provider -> ahl.app_config)
timeout 120 bash $B/box.sh am cmd config put io.github.jimbambuli.ahl.hello mouse 1 > $O/config.txt 2>&1
timeout 120 bash $B/box.sh am cmd config get io.github.jimbambuli.ahl.hello >> $O/config.txt 2>&1
# the stand-ins: installd's app data, an unimplemented method, apexservice's partitions
{ readlink $H/broker/user/0/io.github.jimbambuli.ahl.mod; readlink $H/broker/user_de/0/io.github.jimbambuli.ahl.mod; } > $O/data.txt
sh package clear io.github.jimbambuli.ahl.mod > $O/clear.txt 2>&1
sh package trim-caches 9999G > $O/trim.txt 2>&1   # more than is free: PackageManager asks installd (FreeStorageHelper)
sh package uninstall io.github.jimbambuli.ahl.mod > $O/uninstall.txt 2>&1
# accessibility's mouse keys: a mouse that system_server makes (uinput), Android's alone (UinputNodes), no device of the machine
made() { for i in $(seq 50); do timeout 60 bash $B/box.sh am cmd dumpsys input > $O/input.txt 2>&1; [ "$(grep -c '^  Device .*: Mouse Keys Virtual Mouse' $O/input.txt)" = $1 ] && break; sleep 0.2; done; echo "$1 $(grep -c '^  Device .*: Mouse Keys Virtual Mouse' $O/input.txt)"; }
sh settings put secure accessibility_mouse_keys_enabled 1 > $O/mousekeys-set.txt 2>&1; made 1 > $O/mousekeys.txt; cp $O/input.txt $O/input-made.txt
grep -c 'Mouse Keys Virtual Mouse' /proc/bus/input/devices >> $O/mousekeys.txt
sh settings put secure accessibility_mouse_keys_enabled 0 >> $O/mousekeys-set.txt 2>&1; made 0 >> $O/mousekeys.txt
timeout 20 bash $B/box.sh am cmd cmd network_stack apf wlan0 pause > $O/apf.txt 2>&1; echo "rc $?" >> $O/apf.txt
ls -d $H/broker/user/0/io.github.jimbambuli.ahl.mod $H/broker/user_de/0/io.github.jimbambuli.ahl.mod $H/apps/io.github.jimbambuli.ahl.mod/ce $H/apps/io.github.jimbambuli.ahl.mod/de >> $O/uninstall.txt 2>/dev/null
sed -n 's/.*system services: step \([a-z_]*\) \(ok\|FAILED\) \([0-9]*\) ms.*/\1 \2 \3/p' $O/broker.log > $O/steps.txt
grep -v '^#' $B/system-services.txt | awk '$1 == "step" {print $2}' > $O/list.txt
# a failed step or install: the broker's threads (ART's dump on SIGQUIT goes to the log), for the cause
{ grep -q ' FAILED ' $O/steps.txt || [ "$(grep -c '^Success' $O/install.txt)" != 2 ]; } && pkill -QUIT -s $BW -f 'ahl.D broker' && sleep 3
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART after the list's steps" "grep -q 'broker: serving /' $O/broker.log && grep -q 'system services: [0-9]* steps after' $O/broker.log"
chk "every step of the list ran, in its order" "[ \"\$(cut -d' ' -f1 $O/steps.txt)\" = \"\$(cat $O/list.txt)\" ]"
chk "no step failed" "! grep -q ' FAILED ' $O/steps.txt"
chk "the services of apps' managers are registered" "[ \$(grep -c ' found' $O/services.txt) = 20 ]"
chk "mouse keys: system_server's virtual mouse comes and goes, the machine has none of it" "[ \"\$(tr '\n' ' ' < $O/mousekeys.txt)\" = '1 1 0 0 0 ' ]"
chk "cmd network_stack ends with an error (there is no IpClient)" "grep -q 'no IpClient here' $O/apf.txt && grep -qx 'rc 255' $O/apf.txt"
chk "the shell installs the apps through PackageManagerService" "[ \$(grep -c '^Success' $O/install.txt) = 2 ] && grep -qx 'package:io.github.jimbambuli.ahl.hello' $O/packages.txt && grep -qx 'package:io.github.jimbambuli.ahl.mod' $O/packages.txt"
chk "the starter app is a privileged app of /product" "grep -qx 'package:/product/priv-app/AhlSettings/AhlSettings.apk=io.github.jimbambuli.ahl.settings' $O/starter.txt && grep -q 'PRIVILEGED' $O/starter.txt"
chk "the privileged permission allowlist is enforced; no privileged permission of a system package outside it" "grep -qx enforce $O/privapp.txt && ! grep -aq 'not in privileged permission allowlist' $O/logcat.txt"
chk "ActivityManagerService starts its process through AHL's zygote socket, AOSP's zygote forks it" "grep -q 'system zygote: io.github.jimbambuli.ahl.hello uid [0-9]* seq [0-9]* forked by AOSP.s zygote' $O/broker.log"
chk "the activity reaches onResume" "grep -q 'HELLO onResume' $O/hello.txt"
chk "fonts: the app opens few fonts, all there through the fallback (FontManagerService's map)" "grep -q 'MOD fonts few glyphs true true true true true serif true mono true cjk true' $O/fonts.txt"
chk "... the system font map is nobody's to write" "grep -q 'MOD font map refused' $O/fonts.txt"
chk "the reader serves the broker (box.sh reader, AHL 8.3 §15)" "grep -qx serving $O/reader.txt"
chk "... the broker's read-only shared memory stays so in the app (RoFd): sealed for writing; written, truncated, opened again and written: refused" \
  "grep -q 'MOD RO fontmap property .* OK\$' $O/rofd.txt && grep -q 'MOD RO fontmap write =e' $O/rofd.txt && grep -q 'MOD RO fontmap ftruncate =e' $O/rofd.txt && grep -q 'MOD RO fontmap reopen-rdwr =e' $O/rofd.txt && grep -q 'MOD RO fontmap reopen-append =e' $O/rofd.txt"
chk "the app's window has a buffer in SurfaceFlinger" "grep -A1 -E 'Layer \\[[0-9]+\\] .*io.github.jimbambuli.ahl.hello/io.github.jimbambuli.ahl.hello.Main#' $O/sf.txt | grep -qE '^ *visible reason=.*buffer=[0-9]+ frame=[1-9]'"
chk "an app's settings through the system process' provider (AhlAppConfig, ahl.app_config)" "grep -qx 'mouse=1' $O/config.txt && grep -qx 'label=.*' $O/config.txt"
chk "installd: an app's data where its sandbox sees it, linked at the services' path" "[ \"\$(cat $O/data.txt)\" = \"$H/apps/io.github.jimbambuli.ahl.mod/ce
$H/apps/io.github.jimbambuli.ahl.mod/de\" ]"
chk "... and gone with the app" "grep -q '^Success' $O/uninstall.txt && ! grep -q '^/' $O/uninstall.txt"
chk "installd: pm clear empties it" "grep -qx Success $O/clear.txt && grep -q 'stand-in: installd clearAppData io.github.jimbambuli.ahl.mod user 0 flags' $O/broker.log"
chk "a stand-in's method not implemented fails (installd freeCache)" "grep -q 'stand-in: installd freeCache from uid [0-9]*: unsupported' $O/broker.log"
chk "installd: the cache quotas StorageStatsService sets are taken as installd notes them (setAppQuota), CacheQuotaStrategy has no failure" \
  "grep -q 'stand-in: installd setAppQuota from uid [0-9]*\$' $O/broker.log && ! grep -aq 'Failed to set cache quota\|setAppQuota is not implemented' $O/logcat.txt"
chk "apexservice: a vendor APEX in the vendor partition" "grep -q 'apexservice with [0-9]* active packages.*, com.android.hardware.audio VENDOR' $O/broker.log"
chk "DeviceLockService runs (FEATURE_DEVICE_LOCK of its APEX): its controller app does not crash" "grep -q 'system services: step devicelock ok' $O/broker.log && ! grep -qs 'FATAL EXCEPTION' $H/log/com.android.devicelockcontroller.log"
# init's domains: the device's vendor HALs in those of AOSP's default implementations, as goldfish labels them; no bionic service without one
chk "the device's HALs in their SELinux domains (composer, allocator, KeyMint: their labels in vendor_file_contexts)" "grep -q 'hals: started vendor.hwcomposer-3 .* in u:r:hal_graphics_composer_default:s0' $O/broker.log && grep -q 'hals: started vendor.graphics.allocator .* in u:r:hal_graphics_allocator_default:s0' $O/broker.log && grep -q 'hals: started vendor.keymint-default .* in u:r:hal_keymint_default:s0' $O/broker.log"
# AHL's ahl_resolv (DnsResolver's host, product system_ext): in netd's domain, as on a device (its log holds warnings alone on a user build: asked by dumpsys)
timeout 30 bash $B/box.sh am cmd dumpsys dnsresolver > $O/dnsresolver.txt 2>&1
chk "ahl_resolv (system_ext) in netd's domain, DnsResolver up in it" "grep -q 'hals: started dnsresolver (/system_ext/bin/ahl_resolv .* in u:r:netd:s0' $O/broker.log && grep -q '^NetId: ' $O/dnsresolver.txt"
chk "no service of /system, /system_ext, /vendor or an APEX without a domain (the audio HAL is a glibc program)" "! grep 'hals: started .*, no domain' $O/broker.log | grep -v ' (/host/bin/ahl_audio_hal)'"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
# the night mode on a schedule: its alarm asks DreamManagerService; AOSP applies it when the screen goes off
{ sh uimode night no; sh uimode night custom_schedule; echo "rc $?"; sh uimode time end $(date -d '+3 hours' +%H:%M:%S); echo "rc $?"; sh uimode time start $(date -d '+10 sec' +%H:%M:%S); echo "rc $?"; sleep 12
  sh input keyevent KEYCODE_SLEEP; for i in $(seq 20); do timeout 60 bash $B/box.sh am cmd dumpsys uimode > $O/uimode.txt 2>&1; grep -q 'mCurUiMode=0x21' $O/uimode.txt && break; sleep 0.5; done
  sh input keyevent KEYCODE_WAKEUP; sh uimode night no; } > $O/night.txt 2>&1
chk "the night mode follows its schedule (cmd uimode night custom_schedule)" "[ \$(grep -c '^rc 0' $O/night.txt) = 3 ] && grep -q 'mComputedNightMode=true' $O/uimode.txt && grep -q 'mCurUiMode=0x21' $O/uimode.txt"
# many clients of the shell at once (10 connections each session: more than the socket's queue of 50): every one is answered; three rounds of 24, each asking BatteryService with a health HAL update first (a HAL thread each)
HN=$(grep -c 'broker: health: battery present=' $O/broker.log)
for r in 1 2 3; do ps=; for k in $(seq 24); do ( sh battery get -f level > $O/many-$r-$k.txt 2>&1; echo "rc $?" >> $O/many-$r-$k.txt ) & ps="$ps $!"; done; wait $ps; done
{ echo "clients $(cat $O/many-*-*.txt | grep '^rc ' | sort | uniq -c | tr '\n' ' ')"; echo "levels $(grep -hxE '[0-9]+' $O/many-*-*.txt | wc -l)"
  echo "health updates $(( $(grep -c 'broker: health: battery present=' $O/broker.log) - HN ))"; } > $O/many.txt
grep -h -v '^rc \|^[0-9]*$\|^D connected' $O/many-*-*.txt | sort | uniq -c | sort -rn | head -5 >> $O/many.txt; rm -f $O/many-*-*.txt
cp /proc/$(pgrep -s $BW -f 'ahl\.D broker' | tail -1)/maps $O/broker-maps.txt; ls ${AHL_VIEW}props-system_server > $O/broker-props.txt
chk "the broker sees the properties of AOSP's system_server: no vendor patch level" \
  "grep -qxF 'u:object_r:build_prop:s0' $O/broker-props.txt && ! grep -q 'vendor_security_patch_level_prop' $O/broker-props.txt && ! grep -q 'vendor_security_patch_level_prop' $O/broker-maps.txt"
chk "... and runs on this start's relocated boot image" "grep -q 'boot image: relocated' $O/broker.log && grep -q '${AHL_VIEW}boot/.*boot\.art' $O/broker-maps.txt"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
chk "72 clients of the shell, 24 at once: every one gets its session and its answer" "grep -qE '^clients +72 rc 0 *\$' $O/many.txt && grep -qx 'levels 72' $O/many.txt"
chk "... each with an update of the health HAL: every update is read and told, the broker serves on (no broadcast of its callbacks begun inside another)" \
  "! grep -q 'beginBroadcast() called while already in a broadcast' $O/broker.log && grep -qE '^health updates (7[2-9]|[89][0-9]|[1-9][0-9][0-9])\$' $O/many.txt"
grep -o 'stand-in: [^ ]* [^ ]*' $O/broker.log | sort -u > $O/standins.txt
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt; exit $ok
