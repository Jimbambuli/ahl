# slowstart.py WORLD: the stand-in of the world for slowstart.sh, in the place of ahl world: serves once WORLD/go is there and answers each command
# with its words and status 0, or ends when WORLD/die is there; when WORLD/REASON.restart is there it ends for a restart (run/restart), as ahl world. Its pid goes to WORLD/worlds.
import fcntl, os, socket, sys, time

world, run, shell, log = sys.argv[1], os.environ["AHL_RUN"], os.environ["AHL_SHELL"], os.environ["AHL_OUTSIDE"] + "/log"
alive = open(run + "/alive.lock", "w")
fcntl.flock(alive, fcntl.LOCK_EX)
with open(world + "/worlds", "a") as f: f.write("%d\n" % os.getpid())
end = time.monotonic() + 120
while not os.path.exists(world + "/go"):
    if os.path.exists(world + "/die") or time.monotonic() > end: sys.exit(1)
    time.sleep(0.02)
os.makedirs(run + "/sock", exist_ok=True)
os.makedirs(shell, exist_ok=True)
def listen(path, kind):
    if os.path.exists(path): os.unlink(path)
    s = socket.socket(socket.AF_UNIX, kind)
    s.bind(path)
    s.listen()
    return s
commands = listen(run + "/sock/ahl.sock", socket.SOCK_SEQPACKET)
others = [listen(run + "/sock/shell.sock", socket.SOCK_STREAM), listen(shell + "/broker.sock", socket.SOCK_STREAM)]
with open(log + "/broker.log", "a") as f: f.write("broker: serving /\n")
commands.settimeout(0.05)
idle = time.monotonic() + 60
while True:
    for reason in ("zygote", "restart"):
        if os.path.exists(f"{world}/{reason}.restart"):
            os.unlink(f"{world}/{reason}.restart")
            with open(run + "/restart", "w") as f: f.write(reason + "\n")
            sys.exit(0)
    try: c, _ = commands.accept()
    except TimeoutError:
        if time.monotonic() > idle: sys.exit(0)
        continue
    idle = time.monotonic() + 60
    words = c.recv(65536)
    c.send(b"o" + words.replace(b"\0", b" ") + b"\n")
    c.send(b"r0")
    c.close()
