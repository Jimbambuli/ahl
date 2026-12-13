#!/bin/bash
# Smoke test "download": DownloadManager as on a device (AHL 8.3 §4; pendenz 3ac). AOSP's DownloadProvider (base_system.mk)
# is a package of the system's partitions (priv-app, shared uid android.media, privapp-permissions-platform.xml), in the
# sandbox of the system's packages with the network and the whole shared storage, as its view of the volume is on a device.
#  - NetworkManager is the fake one on a private bus (nmfake.py host): one validated network, so JobScheduler runs the
#    provider's download job (its network constraint);
#  - the app io.github.jimbambuli.ahl.systest (step download) enqueues a file of a local HTTP server (127.0.0.1, the
#    machine's loopback, which an app with INTERNET reaches: AHL 8.3 §9) into Download/; the provider fetches it, the app
#    gets ACTION_DOWNLOAD_COMPLETE, the row reports success, the app reads the file through the provider;
#  - the file is in the world's shared storage (storage/0/Download).
# usage: download.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.systest; PD=com.android.providers.downloads
mkdir -p $O/www; W="AHL download $$-$RANDOM"; echo "$W" > $O/www/file.txt
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory $O/www > $O/http.log 2>&1 & HS=$!
for i in $(seq 50); do PORT=$(sed -n 's/.* port \([0-9]*\).*/\1/p' $O/http.log | head -1); [ -n "$PORT" ] && break; sleep 0.1; done
NMC=$(mktemp -u /tmp/ahl-nm.XXXXXX)   # short: its bus socket's path
python3 -I $(dirname $(readlink -f $0))/nmfake.py $NMC host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
WORLD_MAX_S=240 world_start
sh package list packages -f $PD > $O/packages.txt 2>&1
install_apks $B/systest.apk
start dl $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/file.txt
waitfor "SYS download content|SYS download FAILED|SYS download row" 120
F=$(cat $AHL_STORE/0/Download/ahl-download.txt 2>/dev/null)
world_stop
kill $HS $NM 2>/dev/null; wait $HS $NM 2>/dev/null; rm -f $NMC $NMC.bus
applog $P > $O/app.log
chk "DownloadProvider is a package of the system's partitions (priv-app)" "grep -q '^package:/system/priv-app/DownloadProvider/DownloadProvider.apk=$PD$' $O/packages.txt"
chk "the app's download: the provider reports it successful (status 8), the app got ACTION_DOWNLOAD_COMPLETE" "grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt broadcast true' $O/app.log && grep -q 'SYS download complete id ' $O/app.log"
chk "... the app reads the file through the provider: the server's content" "grep -q 'SYS download content $W$' $O/app.log"
chk "... it is in the world's shared storage, Download/" "[ '$F' = '$W' ]"
chk "... fetched from the local server" "grep -q 'GET /file.txt HTTP/1.1\" 200' $O/http.log"
world_end
