# newprivs.py: (newprivs.sh) what a process of a sandbox can gain, with system calls of its own; one line each: "NP WHAT RESULT".
# usage: newprivs.py [zygote] [FD]   zygote: first as AOSP's zygote there, with the capabilities it was started with, which it then gives up as AOSP's does;
#        FD: a descriptor of a setuid program opened outside the sandbox, on a mount without nosuid
import ctypes, os, sys, time, subprocess
C = ctypes.CDLL(None, use_errno=True)
ARM = os.uname().machine == 'aarch64'
def call(x86, arm, *a):
    a = [ctypes.c_char_p(v) if isinstance(v, bytes) else ctypes.c_long(v) if isinstance(v, int) else v for v in a]
    r = C.syscall(ctypes.c_long(arm if ARM else x86), *a)
    return 'OPEN' if r >= 0 else 'e%d' % ctypes.get_errno()
def say(*a): print('NP', *a, flush=True)
def status(p='self'):
    s = dict(l.split(':', 1) for l in open('/proc/%s/status' % p).read().splitlines() if ':' in l)
    return ' '.join('%s=%s' % (k, '/'.join(s[k].split())) for k in ('NoNewPrivs', 'Seccomp', 'Uid', 'CapPrm', 'CapEff', 'CapBnd', 'CapAmb'))
def program(what, path, **k):
    """PATH started with a full pipe as its output, so that it stays; what it has then"""
    r, w = os.pipe(); os.set_blocking(w, False)
    try:
        while True: os.write(w, b'x' * 4096)
    except BlockingIOError: pass
    try:
        while True: os.write(w, b'x')
    except BlockingIOError: pass
    os.set_blocking(w, True); i, o = os.pipe()
    try: p = subprocess.Popen([path], stdin=i, stdout=w, stderr=w, **k)
    except OSError as e: say(what, 'not run: %s' % e); return
    time.sleep(0.5)
    say(what, status(p.pid) if p.poll() is None else 'ended %d' % p.returncode)
    p.kill(); p.wait()
def ways(who):
    for n, f in (('user', 0x10000000), ('mnt', 0x20000), ('pid', 0x20000000), ('net', 0x40000000), ('uts', 0x04000000)):
        say(who, 'unshare-' + n, call(272, 97, f))
        r = C.syscall(ctypes.c_long(220 if ARM else 56), ctypes.c_long(f | 17), 0, 0, 0, 0)
        if r == 0: os._exit(0)
        say(who, 'clone-' + n, 'OPEN' if r > 0 else 'e%d' % ctypes.get_errno())
        if r > 0: os.waitpid(r, 0)
    say(who, 'mount-tmpfs', call(165, 40, b'none', b'/tmp', b'tmpfs', 0, 0))
    say(who, 'remount-suid', call(165, 40, b'none', b'/usr', b'none', 0x1000 | 0x20, 0))   # MS_BIND|MS_REMOUNT without nosuid
    say(who, 'fsopen', call(430, 430, b'tmpfs', 0)); say(who, 'open_tree', call(428, 428, -100, b'/usr', 1))
    say(who, 'umount', call(166, 39, b'/usr', 2)); say(who, 'chroot', call(161, 51, b'/usr'))
    fd = os.open('/proc/self/ns/mnt', os.O_RDONLY); say(who, 'setns', call(308, 268, fd, 0)); os.close(fd)
    say(who, 'sethostname', call(170, 161, b'x', 1)); say(who, 'max_user_namespaces', limit())
    say(who, 'vsock', call(41, 198, 40, 1, 0))
def limit():
    try:
        with open('/proc/sys/user/max_user_namespaces', 'w') as f: f.write('100')
        return 'OPEN'
    except OSError as e: return 'e%d' % e.errno
a = sys.argv[1:]
while not open('/proc/self/uid_map').read(): time.sleep(0.05)   # (a uid that is told from outside)
if a[:1] == ['zygote']:
    a.pop(0); say('zygote', status()); ways('zygote')
    for c in range(64): C.prctl(24, c, 0, 0, 0)   # PR_CAPBSET_DROP
    C.capset(ctypes.byref((ctypes.c_uint32 * 2)(0x20080522, 0)), ctypes.byref((ctypes.c_uint32 * 6)()))
say('app', status()); say('init', status(1))
m = [l.split() for l in open('/proc/self/mountinfo')]
say('mounts', len(m), 'suid', ' '.join(l[4] for l in m if 'nosuid' not in l[5].split(',')) or 'none')
if a[:1] != ['programs']: ways('app')
for p in ('su', 'newuidmap'): program(p, '/usr/bin/' + p)
if a and a[-1].isdigit(): program('outside-fd', '/proc/self/fd/' + a[-1], pass_fds=[int(a[-1])])
