#!/usr/bin/env python3
"""The test KWin's windows, over its scripting (windowplace.sh).
usage: windowplace.py OUTDIR get APPID            the app's newest window: "X Y W H CW CH": its frame, its client area's size (logical pixels)
       windowplace.py OUTDIR set APPID X Y W H    its frame there; W H 0 0: moved only
       windowplace.py OUTDIR do APPID JS          JS with the window as w
       windowplace.py OUTDIR family APPID         the app's newest window in relation: "parent=APPID modal=B minimized=B active=B output=NAME", or none"""
import os, re, subprocess, sys, time

O, WHAT, APP = sys.argv[1:4]
DEST = "io.github.jimbambuli.ahl.place"


def run(js):
    p = "%s/place-%d.js" % (O, os.getpid())
    with open(p, "w") as f:
        f.write('const l = workspace.windowList().filter(w => w.resourceClass == "%s"); const w = l[l.length - 1];\n%s' % (APP, js))
    call = ["dbus-send", "--session", "--print-reply", "--dest=org.kde.KWin"]
    out = subprocess.run(call + ["/Scripting", "org.kde.kwin.Scripting.loadScript", "string:" + p, "string:place%d" % os.getpid()],
                         capture_output=True, text=True).stdout
    m = re.search(r"int32 (\d+)", out)
    if not m:
        sys.exit("no script: " + out)
    subprocess.run(call + ["/Scripting/Script" + m.group(1), "org.kde.kwin.Script.run"], capture_output=True)
    subprocess.run(call + ["/Scripting", "org.kde.kwin.Scripting.unloadScript", "string:place%d" % os.getpid()], capture_output=True)
    os.unlink(p)


def ask(expr):   # the value of the JS expression, a string, told over the bus
    log = "%s/place-%d.log" % (O, os.getpid())
    with open(log, "w") as f:
        mon = subprocess.Popen(["dbus-monitor", "--session", "interface='%s'" % DEST], stdout=f, stderr=subprocess.DEVNULL)
    for _ in range(50):   # it watches once its own name shows
        if os.path.getsize(log):
            break
        time.sleep(0.02)
    run('callDBus("%s", "/", "%s", "geo", "GEO " + (%s));' % (DEST, DEST, expr))
    found = None
    for _ in range(100):
        found = re.search(r'"GEO ([^"]*)"', open(log).read())
        if found:
            break
        time.sleep(0.02)
    mon.kill()
    mon.wait()
    os.unlink(log)
    return found.group(1) if found else "none"


if WHAT == "get":
    geo = ask('w ? [w.frameGeometry.x, w.frameGeometry.y, w.frameGeometry.width, w.frameGeometry.height, w.clientGeometry.width, w.clientGeometry.height].join(" ") : "none"')
    print(" ".join("%g" % round(float(v), 2) for v in geo.split()) if geo != "none" else "none")
elif WHAT == "family":
    print(ask('w ? "parent=" + (w.transientFor ? w.transientFor.resourceClass : "none") + " modal=" + w.modal + " minimized=" + w.minimized'
              ' + " active=" + (workspace.activeWindow == w) + " output=" + w.output.name : "none"'))
elif WHAT == "set":
    x, y, w, h = sys.argv[4:8]
    size = "f.width, height: f.height" if w == "0" else "%s, height: %s" % (w, h)
    run("if (w) { const f = w.frameGeometry; w.frameGeometry = {x: %s, y: %s, width: %s}; }" % (x, y, size))
else:
    run("if (w) { %s }" % sys.argv[4])
