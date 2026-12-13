# nspid.py PID WANT [SECONDS]: (test helper, host side) a process that holds pid WANT in the pid namespace of process PID
# (as that namespace numbers it), for SECONDS (default 60): through the user namespace that owns that pid namespace (the
# caller's own, as its creator: ns_last_pid), never more than that namespace. Prints "held WANT" or "taken" / "failed ...".
import fcntl, os, sys, time
pid, want = int(sys.argv[1]), int(sys.argv[2]); secs = float(sys.argv[3]) if len(sys.argv) > 3 else 60
NS_GET_USERNS = 0xb701
pns = os.open(f"/proc/{pid}/ns/pid", os.O_RDONLY)
uns = fcntl.ioctl(pns, NS_GET_USERNS)
os.setns(uns, os.CLONE_NEWUSER); os.setns(pns, os.CLONE_NEWPID)
c = os.fork()
if c == 0:   # in that pid namespace: the next pid there is WANT
    try:
        with open("/proc/sys/kernel/ns_last_pid", "w") as f: f.write(str(want - 1))
    except OSError as e: print("failed", e, flush=True); os._exit(1)
    h = os.fork()
    if h == 0:
        time.sleep(secs); os._exit(0)
    with open(f"/proc/{h}/status") as f: ns = [l.split()[1:] for l in f if l.startswith("NSpid:")][0]
    print("held " + ns[-1] if ns[-1] == str(want) else "taken (got " + ns[-1] + ")", "pid", h, flush=True)
    os._exit(0)
os.waitpid(c, 0)
