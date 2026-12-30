#!/usr/bin/python3 -I
# Smoke test "renderbox", in the place of ahl_check in a render server's sandbox: what the kernel answers there, a line "NAME ERRNO" each (0: it was done).
import ctypes, errno, os, platform, socket, struct, subprocess, tempfile, threading
arm = platform.machine() == "aarch64"
libc = ctypes.CDLL(None, use_errno=True)
def call(name, x86_64, aarch64, *args):
    ctypes.set_errno(0)
    r = libc.syscall(ctypes.c_long(aarch64 if arm else x86_64), *(ctypes.c_long(a) if isinstance(a, int) else a for a in args))
    e = ctypes.get_errno() if r == -1 else 0
    print(name, errno.errorcode.get(e, e), flush=True)
def done(name, what):
    try: what(); print(name, 0, flush=True)
    except OSError as e: print(name, errno.errorcode.get(e.errno, e.errno), flush=True)
none = ctypes.create_string_buffer(256)
call("bpf", 321, 280, 0, none, 0)
call("perf_event_open", 298, 241, none, 0, -1, -1, 0)
call("userfaultfd", 323, 282, 1)
call("keyctl", 250, 219, 0, -3, 0)
call("io_uring_setup", 425, 425, 1, none)
call("process_vm_readv", 310, 270, os.getpid(), none, 0, none, 0, 0)
call("ptrace", 101, 117, 16, 1, 0, 0)
call("mount", 165, 40, b"none", b"/tmp", b"tmpfs", 0, 0)
call("clone3", 435, 435, none, 0)
for name, family in (("inet", socket.AF_INET), ("netlink", socket.AF_NETLINK), ("unix", socket.AF_UNIX)):
    done("socket-" + name, lambda: socket.socket(family, socket.SOCK_DGRAM).close())
cache = os.environ.get("XDG_CACHE_HOME") or "/dev/shm"
f = tempfile.NamedTemporaryFile(dir=cache if os.access(cache, os.W_OK) else "/dev/shm")
done("chmod", lambda: os.chmod(f.name, 0o700))
done("chmod-setuid", lambda: os.chmod(f.name, 0o4700))
t = threading.Thread(target=lambda: print("thread 0", flush=True)); t.start(); t.join()
print("program", subprocess.run(["/usr/bin/true"]).returncode, flush=True)
# (last: it would change what follows)
call("unshare-user", 272, 97, 0x10000000)
print("filters", next((l.split()[1] for l in open("/proc/self/status") if l.startswith("Seccomp_filters:")), 0))
