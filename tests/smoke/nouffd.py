#!/usr/bin/env python3
"""nouffd.py COMMAND...: runs it as on a kernel without CONFIG_USERFAULTFD (userfaultfd is ENOSYS); in a user namespace, where a filter needs no no_new_privs"""
import ctypes, errno, os, platform, struct, sys
NR = {"x86_64": 323, "aarch64": 282}[platform.machine()]
uid, gid = os.getuid(), os.getgid()
os.unshare(os.CLONE_NEWUSER)
for f, t in ("uid_map", f"{uid} {uid} 1"), ("setgroups", "deny"), ("gid_map", f"{gid} {gid} 1"):
    with open("/proc/self/" + f, "w") as o: o.write(t)
# ld nr; jeq NR -> ENOSYS; allow
code = ctypes.create_string_buffer(b"".join(struct.pack("HBBI", *i) for i in ((0x20, 0, 0, 0), (0x15, 0, 1, NR), (0x06, 0, 0, 0x50000 | errno.ENOSYS), (0x06, 0, 0, 0x7fff0000))))
prog = ctypes.create_string_buffer(struct.pack("HxxxxxxQ", 4, ctypes.addressof(code)))
libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(22, 2, prog, 0, 0): sys.exit("nouffd: " + os.strerror(ctypes.get_errno()))   # PR_SET_SECCOMP, SECCOMP_MODE_FILTER
os.execvp(sys.argv[1], sys.argv[1:])
