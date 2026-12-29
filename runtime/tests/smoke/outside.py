# outside.py CASE [put|wait]: the stand-in of a world that somebody else has taken over, for outside.sh. CASE/plan: WHEN PLACE KIND ASKED. As the world it serves, puts KIND at PLACE of the
# data directory and ends asking for ASKED; the next one ends without. put: only that. wait: until no process of the case is left.
import fcntl, os, shutil, socket, stat, sys, time

case = sys.argv[1]
if sys.argv[2:] == ["folders"]:   # the world of a desktop whose folders are above AHL's data; CASE: the one that is not
    home = os.environ["AHL_HOME"]
    out = open(case + "/said", "w")
    def attempt(what, f):
        try:
            f()
            out.write("could %s\n" % what)
        except OSError as e: out.write("not %s: %s\n" % (what, e.strerror))
    real = os.path.realpath(home)
    attempt("write outside/", lambda: open(real + ".outside/version", "w").close())
    attempt("write outside/ by the link", lambda: open(home + ".outside/version", "w").close())
    attempt("rename outside/", lambda: os.rename(real + ".outside", real + ".x"))
    attempt("make a file beside the data", lambda: open(os.path.dirname(real) + "/new", "w").close())
    attempt("make a file beside the home", lambda: open(os.path.dirname(os.environ["HOME"]) + "/new", "w").close())
    attempt("make a file beside the link", lambda: open(os.path.dirname(os.path.dirname(home)) + "/new", "w").close())
    sys.exit(1)
home = case + "/d"
when, place, kind, asked = open(case + "/plan").read().split()

def put(place, kind):
    path = home + "/" + place
    up = os.path.dirname(path)
    try:
        os.makedirs(up, exist_ok=True)
        if os.path.isdir(path) and not os.path.islink(path): shutil.rmtree(path)
        elif os.path.lexists(path): os.unlink(path)
        mine = case + "/mine/"
        if kind == "file": os.symlink(mine + "file", path)
        elif kind == "dir": os.symlink(mine + "dir", path)
        elif kind == "none": os.symlink(mine + "new", path)
        elif kind == "pipe": os.mkfifo(path)
        elif kind == "full":
            os.makedirs(path + "/in/it")
            open(path + "/f", "w").close()
            os.symlink(mine + "dir", path + "/l")
        else: return
        say("put " + place)
    except OSError as e: say("not put: %s" % e)

def say(text):
    with open(case + "/said", "a") as f: f.write(text + "\n")

def write(name, text):
    try:
        path = home + "/run/" + name
        if os.path.lexists(path): return
        with open(path, "w") as f: f.write(text)
    except OSError as e: say("not asked: %s" % e)

if sys.argv[2:] == ["put"]:
    put(place, kind)
    sys.exit()
if sys.argv[2:] == ["wait"]:
    end = time.monotonic() + 30
    def left():
        for p in os.listdir("/proc"):
            try:
                if p.isdigit() and int(p) != os.getpid() and ("AHL_HOME=" + home).encode() in open("/proc/%s/environ" % p, "rb").read().split(b"\0") and b"broker" in open("/proc/%s/cmdline" % p, "rb").read(): return True
            except OSError: pass
    while left():
        if time.monotonic() > end:
            print("HANGS: the broker")
            break
        time.sleep(0.05)
    sys.exit()

# the world
def listen(path, kind):
    try: os.unlink(path)
    except OSError: pass
    try:
        s = socket.socket(socket.AF_UNIX, kind)
        s.bind(path)
        s.listen()
        return s
    except OSError as e: say("no socket: %s" % e)
first = not os.path.exists(case + "/first")
open(case + "/first", "w").close()
alive = None
try:
    os.makedirs(home + "/run/sock", exist_ok=True)
    os.makedirs(home + "/shell", exist_ok=True)
    alive = open(home + "/run/alive.lock", "w")
    fcntl.flock(alive, fcntl.LOCK_EX)
except OSError as e: say("not alive: %s" % e)
others = [listen(home + "/run/sock/shell.sock", socket.SOCK_STREAM), listen(home + "/shell/broker.sock", socket.SOCK_STREAM)]
commands = listen(home + "/run/sock/ahl.sock", socket.SOCK_SEQPACKET)
sys.stderr.write("broker: \x1b[31mserving /\ntouch " + case + "/mine/ran\n")
def serve(seconds):
    if commands is None: return time.sleep(min(seconds, 1))
    commands.settimeout(seconds)
    try: c, _ = commands.accept()
    except TimeoutError: return
    say("served " + repr(c.recv(65536)))
    c.send(b"oyes\n")
    c.send(b"r0")
    c.close()
    return True
serve(8 if first else 0.7)
if when == "during" and first: put(place, kind)
if first:
    time.sleep(0.2)
    new = case + "/mine/file"
    words = {
        "path": [("backup", "backup\nyes\n%s\n" % new), ("restart", "backup\n")],
        "twice": [("backup", "backup\nno\n../../mine/file\n"), ("restart", "backup\n")],
        "long": [("backup", "backup\nno\n" + "x" * 100000), ("restart", "backup\n")],
        "purge": [("uninstall", "purge /\n")],
        "word": [("restart", "clear-cache; touch %s/mine/ran\n" % case)],
        "link": [("backup", "backup\nyes\nw1\n"), ("restart", "backup\n")],
    }.get(asked, [("restart", asked + "\n")])
    for name, text in words: write(name, text)
