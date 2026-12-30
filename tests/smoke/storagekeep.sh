#!/bin/bash
# Smoke test "storagekeep": the shared storage's program killed while an app writes (by path and through MediaStore) and DownloadManager loads a file: the apps'
# sandboxes and the system's packages' end with their mounts. What the app was told is written is there, the download goes on where it was and is whole.
# usage: storagekeep.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F=io.github.jimbambuli.ahl.files P=io.github.jimbambuli.ahl.systest
mkdir -p $O/www; head -c 40000000 /dev/urandom > $O/www/big; SHA=$(sha256sum < $O/www/big | cut -c1-64)
# 4 MB/s, from where the client asks (RFC 9110 Range)
python3 -I -u -c 'import http.server, re, sys, time
b = open(sys.argv[1], "rb").read()
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        m = re.match(r"bytes=(\d+)-$", self.headers.get("Range", "")); at = int(m[1]) if m else 0; n = at
        self.send_response(206 if m else 200); self.send_header("ETag", "\"one\""); self.send_header("Content-Length", str(len(b) - at))
        if m: self.send_header("Content-Range", f"bytes {at}-{len(b) - 1}/{len(b)}")
        self.end_headers(); print("from", at, flush=True)
        try:
            while n < len(b): self.wfile.write(b[n:n + 400000]); n += 400000; print("sent", min(n, len(b)), flush=True); time.sleep(0.1)
        except OSError: print("broken", flush=True)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H); print("port", s.server_address[1], flush=True); s.serve_forever()' $O/www/big > $O/http.log 2>&1 & HS=$!
await 5 grep -q '^port ' $O/http.log; PORT=$(sed -n 's/^port //p' $O/http.log)
NMC=$(mktemp -u /tmp/ahl-nm.XXXXXX)   # short: its bus socket's path
python3 -I $(dirname $(readlink -f $0))/nmfake.py $NMC host > $O/nmfake.log 2>&1 & NM=$!
await 5 grep -q '^bus ' $O/nmfake.log; export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
WORLD_MAX_S=400 world_start
install_apks $B/files.apk $B/systest.apk
await 60 grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $L
start keep $F/.Main -S --es url keep
computer $P > $O/computer.txt 2>&1   # (the server is one of this computer's own)
start dl $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/big
await 60 grep -q '^sent 1[0-9]\{7\}$' $O/http.log
s=$(pgrep -s $BW -f 'bin/storage ' | head -1); echo "program $s" > $O/killed.txt; kill -KILL $s
await 60 bash -c "[ \$(grep -c 'FUSE session, MediaProvider' $O/broker.log) -ge 2 ]"
start kept $F/.Main -S --es url kept; waitfor "FILES kept " 60
waitfor 'DownloadManager: \[[0-9]*\] Finished with status SUCCESS' 180; got=$(sha256sum < $AHL_STORE/0/Download/ahl-download.txt | cut -c1-64)
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt
world_stop
kill $HS $NM 2>/dev/null; wait $HS $NM 2>/dev/null; rm -f $NMC $NMC.bus $O/www/big; applog $F | grep 'FILES kept ' > $O/kept.txt
chk "the storage's program ended and started anew while the app wrote and a file was loaded ($(cat $O/killed.txt))" "grep -q '^program [0-9]' $O/killed.txt && [ \$(grep -c 'storage program: started' $O/broker.log) = 2 ]"
chk "each line and each MediaStore file the app was told is written is there ($(cut -d' ' -f2- $O/kept.txt))" "grep -q ' ALL\$' $O/kept.txt"
chk "the download goes on without the app, not from the start ($(grep '^from ' $O/http.log | xargs))" "[ \$(grep -c '^from ' $O/http.log) -ge 2 ] && [ \$(grep -c '^from 0\$' $O/http.log) = 1 ]"
chk "... its file is the server's, byte for byte" "[ '$got' = '$SHA' ]"
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end
