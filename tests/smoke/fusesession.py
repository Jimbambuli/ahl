#!/usr/bin/python3 -I
"""MediaProvider's end of the volume's FUSE session, in the world of the sandbox PID.
usage: fusesession.py PID kill|lose    kill: the process killed; lose: only its session's socket shut down, the process goes on. Prints its pid"""
import ctypes, os, signal, socket, sys

def read(p, f):
    try: return open(f"/proc/{p}/{f}", "rb").read()
    except OSError: return b""

def below(p, top):
    while p > 1 and p != top: p = int((read(p, "stat").rpartition(b") ")[2].split() or [0, 0])[1])
    return p == top

top = int(sys.argv[1])
pid = next(p for p in map(int, filter(str.isdigit, os.listdir("/proc")))
           if read(p, "cmdline").split(b"\0")[0] == b"com.android.providers.media.module" and below(p, top))
if sys.argv[2] == "kill": os.kill(pid, signal.SIGKILL)
else:
    p, libc, n = os.pidfd_open(pid), ctypes.CDLL(None, use_errno=True), 0
    for f in os.listdir(f"/proc/{pid}/fd"):
        if not os.readlink(f"/proc/{pid}/fd/{f}").startswith("socket:"): continue
        fd = libc.syscall(438, p, int(f), 0)   # pidfd_getfd
        if fd < 0: sys.exit("pidfd_getfd: " + os.strerror(ctypes.get_errno()))
        with socket.socket(fileno=fd) as s:   # no window, so no input channel: its only SOCK_SEQPACKET socket
            if s.type == socket.SOCK_SEQPACKET: s.shutdown(socket.SHUT_RDWR); n += 1
    if n != 1: sys.exit(f"{n} sockets shut down")
print(pid)
