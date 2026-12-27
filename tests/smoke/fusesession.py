#!/usr/bin/python3 -I
"""The volume's FUSE session in the world of the sandbox PID: MediaProvider's daemon at one end, the program behind the mounts at the other.
usage: fusesession.py PID kill|lose|pid    kill: MediaProvider killed; lose: only the broker's connection to the program shut down, with
which the session ends; MediaProvider goes on. Prints MediaProvider's pid"""
import ctypes, os, signal, socket, sys

def read(p, f):
    try: return open(f"/proc/{p}/{f}", "rb").read()
    except OSError: return b""

def below(p, top):
    while p > 1 and p != top: p = int((read(p, "stat").rpartition(b") ")[2].split() or [0, 0])[1])
    return p == top

def find(match): return next(p for p in map(int, filter(str.isdigit, os.listdir("/proc"))) if match(read(p, "cmdline").split(b"\0")) and below(p, top))

top = int(sys.argv[1])
pid = find(lambda a: a[0] == b"com.android.providers.media.module")
if sys.argv[2] == "kill": os.kill(pid, signal.SIGKILL)
if sys.argv[2] == "lose":
    broker = find(lambda a: a[0].endswith(b"app_process64") and b"ahl.D" in a and b"broker" in a)
    # the thread "fuse VOLUME" waits in recvmsg or read (47, 0 on x86_64) on that connection: its first argument
    calls = [read(broker, f"task/{t}/syscall").split() for t in os.listdir(f"/proc/{broker}/task") if read(broker, f"task/{t}/comm").startswith(b"fuse emulated")]
    fds = [int(c[1], 16) for c in calls if c and c[0] in (b"47", b"0")]
    if len(fds) != 1: sys.exit(f"the session's thread: {calls}")
    fd = ctypes.CDLL(None, use_errno=True).syscall(438, os.pidfd_open(broker), fds[0], 0)   # pidfd_getfd
    if fd < 0: sys.exit("pidfd_getfd: " + os.strerror(ctypes.get_errno()))
    socket.socket(fileno=fd).shutdown(socket.SHUT_RDWR)
print(pid)
