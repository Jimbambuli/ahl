//! The system calls of an app's sandbox, as Flatpak's seccomp filter has them: only the socket families AF_UNSPEC, AF_UNIX, AF_INET,
//! AF_INET6, AF_NETLINK (a device keeps the others from an app by SELinux, which the world has not), no namespaces and no mounts, for the
//! zygote with its capabilities either (sandbox/src/app.rs), and no set-user-id file, which another user of the computer could start where
//! the data directory is not closed to him. The BPF program as bwrap takes it (--seccomp), x86_64 and aarch64 system calls only, ENOSYS for
//! another architecture. Beside them those of the other sandboxes.

// linux/bpf_common.h: BPF_LD|BPF_W|BPF_ABS; BPF_JMP|BPF_K with BPF_JEQ, BPF_JGE, BPF_JSET; BPF_RET|BPF_K
const LOAD: u16 = 0x20;
const EQUAL: u16 = 0x15;
const AT_LEAST: u16 = 0x35;
const ANY_BIT: u16 = 0x45;
const RETURN: u16 = 0x06;
// linux/seccomp.h: SECCOMP_RET_ALLOW, SECCOMP_RET_ERRNO
const ALLOW: u32 = 0x7fff_0000;
const fn errno(e: u32) -> u32 {
    0x0005_0000 | e
}
const EPERM: u32 = 1;
const ENOSYS: u32 = 38;
const EAFNOSUPPORT: u32 = 97;
// struct seccomp_data: nr, arch, and the low half of args[N]
const NUMBER: u32 = 0;
const ARCH: u32 = 4;
const fn arg(n: u32) -> u32 {
    16 + 8 * n
}

/// An architecture's numbers of what is decided by an argument, and of the calls refused.
struct Calls {
    arch: u32,
    socket: u32,
    clone: u32,
    prctl: u32,
    /// (call, the argument with its flags; its mode is the next): calls that make a file
    open: &'static [(u32, u32)],
    /// (call, the argument with its mode)
    mode: &'static [(u32, u32)],
    /// unshare, setns, mount, umount2, pivot_root, chroot
    refused: [u32; 6],
}
const X86_64: Calls = Calls {
    arch: 0xc000_003e,
    socket: 41,
    clone: 56,
    prctl: 157,
    open: &[(2, 1), (257, 2)],                                                  // open, openat
    mode: &[(90, 1), (91, 1), (268, 2), (452, 2), (85, 1), (133, 1), (259, 2)], // chmod, fchmod, fchmodat, fchmodat2, creat, mknod, mknodat (io_uring: REFUSED)
    refused: [272, 308, 165, 166, 155, 161],
};
const AARCH64: Calls = Calls {
    arch: 0xc000_00b7,
    socket: 198,
    clone: 220,
    prctl: 167,
    open: &[(56, 2)],
    mode: &[(52, 1), (53, 2), (452, 2), (33, 2)],
    refused: [97, 268, 40, 39, 41, 51],
};
/// The same numbers everywhere: open_tree, move_mount, fsopen, fsconfig, fsmount, fspick, mount_setattr, open_tree_attr; io_uring_setup, io_uring_enter,
/// io_uring_register, by which every other call goes past this filter (AOSP's own refuses them to apps, a helper of Linux has none).
const REFUSED: [u32; 11] = [428, 429, 430, 431, 432, 433, 442, 467, 425, 426, 427];

/// What a render server calls (name, x86_64, aarch64), its bwrap and the desktop's Vulkan driver in it: measured with RADV, ANV, Turnip and lavapipe, and with
/// each the others of its kind, for another version of Mesa or of the C library. NONE: the architecture has it not.
#[rustfmt::skip]
const RENDER: &[(&str, u32, u32)] = &[
    ("brk", 12, 214), ("madvise", 28, 233), ("membarrier", 324, 283), ("memfd_create", 319, 279), ("mincore", 27, 232), ("mlock", 149, 228),
    ("mmap", 9, 222), ("mprotect", 10, 226), ("mremap", 25, 216), ("msync", 26, 227), ("munlock", 150, 229), ("munmap", 11, 215),
    ("access", 21, NONE), ("chdir", 80, 49), ("chmod", 90, NONE), ("close", 3, 57), ("dup", 32, 23), ("dup2", 33, NONE), ("dup3", 292, 24),
    ("faccessat", 269, 48), ("faccessat2", 439, 439), ("fadvise64", 221, 223), ("fallocate", 285, 47), ("fchmod", 91, 52), ("fchmodat", 268, 53),
    ("fcntl", 72, 25), ("fdatasync", 75, 83), ("flock", 73, 32), ("fstat", 5, 80), ("fstatfs", 138, 44), ("fsync", 74, 82), ("ftruncate", 77, 46),
    ("getcwd", 79, 17), ("getdents64", 217, 61), ("lseek", 8, 62), ("lstat", 6, NONE), ("mkdir", 83, NONE), ("mkdirat", 258, 34),
    ("newfstatat", 262, 79), ("open", 2, NONE), ("openat", 257, 56), ("pread64", 17, 67), ("pwrite64", 18, 68), ("read", 0, 63),
    ("readahead", 187, 213), ("readlink", 89, NONE), ("readlinkat", 267, 78), ("readv", 19, 65), ("rename", 82, NONE), ("renameat", 264, 38),
    ("renameat2", 316, 276), ("stat", 4, NONE), ("statfs", 137, 43), ("statx", 332, 291), ("umask", 95, 166), ("unlink", 87, NONE),
    ("unlinkat", 263, 35), ("utimensat", 280, 88), ("write", 1, 64), ("writev", 20, 66), ("ioctl", 16, 29), ("kcmp", 312, 272),
    ("clock_getres", 229, 114), ("clock_gettime", 228, 113), ("clock_nanosleep", 230, 115), ("epoll_create1", 291, 20), ("epoll_ctl", 233, 21),
    ("epoll_pwait", 281, 22), ("epoll_wait", 232, NONE), ("eventfd2", 290, 19), ("futex", 202, 98), ("futex_waitv", 449, 449),
    ("gettimeofday", 96, 169), ("nanosleep", 35, 101), ("pipe", 22, NONE), ("pipe2", 293, 59), ("poll", 7, NONE), ("ppoll", 271, 73),
    ("pselect6", 270, 72), ("select", 23, NONE), ("time", 201, NONE), ("timerfd_create", 283, 85), ("timerfd_gettime", 287, 87),
    ("timerfd_settime", 286, 86), ("accept", 43, 202), ("accept4", 288, 242), ("bind", 49, 200), ("connect", 42, 203), ("getpeername", 52, 205),
    ("getsockname", 51, 204), ("getsockopt", 55, 209), ("listen", 50, 201), ("recvfrom", 45, 207), ("recvmsg", 47, 212), ("sendmsg", 46, 211),
    ("sendto", 44, 206), ("setsockopt", 54, 208), ("shutdown", 48, 210), ("socketpair", 53, 199), ("kill", 62, 129), ("restart_syscall", 219, 128),
    ("rt_sigaction", 13, 134), ("rt_sigpending", 127, 136), ("rt_sigprocmask", 14, 135), ("rt_sigreturn", 15, 139), ("rt_sigsuspend", 130, 133),
    ("rt_sigtimedwait", 128, 137), ("sigaltstack", 131, 132), ("signalfd4", 289, 74), ("tgkill", 234, 131), ("tkill", 200, 130),
    ("arch_prctl", 158, NONE), ("capget", 125, 90), ("execve", 59, 221), ("fork", 57, NONE), ("vfork", 58, NONE), ("exit", 60, 93), ("exit_group", 231, 94), ("get_robust_list", 274, 100),
    ("getcpu", 309, 168), ("getegid", 108, 177), ("geteuid", 107, 175), ("getgid", 104, 176), ("getgroups", 115, 158), ("getpgid", 121, 155),
    ("getpgrp", 111, NONE), ("getpid", 39, 172), ("getppid", 110, 173), ("getpriority", 140, 141), ("getrandom", 318, 278), ("getresgid", 120, 150),
    ("getresuid", 118, 148), ("getrlimit", 97, 163), ("getrusage", 98, 165), ("getsid", 124, 156), ("gettid", 186, 178), ("getuid", 102, 174),
    ("prctl", 157, 167), ("prlimit64", 302, 261), ("rseq", 334, 293), ("sched_get_priority_max", 146, 125), ("sched_get_priority_min", 147, 126),
    ("sched_getaffinity", 204, 123), ("sched_getparam", 143, 121), ("sched_getscheduler", 145, 120), ("sched_setaffinity", 203, 122),
    ("sched_setparam", 142, 118), ("sched_setscheduler", 144, 119), ("sched_yield", 24, 124), ("set_robust_list", 273, 99),
    ("set_tid_address", 218, 96), ("setpgid", 109, 154), ("setpriority", 141, 140), ("setsid", 112, 157), ("sysinfo", 99, 179), ("times", 100, 153),
    ("uname", 63, 160), ("wait4", 61, 260), ("waitid", 247, 95),
];
const NONE: u32 = u32::MAX;
/// Of no use to any driver, whose kernel code is large: bpf, perf_event_open, userfaultfd, add_key, request_key, keyctl, ptrace, process_vm_readv, process_vm_writev.
const NEVER: [(u32, u32); 9] = [(321, 280), (298, 241), (323, 282), (248, 217), (249, 218), (250, 219), (101, 117), (310, 270), (311, 271)];

#[derive(Default)]
struct Program(Vec<(u16, u8, u8, u32)>);

impl Program {
    fn load(&mut self, at: u32) {
        self.0.push((LOAD, 0, 0, at));
    }
    fn result(&mut self, r: u32) {
        self.0.push((RETURN, 0, 0, r));
    }
    /// Skips the next COUNT instructions unless the loaded value does.
    fn unless(&mut self, test: u16, value: u32, count: u8) {
        self.0.push((test, 0, count, value));
    }
    /// prctl(PR_SET_VMA), with the call's number loaded.
    fn naming(&mut self, prctl: u32, names: bool) {
        self.unless(EQUAL, prctl, 4);
        self.load(arg(0));
        self.unless(EQUAL, 0x5356_4d41, 1);
        self.result(if names { ALLOW } else { errno(0) });
        self.result(ALLOW);
    }
    /// The calls that make a file, or set its mode: none with a set-user-id bit.
    fn files(&mut self, c: &Calls) {
        for (call, mode) in c.mode {
            self.unless(EQUAL, *call, 4);
            self.load(arg(*mode));
            self.unless(ANY_BIT, 0o4000, 1); // S_ISUID
            self.result(errno(EPERM));
            self.result(ALLOW);
        }
        for (call, flags) in c.open {
            self.unless(EQUAL, *call, 6);
            self.load(arg(*flags));
            self.unless(ANY_BIT, 0x40_0040, 3); // O_CREAT or O_TMPFILE
            self.load(arg(flags + 1));
            self.unless(ANY_BIT, 0o6000, 1); // S_ISUID, S_ISGID
            self.result(errno(EPERM));
            self.result(ALLOW);
        }
    }
    /// clone with a CLONE_NEW* flag
    fn processes(&mut self, c: &Calls) {
        self.unless(EQUAL, c.clone, 4);
        self.load(arg(0));
        self.unless(ANY_BIT, 0x7e02_0000, 1);
        self.result(errno(EPERM));
        self.result(ALLOW);
    }
    fn bytes(&self) -> Vec<u8> {
        self.0.iter().flat_map(|(code, yes, no, k)| [&code.to_ne_bytes()[..], &[*yes, *no], &k.to_ne_bytes()].concat()).collect()
    }
}

/// names: whether the kernel keeps names of anonymous mappings. One that does not (Fedora's) refuses them, and Scudo's malloc() then leaves
/// EINVAL in the caller's errno: such a call succeeds, as on every device.
pub fn apps(names: bool) -> Vec<u8> {
    let mut p = Program::default();
    // an x32 call
    p.load(NUMBER);
    p.unless(AT_LEAST, 0x4000_0000, 3);
    p.load(ARCH);
    p.unless(EQUAL, X86_64.arch, 1);
    p.result(errno(ENOSYS));
    for c in [&X86_64, &AARCH64] {
        let part = calls(c, names);
        p.load(ARCH);
        p.unless(EQUAL, c.arch, u8::try_from(part.0.len()).expect("a part of at most 255 instructions"));
        p.0.extend(part.0);
    }
    p.result(errno(ENOSYS));
    p.bytes()
}

/// For the device's programs that are no app's, the shell and the services: every call as it is, but names of anonymous mappings as in apps().
pub fn others(names: bool) -> Vec<u8> {
    let mut p = Program::default();
    for c in [&X86_64, &AARCH64] {
        let mut part = Program::default();
        part.load(NUMBER);
        part.naming(c.prctl, names);
        part.result(ALLOW);
        p.load(ARCH);
        p.unless(EQUAL, c.arch, part.0.len() as u8);
        p.0.extend(part.0);
    }
    p.result(ALLOW);
    p.bytes()
}

/// For a command at the user's terminal (host/src/view.rs), beside others(): no input typed into it (TIOCSTI, and TIOCLINUX, which pastes on the console).
pub fn terminal() -> Vec<u8> {
    let mut p = Program::default();
    // an x32 call; the other architectures have the same calls by other numbers
    p.load(NUMBER);
    p.unless(AT_LEAST, 0x4000_0000, 3);
    p.load(ARCH);
    p.unless(EQUAL, X86_64.arch, 1);
    p.result(errno(ENOSYS));
    for (arch, ioctl) in [(X86_64.arch, 16), (AARCH64.arch, 29)] {
        let mut part = Program::default();
        part.load(NUMBER);
        part.unless(EQUAL, ioctl, 5);
        part.load(arg(1));
        for refused in [0x5412, 0x541c] {
            part.unless(EQUAL, refused, 1);
            part.result(errno(EPERM));
        }
        part.result(ALLOW);
        p.load(ARCH);
        p.unless(EQUAL, arch, part.0.len() as u8);
        p.0.extend(part.0);
    }
    p.result(errno(ENOSYS));
    p.bytes()
}

/// Beside apps() for a helper that is in the world's pid namespace (sandbox/src/helper.rs): no signal to any process, by no way (a descriptor's owner, a limit
/// of another's), and no hand on another process, its memory or when and where it runs. The program cannot tell the caller's own number: it has none of this either,
/// but its own limits.
pub fn alone() -> Vec<u8> {
    // kill, tkill, tgkill, rt_sigqueueinfo, rt_tgsigqueueinfo, ptrace, process_vm_readv, process_vm_writev, setpriority, ioprio_set; of the caller alone (0):
    // prlimit64, sched_setparam, sched_setscheduler, sched_setaffinity, sched_setattr; fcntl, ioctl
    let x86_64 = ([62, 200, 234, 129, 297, 101, 310, 311, 141, 251], [302, 142, 144, 203, 314], 72, 16);
    let aarch64 = ([129, 130, 131, 138, 240, 117, 270, 271, 140, 30], [261, 118, 119, 122, 274], 25, 29);
    let mut p = Program::default();
    for (arch, (refused, own, fcntl, ioctl)) in [(X86_64.arch, x86_64), (AARCH64.arch, aarch64)] {
        let mut part = Program::default();
        part.load(NUMBER);
        // pidfd_send_signal, pidfd_getfd, process_madvise
        for n in refused.iter().chain(&[424, 438, 440]) {
            part.unless(EQUAL, *n, 1);
            part.result(errno(EPERM));
        }
        for call in own {
            part.unless(EQUAL, call, 4);
            part.load(arg(0));
            part.unless(EQUAL, 0, 1);
            part.result(ALLOW);
            part.result(errno(EPERM));
        }
        // F_SETOWN, F_SETSIG, F_SETOWN_EX; FIOSETOWN, SIOCSPGRP
        for (call, wrong) in [(fcntl, &[8, 10, 15][..]), (ioctl, &[0x8901, 0x8902])] {
            part.unless(EQUAL, call, 2 + 2 * wrong.len() as u8);
            part.load(arg(1));
            for w in wrong {
                part.unless(EQUAL, *w, 1);
                part.result(errno(EPERM));
            }
            part.result(ALLOW);
        }
        part.result(ALLOW);
        p.load(ARCH);
        p.unless(EQUAL, arch, part.0.len() as u8);
        p.0.extend(part.0);
    }
    p.result(errno(ENOSYS));
    p.bytes()
}

/// For a render server (render.rs), whose commands are an app's: what is not in RENDER is a call this kernel does not have. MEASURED: the driver is one of those it
/// was measured with. With another, as NVIDIA's, whose needs nobody has measured, the server has what an app has but NEVER.
pub fn render(measured: bool) -> Vec<u8> {
    let mut p = Program::default();
    // an x32 call
    p.load(NUMBER);
    p.unless(AT_LEAST, 0x4000_0000, 1);
    p.result(errno(ENOSYS));
    for c in [&X86_64, &AARCH64] {
        let number = |(x86_64, aarch64): (u32, u32)| if c.arch == X86_64.arch { x86_64 } else { aarch64 };
        let mut part = Program::default();
        part.load(NUMBER);
        if measured {
            part.files(c);
            part.processes(c);
            part.unless(EQUAL, c.socket, 4);
            part.load(arg(0));
            part.unless(EQUAL, 1, 1); // AF_UNIX
            part.result(ALLOW);
            part.result(errno(EAFNOSUPPORT));
            let calls: Vec<u32> = RENDER.iter().map(|(_, x, a)| number((*x, *a))).filter(|n| *n != NONE).collect();
            let last = u8::try_from(calls.len()).expect("at most 255 calls");
            part.0.extend(calls.iter().zip(0..).map(|(n, i)| (EQUAL, last - i, 0, *n)));
            part.result(errno(ENOSYS));
            part.result(ALLOW);
        } else {
            for n in NEVER {
                part.unless(EQUAL, number(n), 1);
                part.result(errno(EPERM));
            }
            part.0.extend(calls(c, true).0);
        }
        p.load(ARCH);
        p.unless(EQUAL, c.arch, u8::try_from(part.0.len()).expect("a part of at most 255 instructions"));
        p.0.extend(part.0);
    }
    p.result(errno(ENOSYS));
    p.bytes()
}

/// An architecture's part, which begins and ends with a decision of its own.
fn calls(c: &Calls, names: bool) -> Program {
    let mut p = Program::default();
    p.load(NUMBER);
    // unshare(CLONE_NEWNET) alone: the zygote takes the network from an app without INTERNET, which every process it forks is refused (jni/appzygote_device.c)
    p.unless(EQUAL, c.refused[0], 4);
    p.load(arg(0));
    p.unless(EQUAL, 0x4000_0000, 1);
    p.result(ALLOW);
    p.result(errno(EPERM));
    for n in c.refused.iter().chain(&REFUSED) {
        p.unless(EQUAL, *n, 1);
        p.result(errno(EPERM));
    }
    p.files(c);
    // clone3, openat2, whose flags and mode are in memory: as an older kernel, callers then take clone and openat
    for n in [435, 437] {
        p.unless(EQUAL, n, 1);
        p.result(errno(ENOSYS));
    }
    p.naming(c.prctl, names);
    p.processes(c);
    // the family of a socket
    p.0.push((EQUAL, 1, 0, c.socket));
    p.result(ALLOW);
    p.load(arg(0));
    for family in [0, 1, 2, 10, 16] {
        p.unless(EQUAL, family, 1);
        p.result(ALLOW);
    }
    p.result(errno(EAFNOSUPPORT));
    p
}

/// Whether this kernel keeps names of anonymous mappings (CONFIG_ANON_VMA_NAME).
pub fn keeps_names() -> bool {
    const PAGE: usize = 1 << 16; // the largest an aarch64 kernel has
    let memory = vec![0u8; 4 * PAGE]; // (a mapping of its own at this size)
    let skip = memory.as_ptr().align_offset(PAGE);
    memory.get(skip..skip + PAGE).is_some_and(|page| rustix::process::set_virtual_memory_region_name(page, Some(c"ahl")).is_ok())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What the program says to a call.
    fn run(program: &[u8], arch: u32, number: u32, args: &[u32]) -> u32 {
        let word = |at: u32| match at {
            NUMBER => number,
            ARCH => arch,
            _ => args.get((at as usize - 16) / 8).copied().unwrap_or(0),
        };
        let (mut a, mut at) = (0, 0);
        loop {
            let i = &program[8 * at..8 * at + 8];
            let (code, k) = (u16::from_ne_bytes([i[0], i[1]]), u32::from_ne_bytes(i[4..].try_into().unwrap()));
            at += 1;
            let yes = match code {
                LOAD => {
                    a = word(k);
                    continue;
                }
                RETURN => return k,
                EQUAL => a == k,
                AT_LEAST => a >= k,
                ANY_BIT => a & k != 0,
                _ => panic!("{code:#x}"),
            };
            at += usize::from(i[if yes { 2 } else { 3 }]);
        }
    }

    #[test]
    fn alone_with_itself() {
        let p = alone();
        let (x, a) = (X86_64.arch, AARCH64.arch);
        for (arch, refused) in [(x, [62, 200, 234, 129, 297, 101, 310, 311, 424]), (a, [129, 130, 131, 138, 240, 117, 270, 271, 424])] {
            for n in refused {
                assert_eq!(run(&p, arch, n, &[]), errno(EPERM), "{arch:#x} {n}");
            }
        }
        for (arch, own, fcntl, ioctl) in [(x, [302, 142, 144, 203, 314], 72, 16), (a, [261, 118, 119, 122, 274], 25, 29)] {
            for n in own {
                assert_eq!((run(&p, arch, n, &[0]), run(&p, arch, n, &[7])), (ALLOW, errno(EPERM)), "{arch:#x} {n}");
            }
            for (c, r) in [(8, errno(EPERM)), (10, errno(EPERM)), (15, errno(EPERM)), (4, ALLOW), (1030, ALLOW)] {
                assert_eq!(run(&p, arch, fcntl, &[0, c]), r);
            }
            assert_eq!((run(&p, arch, ioctl, &[0, 0x8901]), run(&p, arch, ioctl, &[0, 0x5401])), (errno(EPERM), ALLOW));
            assert_eq!((run(&p, arch, 0, &[]), run(&p, arch, 63, &[])), (ALLOW, ALLOW));
        }
        assert_eq!(run(&p, 0x4000_0003, 37, &[]), errno(ENOSYS));
    }

    #[test]
    fn only_names() {
        let (x, a) = (X86_64.arch, AARCH64.arch);
        for (arch, prctl, other) in [(x, 157, 167), (a, 167, 157)] {
            let p = others(false);
            assert_eq!((run(&p, arch, prctl, &[0x5356_4d41]), run(&p, arch, prctl, &[15])), (errno(0), ALLOW));
            assert_eq!((run(&p, arch, other, &[0x5356_4d41]), run(&p, arch, 0, &[])), (ALLOW, ALLOW));
            assert_eq!(run(&others(true), arch, prctl, &[0x5356_4d41]), ALLOW);
        }
        assert_eq!(run(&others(false), 0x4000_0003, 157, &[0x5356_4d41]), ALLOW);
    }

    #[test]
    fn nothing_typed_into_a_terminal() {
        let p = terminal();
        for (arch, ioctl) in [(X86_64.arch, 16), (AARCH64.arch, 29)] {
            for (request, is) in [(0x5412, errno(EPERM)), (0x541c, errno(EPERM)), (0x5401, ALLOW), (0x5413, ALLOW)] {
                assert_eq!(run(&p, arch, ioctl, &[0, request]), is, "{arch:#x} {request:#x}");
            }
            assert_eq!(run(&p, arch, 0, &[0, 0x5412]), ALLOW);
        }
        assert_eq!((run(&p, X86_64.arch, 0x4000_0010, &[0, 0x5412]), run(&p, 0x4000_0003, 54, &[0, 0x5412])), (errno(ENOSYS), errno(ENOSYS)));
    }

    #[test]
    fn of_a_render_server() {
        let (some, any) = (render(true), render(false));
        assert!(some.len() <= 4096 && any.len() <= 4096); // (a pipe's, bwrap::Args::data)
        let (x, a) = (X86_64.arch, AARCH64.arch);
        let number = |name: &str, arch: u32| RENDER.iter().find(|c| c.0 == name).map(|c| if arch == x { c.1 } else { c.2 }).unwrap();
        for arch in [x, a] {
            for (name, ..) in RENDER.iter().filter(|c| arch == x || c.2 != NONE) {
                assert_eq!((run(&some, arch, number(name, arch), &[]), run(&any, arch, number(name, arch), &[])), (ALLOW, ALLOW), "{arch:#x} {name}");
            }
            for (x86_64, aarch64) in NEVER {
                let n = if arch == x { x86_64 } else { aarch64 };
                assert_eq!((run(&some, arch, n, &[]), run(&any, arch, n, &[])), (errno(ENOSYS), errno(EPERM)), "{arch:#x} {n}");
            }
            for n in REFUSED {
                assert_eq!((run(&some, arch, n, &[]), run(&any, arch, n, &[])), (errno(ENOSYS), errno(EPERM)), "{arch:#x} {n}");
            }
            // clone3, which the C library then does without
            assert_eq!((run(&some, arch, 435, &[]), run(&any, arch, 435, &[])), (errno(ENOSYS), errno(ENOSYS)));
        }
        for (arch, unshare, clone, socket, chmod) in [(x, 272, 56, 41, 91), (a, 97, 220, 198, 52)] {
            assert_eq!(run(&some, arch, unshare, &[0x1000_0000]), errno(ENOSYS));
            assert_eq!((run(&some, arch, clone, &[0x3d_0f00]), run(&some, arch, clone, &[0x1000_0000])), (ALLOW, errno(EPERM)));
            assert_eq!((run(&some, arch, socket, &[1]), run(&some, arch, socket, &[16])), (ALLOW, errno(EAFNOSUPPORT)));
            assert_eq!((run(&some, arch, chmod, &[0, 0o755]), run(&some, arch, chmod, &[0, 0o4755])), (ALLOW, errno(EPERM)));
        }
        assert_eq!((run(&some, x, 0x4000_0000, &[]), run(&any, x, 0x4000_0000, &[])), (errno(ENOSYS), errno(ENOSYS)));
        assert_eq!((run(&some, 0x4000_0003, 1, &[]), run(&any, 0x4000_0003, 1, &[])), (errno(ENOSYS), errno(ENOSYS)));
    }

    #[test]
    fn decisions() {
        let p = apps(false);
        let (x, a) = (X86_64.arch, AARCH64.arch);
        let cases: &[(u32, u32, &[u32], u32)] = &[
            (x, 0, &[], ALLOW),
            (x, 165, &[], errno(EPERM)),
            (x, 272, &[0x4000_0000], ALLOW),
            (x, 272, &[0x4002_0000], errno(EPERM)),
            (x, 272, &[0x1000_0000], errno(EPERM)),
            (x, 272, &[], errno(EPERM)),
            (a, 97, &[0x4000_0000], ALLOW),
            (a, 97, &[0x2_0000], errno(EPERM)),
            (x, 428, &[], errno(EPERM)),
            (x, 425, &[], errno(EPERM)),
            (a, 426, &[], errno(EPERM)),
            (a, 427, &[], errno(EPERM)),
            (x, 435, &[], errno(ENOSYS)),
            (x, 437, &[], errno(ENOSYS)),
            (x, 157, &[0x5356_4d41], errno(0)),
            (x, 157, &[15], ALLOW),
            (x, 56, &[0x1000_0000], errno(EPERM)),
            (x, 56, &[0x3d_0f00], ALLOW),
            (x, 41, &[2], ALLOW),
            (x, 41, &[40], errno(EAFNOSUPPORT)),
            (x, 90, &[0, 0o4755], errno(EPERM)),
            (x, 90, &[0, 0o755], ALLOW),
            (x, 257, &[0, 0, 0x40, 0o4755], errno(EPERM)),
            (x, 257, &[0, 0, 0, 0o4755], ALLOW),
            (x, 2, &[0, 0x41, 0o2644], errno(EPERM)),
            (x, 0x4000_0000, &[], errno(ENOSYS)),
            (a, 40, &[], errno(EPERM)),
            (a, 220, &[0x2_0000], errno(EPERM)),
            (a, 198, &[40], errno(EAFNOSUPPORT)),
            (a, 198, &[1], ALLOW),
            (a, 56, &[0, 0, 0x40, 0o4755], errno(EPERM)),
            (a, 63, &[], ALLOW),
            (0x4000_0003, 1, &[], errno(ENOSYS)),
        ];
        for (arch, number, args, is) in cases {
            assert_eq!(run(&p, *arch, *number, args), *is, "{arch:#x} {number} {args:x?}");
        }
        assert_eq!(run(&apps(true), x, 157, &[0x5356_4d41]), ALLOW);
    }
}
