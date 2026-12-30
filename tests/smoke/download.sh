#!/bin/bash
# Smoke test "download": DownloadManager as on a device: AOSP's DownloadProvider runs in the system packages' sandbox with the network and the whole shared storage, on a fake NetworkManager (nmfake.py) with one validated network so JobScheduler runs its job.
# systest enqueues a file from a local HTTP server into Download/ and gets ACTION_DOWNLOAD_COMPLETE; at a second start a download answered after 5 s runs while BOOT_COMPLETED is delivered and must run as one job (two jobs let the late one overwrite the success, the app read status 4).
# usage: download.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.systest; PD=com.android.providers.downloads
mkdir -p $O/www; W="AHL download $$-$RANDOM"; echo "$W" > $O/www/file.txt
python3 -I -u -c 'import http.server, sys, time
class H(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/slow.txt": time.sleep(5); self.path = "/file.txt"   # an answer after 5 s
        super().do_GET()
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), lambda *a: H(*a, directory=sys.argv[1]))
print("Serving HTTP on 127.0.0.1 port %d" % s.server_address[1], flush=True); s.serve_forever()' $O/www > $O/http.log 2>&1 & HS=$!
for i in $(seq 50); do PORT=$(sed -n 's/.* port \([0-9]*\).*/\1/p' $O/http.log | head -1); [ -n "$PORT" ] && break; sleep 0.1; done
NMC=$(mktemp -u /tmp/ahl-nm.XXXXXX)   # short: its bus socket's path
python3 -I $(dirname $(readlink -f $0))/nmfake.py $NMC host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
WORLD_MAX_S=240 world_start
sh package list packages -f $PD > $O/packages.txt 2>&1
install_apks $B/systest.apk; computer $P > $O/computer.txt 2>&1   # (the server is one of this computer's own: the provider reaches it for this app)
start dl $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/file.txt
waitfor "SYS download content|SYS download FAILED|SYS download row" 120
F=$(cat $AHL_STORE/0/Download/ahl-download.txt 2>/dev/null)
WKEEP=1 world_stop; applog $P > $O/app.log; cp $L $O/logcat-1.txt
rm -f $AHL_STORE/0/Download/ahl-download.txt
WORLD_MAX_S=240 WH=$H world_start
start dl2 $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/slow.txt
waitfor "SYS download content|SYS download FAILED|SYS download row" 120
if own_network; then   # taken back: the same provider does not reach it for the app any more, and AHL Settings is to tell the user of the app
  computer $P off >> $O/computer.txt 2>&1; echo "refused from here" >> $O/http.log
  start dl3 $P/.Main -S --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/file.txt
  await 60 grep -q "apps' network: $P looked for a service of this computer" $O/broker.log
fi
world_stop
kill $HS $NM 2>/dev/null; wait $HS $NM 2>/dev/null; rm -f $NMC $NMC.bus
applog $P > $O/app2.log   # (each world has the app's log anew)
ID2=$(sed -n 's/.*SYS download enqueued id \([0-9]*\).*/\1/p' $O/app2.log | tail -1)
J2=$(grep -c "DownloadManager: \[${ID2:-x}\] Starting" $L)
B2=$(grep -oE 'UserController: Posting BOOT_COMPLETED' $L | head -1)
chk "DownloadProvider is a package of the system's partitions (priv-app)" "grep -q '^package:/system/priv-app/DownloadProvider/DownloadProvider.apk=$PD$' $O/packages.txt"
chk "the app's download: the provider reports it successful (status 8), the app got ACTION_DOWNLOAD_COMPLETE" "grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt broadcast true' $O/app.log && grep -q 'SYS download complete id ' $O/app.log"
chk "... the app reads the file through the provider: the server's content" "grep -q 'SYS download content $W$' $O/app.log"
chk "... it is in the world's shared storage, Download/" "[ '$F' = '$W' ]"
chk "... fetched from the local server" "grep -q 'GET /file.txt HTTP/1.1\" 200' $O/http.log"
chk "a download at the world's start (an answer after 5 s, BOOT_COMPLETED meanwhile: ${B2:-not seen}): one job ran it ($J2 starts of download ${ID2:-?}), the provider reports success (status 8), the app read the content" "[ -n '$ID2' ] && [ '$J2' = 1 ] && grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri .* broadcast true' $O/app2.log && grep -q 'SYS download content $W$' $O/app2.log"
if own_network; then
  chk "without the user's choice for the app: refused, the server hears nothing" "grep -q 'refused uid 10[0-9]* a service of this computer, Tcp 127.0.0.1 $PORT\$' $WL/appnet.log && ! sed '1,/refused from here/d' $O/http.log | grep -q GET"
  chk "... the broker has AHL Settings tell the user of the app, once" "[ \$(grep -c \"apps' network: $P looked for\" $O/broker.log) = 1 ]"
fi
world_end
