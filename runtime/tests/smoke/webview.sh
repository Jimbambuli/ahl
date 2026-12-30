#!/bin/bash
# Smoke test "webview": a WebView in an app on the device-ART path, broker started as ahl starts it.
# Provider is Chromium's WebView (components/webview.sh) scanned by unchanged PMS; the app loads a local asset page (title, drawn background); the renderer is an isolated process forked by the app's zygote under Landlock; the WebView zygote's socket survives a GC of the system process.
# usage: webview.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done   # of an earlier run in this OUTDIR: the sandbox would end at once
H=$(mktemp -d /tmp/ahl-webview.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H)   # /dev/dri (the render servers), /sys: as ahl (world_sandbox)
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
devtools() { awk '$4 == "00010000" && $8 ~ /^@webview_devtools_remote_/ {print $7, $8}' ${1:-/proc/net/unix}; }   # [LIST of another network namespace]
devtools > $O/devtools-before.txt
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
sh package list packages -f com.android.webview > $O/provider.txt 2>&1
sh package dump com.android.webview 2>&1 | grep -a -m3 'codePath=\|legacyNativeLibraryDir=\|primaryCpuAbi=' >> $O/provider.txt 2>&1
timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys webviewupdate > $O/update.txt 2>&1
sh package install -S $(stat -c %s $B/web.apk) < $B/web.apk > $O/install.txt 2>&1
sh activity start-activity -W -n io.github.jimbambuli.ahl.web/.Main --ez debug true > $O/start.txt 2>&1
# the app's lines: System.err of a device-ART app goes to logd
for i in $(seq 600); do grep -rqs 'WEB pixels' $H/log $O/logcat.txt && break; sleep 0.1; done
grep -rhos 'WEB .*' $H/log $O/logcat.txt > $O/web.txt
# the WebView library's relro file: mapped by the app and its renderer; their PSS and private dirty pages of AhlWebView.apk's mappings
desc() { local c; echo $1; for c in $(pgrep -P $1); do desc $c; done; }   # (an app's sandbox is a session of its own)
for p in $(desc $BW); do n=$(tr '\0' ' ' 2> /dev/null < /proc/$p/cmdline | cut -d' ' -f1)
  case $n in io.github.jimbambuli.ahl.web|io.github.jimbambuli.ahl.web:com.android.webview:sandboxed_process*) ;; *) continue;; esac   # (an external service's process: the caller's name first)
  echo "${n%%:org*} relro $(grep -c shared_relro /proc/$p/maps) pss_kb $(awk '/^Pss:/ {print $2}' /proc/$p/smaps_rollup) apk_private_dirty_kb $(awk '/^[0-9a-f]+-/ {f = /AhlWebView\.apk/} f && /^Private_Dirty:/ {s += $2} END {print s + 0}' /proc/$p/smaps)"
done > $O/relro.txt 2>&1
# what the kernel holds the app and its renderer to, from outside the world
for p in $(desc $BW); do n=$(tr '\0' ' ' 2> /dev/null < /proc/$p/cmdline | cut -d' ' -f1)
  case $n in io.github.jimbambuli.ahl.web) n=app;; io.github.jimbambuli.ahl.web:com.android.webview:sandboxed_process*) n=renderer;; *) continue;; esac
  echo "$n $(awk '/^(Seccomp|Seccomp_filters|NoNewPrivs|CapEff):/ {printf "%s %s ", $1, $2} /^NSpid:/ {printf "pids %d ", NF - 1}' /proc/$p/status)owner $(stat -c %u /proc/$p/environ)"
done > $O/confined.txt 2>&1
# the renderer's zygote and whether either has a Java runtime
for p in $(desc $BW); do n=$(tr '\0' ' ' 2> /dev/null < /proc/$p/cmdline | cut -d' ' -f1)
  case $n in io.github.jimbambuli.ahl.web:com.android.webview:sandboxed_process*) n=renderer;; native_webview_zygote*) n=zygote;; *) continue;; esac
  echo "$n java $(grep -c 'libart\.so' /proc/$p/maps) webview $(grep -ci 'webview\.apk' /proc/$p/maps) $(awk '/^(Seccomp|NoNewPrivs|CapEff):/ {printf "%s %s ", $1, $2}' /proc/$p/status)"
done > $O/native.txt 2>&1
# the WebView zygote's socket: the world's socket directory and the network namespace's abstract sockets
ls $H/run/device/socket/zygote_child > $O/zygote-child.txt 2>&1; grep -o '@com.android.internal.os.WebViewZygoteInit/[^ ]*' /proc/net/unix > $O/abstract.txt
# the developer tools of the app's WebView, whose abstract socket every process of the network namespace can connect to: asked from outside the world
APP=$(for p in $(desc $BW); do [ "$(tr '\0' ' ' 2> /dev/null < /proc/$p/cmdline | cut -d' ' -f1)" != io.github.jimbambuli.ahl.web ] || echo $p; done | head -1)
devtools /proc/${APP:-self}/net/unix | grep -vxFf $O/devtools-before.txt | awk '{print $2}' > $O/devtools.txt   # (the app's network namespace, its own or this one)
python3 -I - $(cat $O/devtools.txt) > $O/devtools-answer.txt 2>&1 <<'PY'
import socket, sys
for n in sys.argv[1:]:
    s = socket.socket(socket.AF_UNIX); s.settimeout(5); a = b""
    try: s.connect("\0" + n[1:]); s.sendall(b"GET /json/version HTTP/1.1\r\nHost: localhost\r\n\r\n"); a = s.recv(4096)
    except OSError as e: a = str(e).encode() if not isinstance(e, ConnectionError) else b""
    print("answered" if a else "refused", n, a[:80])
PY
# not drawn: the broker's threads (ART's dump on SIGQUIT goes to the log)
grep -q 'WEB pixels' $O/web.txt || { pkill -QUIT -s $BW -f 'ahl.D broker'; sleep 3; }
# the WebView zygote's socket after a GC of the system process (SIGUSR1): it still takes connections one after another (a collected LocalSocket once closed the listening socket)
Z=$(head -1 $O/zygote-child.txt); pkill -USR1 -s $BW -f 'ahl.D broker'; sleep 3
zc() { python3 -I -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); s.settimeout(3); s.connect(sys.argv[1]); s.close(); print("ok")' $H/run/device/socket/zygote_child/$Z 2>&1 | tail -1; }
ZC1=$(zc); sleep 0.5; ZC2=$(zc); sleep 0.5; ZC3=$(zc)
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART after the list's steps" "grep -q 'system services: [0-9]* steps after' $O/broker.log && ! grep -q 'system services: step [a-z_]* FAILED' $O/broker.log"
chk "the provider is the WebView of /product, prepared by WebViewUpdateService" "grep -qx 'package:/product/app/AhlWebView/AhlWebView.apk=com.android.webview' $O/provider.txt && grep -q 'Current WebView package (name, version): (com.android.webview, ' $O/update.txt && grep -qE 'Number of relros finished: [1-9]' $O/update.txt && ! grep -q 'error preparing webview provider' $O/logcat.txt"
chk "the shell installs the app through PackageManagerService" "grep -q '^Success' $O/install.txt"
chk "the app's WebView uses the provider" "grep -q 'WEB new WebView .* provider com.android.webview' $O/web.txt"
chk "the local page loads (onPageFinished, its title)" "grep -q 'WEB page_finished file:///android_asset/test.html title=WebView test page' $O/web.txt"
chk "the page is drawn (its background colour)" "grep -q 'WEB pixels .* background #e0f2f1' $O/web.txt"
chk "the renderer is an isolated process of the app, forked by its zygote (AOSP's) for the WebView zygote, under Landlock" "grep -q 'system zygote: io.github.jimbambuli.ahl.web:com.android.webview:sandboxed_process[0-9]*:[^ ]* isolated uid 99[0-9]* of io.github.jimbambuli.ahl.web (code com.android.webview) seq [0-9]* forked by AOSP.s zygote' $O/broker.log && grep -q 'ahl-appzygote: pid [0-9]*: isolated uid 99[0-9]*: its own broker socket, full: seccomp, landlock [0-9]*' $O/logcat.txt"
chk "the renderer and its zygote, the app sandbox' own, have no Java runtime but the WebView's library: $(tr '\n' ';' < $O/native.txt)" "[ \$(grep -cE '^(renderer|zygote) java 0 webview [1-9]' $O/native.txt) = 2 ]"
chk "... that zygote is confined as an isolated process: Landlock and seccomp, no_new_privs, no capability" "grep -q 'app zygote of uid 1053: confined as its isolated processes, full: seccomp, landlock [0-9]' $O/logcat.txt && grep -q '^zygote .* CapEff: 0* NoNewPrivs: 1 Seccomp: 2 ' $O/native.txt"
chk "the kernel holds the renderer to more than its app: a further seccomp filter, no_new_privs, no capability, a pid namespace below the world's, not dumpable: $(tr '\n' ';' < $O/confined.txt)" \
  "awk '{for (i = 2; i < NF; i++) v[\$1, \$i] = \$(i + 1)} END {exit !(v[\"app\", \"Seccomp_filters:\"] > 0 && v[\"renderer\", \"Seccomp:\"] == 2 && v[\"renderer\", \"Seccomp_filters:\"] > v[\"app\", \"Seccomp_filters:\"] && v[\"renderer\", \"NoNewPrivs:\"] == 1 && v[\"renderer\", \"CapEff:\"] == \"0000000000000000\" && v[\"renderer\", \"pids\"] >= 3 && v[\"renderer\", \"owner\"] == $(stat -c %u /usr))}' $O/confined.txt"
chk "the WebView zygote's socket is a filesystem socket of the world (/dev/socket/zygote_child, the name ZygoteProcess gave), no abstract one" "grep -qE '^[0-9a-f-]{36}\$' $O/zygote-child.txt && grep -qE 'system zygote: child zygote /dev/socket/zygote_child/[0-9a-f-]{36} served here' $O/broker.log && [ ! -s $O/abstract.txt ]"
chk "the developer tools of a WebView with debugging on: no process outside the world gets an answer ($(cut -c1-60 $O/devtools-answer.txt | tr '\n' ' '))" "grep -q '^refused @webview_devtools_remote_' $O/devtools-answer.txt && ! grep -q '^answered' $O/devtools-answer.txt"
chk "... after a garbage collection of the system process it takes connections, three in a row ($ZC1, $ZC2, $ZC3)" "grep -qE '^[0-9a-f-]{36}\$' <<< '$Z' && [ '$ZC1' = ok ] && [ '$ZC2' = ok ] && [ '$ZC3' = ok ]"
chk "the system's WebViewLoader made the relro file once (/data/misc/shared_relro), the app and its renderer map it: $(tr '\n' ';' < $O/relro.txt)" \
  "[ \$(grep -c 'system zygote: WebViewLoader-x86_64 uid 1037 .* forked by AOSP.s zygote' $O/broker.log) = 1 ] && [ -s $H/shared_relro/libwebviewchromium64.relro ] && ! grep -q 'Failed to open relro file' $O/logcat.txt && [ \$(grep -c ' relro [1-9]' $O/relro.txt) = 2 ]"
chk "the provider's service that fetches the list of field trials is off: the WebView asks for it, nothing starts" "grep -q 'Unable to start service .*VariationsSeedServer .*not found' $O/logcat.txt && ! grep -q 'system zygote: com.android.webview:webview_service' $O/broker.log"
chk "the broker did not end on the way (no tombstone)" "! grep -q ' F DEBUG ' $O/logcat.txt"
chk "no linker refusal" "! grep -q 'not accessible for the namespace' $O/broker.log $H/log/*.log"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt; exit $ok
