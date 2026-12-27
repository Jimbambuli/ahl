#!/usr/bin/env python3
"""ahl-check-first-steps-source.py PORT DIR AURORA_APK AURORA_VERSION GMS_APK GMS_CODE VENDING_APK VENDING_CODE: Aurora Store's releases and
microG's repository on 127.0.0.1. Every APK takes DIR/seconds (default 0) to download; while DIR/break exists, its download ends in the middle."""
import hashlib, http.server, json, os, sys, time

port, d, aurora, version, gms, gms_code, vending, vending_code = sys.argv[1:]
upload = "/uploads/" + "0" * 32 + "/AuroraStore-" + version + ".apk"
files = {upload: aurora, "/gms.apk": gms, "/vending.apk": vending}


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def entry(name, path, code):
    return [{"apkName": name, "hash": sha256(path), "hashType": "sha256", "versionName": code, "versionCode": int(code)}]


texts = {
    "/releases.json": [{"tag_name": version, "description": "[AuroraStore-" + version + ".apk](" + upload + ")"}],
    "/index.json": {"packages": {"com.google.android.gms": entry("gms.apk", gms, gms_code), "com.android.vending": entry("vending.apk", vending, vending_code)}},
}


class Source(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path in texts:
            body = json.dumps(texts[self.path]).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path not in files:
            self.send_error(404)
            return
        size = os.path.getsize(files[self.path])
        try:
            with open(os.path.join(d, "seconds")) as f:
                seconds = float(f.read())
        except FileNotFoundError:
            seconds = 0
        self.send_response(200)
        self.send_header("Content-Length", str(size))
        self.end_headers()
        sent = 0
        with open(files[self.path], "rb") as f:
            while part := f.read(size // 100 + 1):
                if sent > size // 2 and os.path.exists(os.path.join(d, "break")):
                    return
                self.wfile.write(part)
                sent += len(part)
                time.sleep(seconds / 100)


http.server.ThreadingHTTPServer(("127.0.0.1", int(port)), Source).serve_forever()
