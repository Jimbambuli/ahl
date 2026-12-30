//! The system call filters: the apps' (which calls come here) and this program's own.

type Instruction = (u16, u8, u8, u32);

const LOAD: u16 = 0x20;
const EQUAL: u16 = 0x15;
const ANY_BIT: u16 = 0x45;
const RETURN: u16 = 0x06;
const ALLOW: u32 = 0x7fff_0000;
const COMES_HERE: u32 = 0x7fc0_0000; // SECCOMP_RET_USER_NOTIF
const NUMBER: u32 = 0;
const ARCH: u32 = 4;
/// The lower half of an argument (little endian); an int is all in it.
const fn arg(n: u32) -> u32 {
    16 + 8 * n
}
const fn errno(e: u32) -> u32 {
    0x0005_0000 | e
}
const EPERM: u32 = 1;
const EOPNOTSUPP: u32 = 95;
/// MSG_FASTOPEN, a connection that begins with sendto() or sendmsg(). As where the system has it switched off: the caller then connects.
const FAST_OPEN: u32 = 0x2000_0000;

/// The numbers of the system calls. Every program of an app's sandbox makes them in the computer's own architecture (translated code through the translator).
pub struct Calls {
    pub socket: u32,
    pub connect: u32,
    pub bind: u32,
    pub listen: u32,
    pub sendto: u32,
    pub sendmsg: u32,
    sendmmsg: u32,
    ioctl: u32,
    openat: u32,
    arch: u32,
    own: &'static [u32],
}

#[cfg(target_arch = "x86_64")]
#[rustfmt::skip]
pub const CALLS: Calls = Calls {
    socket: 41, connect: 42, bind: 49, listen: 50, sendto: 44, sendmsg: 46, sendmmsg: 307, ioctl: 16, openat: 257,
    arch: 0xc000_003e,
    // read, write, close, poll, mmap, mprotect, munmap, brk, rt_sigaction, rt_sigprocmask, rt_sigreturn, writev, mremap, madvise, connect, accept4, sendto, recvfrom,
    // sendmsg, recvmsg, bind, listen, setsockopt, getsockopt, exit, exit_group, fcntl, gettid, getpid, tgkill, futex, sigaltstack, clock_gettime, restart_syscall,
    // getrandom, epoll_wait, epoll_ctl, epoll_pwait, epoll_pwait2, pidfd_open, pidfd_getfd, process_vm_readv
    own: &[0, 1, 3, 7, 9, 10, 11, 12, 13, 14, 15, 20, 25, 28, 42, 288, 44, 45, 46, 47, 49, 50, 54, 55, 60, 231, 72, 186, 39, 234, 202, 131, 228, 219, 318, 232, 233, 281, 441, 434, 438, 310],
};
#[cfg(target_arch = "aarch64")]
#[rustfmt::skip]
pub const CALLS: Calls = Calls {
    socket: 198, connect: 203, bind: 200, listen: 201, sendto: 206, sendmsg: 211, sendmmsg: 269, ioctl: 29, openat: 56,
    arch: 0xc000_00b7,
    // (as above; ppoll for poll, no epoll_wait)
    own: &[63, 64, 57, 73, 222, 226, 215, 214, 134, 135, 139, 66, 216, 233, 203, 242, 206, 207, 211, 212, 200, 201, 208, 209, 93, 94, 25, 178, 172, 131, 98, 132, 113, 128, 278, 21, 22, 441, 434, 438, 270],
};

fn bytes(p: &[Instruction]) -> Vec<u8> {
    p.iter().flat_map(|(code, yes, no, k)| [&code.to_ne_bytes()[..], &[*yes, *no], &k.to_ne_bytes()].concat()).collect()
}

/// What call NUMBER gets; BODY ends with a decision.
fn on(p: &mut Vec<Instruction>, number: u32, body: &[Instruction]) {
    p.push((EQUAL, 0, body.len() as u8, number));
    p.extend(body);
}

/// An app's. Here come: a socket of the internet's families, and the kernel's list of the networks (NETLINK_ROUTE); connect, bind and listen; sendto and sendmsg with an address.
/// The other architectures are refused by the sandbox' own filter (sandbox/src/filter.rs).
#[rustfmt::skip]
pub fn apps() -> Vec<u8> {
    let c = CALLS;
    let mut p = vec![(LOAD, 0, 0, NUMBER)];
    on(&mut p, c.socket, &[
        (LOAD, 0, 0, arg(0)),
        (EQUAL, 5, 0, 2),
        (EQUAL, 4, 0, 10),
        (EQUAL, 0, 2, 16),
        (LOAD, 0, 0, arg(2)),
        (EQUAL, 1, 0, 0),
        (RETURN, 0, 0, ALLOW),
        (RETURN, 0, 0, COMES_HERE),
    ]);
    for n in [c.connect, c.bind, c.listen] {
        on(&mut p, n, &[(RETURN, 0, 0, COMES_HERE)]);
    }
    on(&mut p, c.sendto, &[
        (LOAD, 0, 0, arg(3)),
        (ANY_BIT, 0, 1, FAST_OPEN),
        (RETURN, 0, 0, errno(EOPNOTSUPP)),
        (LOAD, 0, 0, arg(4)),
        (EQUAL, 0, 3, 0),
        (LOAD, 0, 0, arg(4) + 4),
        (EQUAL, 0, 1, 0),
        (RETURN, 0, 0, ALLOW),
        (RETURN, 0, 0, COMES_HERE),
    ]);
    // (sendmsg: with the bit of jni/appnet.h, above its flags, it has an address)
    on(&mut p, c.sendmsg, &[
        (LOAD, 0, 0, arg(2)),
        (ANY_BIT, 0, 1, FAST_OPEN),
        (RETURN, 0, 0, errno(EOPNOTSUPP)),
        (LOAD, 0, 0, arg(2) + 4),
        (EQUAL, 0, 1, 1),
        (RETURN, 0, 0, COMES_HERE),
        (RETURN, 0, 0, ALLOW),
    ]);
    on(&mut p, c.sendmmsg, &[(LOAD, 0, 0, arg(3)), (ANY_BIT, 0, 1, FAST_OPEN), (RETURN, 0, 0, errno(EOPNOTSUPP)), (RETURN, 0, 0, ALLOW)]);
    p.push((RETURN, 0, 0, ALLOW));
    bytes(&p)
}

/// This program's once it serves: no file, no program, no process; sockets of the families it makes for the apps, and the ioctls of a filter's listener.
/// FILES: it has to read /proc (caller.rs).
pub fn own(files: bool) -> Vec<u8> {
    let c = CALLS;
    let mut p = vec![(LOAD, 0, 0, ARCH), (EQUAL, 1, 0, c.arch), (RETURN, 0, 0, errno(EPERM)), (LOAD, 0, 0, NUMBER)];
    for n in c.own {
        on(&mut p, *n, &[(RETURN, 0, 0, ALLOW)]);
    }
    let of = |argument: u32, values: &[u32]| -> Vec<Instruction> {
        let mut b = vec![(LOAD, 0, 0, arg(argument))];
        b.extend(values.iter().zip((1..=values.len() as u8).rev()).map(|(v, on)| (EQUAL, on, 0, *v)));
        b.extend([(RETURN, 0, 0, errno(EPERM)), (RETURN, 0, 0, ALLOW)]);
        b
    };
    on(&mut p, c.socket, &of(0, &[2, 10, 16]));
    on(&mut p, c.ioctl, &of(1, &[0xc050_2100, 0xc018_2101, 0x4008_2102, 0x4018_2103]));
    if files {
        // (to read alone: no O_WRONLY, O_RDWR, O_CREAT)
        on(&mut p, c.openat, &[(LOAD, 0, 0, arg(2)), (ANY_BIT, 0, 1, 0o103), (RETURN, 0, 0, errno(EPERM)), (RETURN, 0, 0, ALLOW)]);
    }
    p.push((RETURN, 0, 0, errno(EPERM)));
    bytes(&p)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What the program says to a call.
    fn run(program: &[u8], number: u32, args: &[u64]) -> u32 {
        let word = |at: u32| match at {
            NUMBER => number,
            ARCH => CALLS.arch,
            _ => (args.get((at as usize - 16) / 8).copied().unwrap_or(0) >> (8 * (at % 8))) as u32,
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
                _ => a & k != 0,
            };
            at += usize::from(i[if yes { 2 } else { 3 }]);
        }
    }

    #[test]
    fn what_comes_here() {
        let (p, c) = (apps(), CALLS);
        for (n, args) in [
            (c.socket, &[2, 1, 0][..]),
            (c.socket, &[10, 2, 17]),
            (c.socket, &[16, 3, 0]),
            (c.connect, &[3, 4, 5]),
            (c.bind, &[]),
            (c.listen, &[]),
            (c.sendto, &[1, 2, 3, 0, 8, 16]),
            (c.sendto, &[1, 2, 3, 0, 1 << 32, 16]),
            (c.sendmsg, &[1, 2, 1 << 32 | 0x4000]),
        ] {
            assert_eq!(run(&p, n, args), COMES_HERE, "{n} {args:?}");
        }
        for (n, args) in
            [(c.socket, &[1, 1, 0][..]), (c.socket, &[16, 3, 15]), (c.sendto, &[1, 2, 3, 0x4000, 0, 0]), (c.sendmsg, &[1, 2, 0x4000]), (c.openat, &[])]
        {
            assert_eq!(run(&p, n, args), ALLOW, "{n} {args:?}");
        }
        for (n, args) in [(c.sendto, &[1, 2, 3, 0x2000_0000, 8][..]), (c.sendmsg, &[1, 2, 0x2000_4000]), (c.sendmmsg, &[1, 2, 3, 0x2000_0000])] {
            assert_eq!(run(&p, n, args), errno(EOPNOTSUPP), "{n} {args:?}");
        }
    }

    #[test]
    fn what_this_program_may() {
        let c = CALLS;
        for files in [false, true] {
            let p = own(files);
            assert!(c.own.iter().all(|n| run(&p, *n, &[]) == ALLOW));
            for (n, args, may) in [
                (c.socket, &[2][..], true),
                (c.socket, &[16], true),
                (c.socket, &[1], false),
                (c.ioctl, &[0, 0xc050_2100], true),
                (c.ioctl, &[0, 0x4018_2103], true),
                (c.ioctl, &[0, 0x5412], false),
                (c.openat, &[0, 0, 0o200_0000], files),
                (c.openat, &[0, 0, 0o101], false),
                (59, &[], false),
            ] {
                assert_eq!(run(&p, n, args) == ALLOW, may, "{n} {args:?}");
            }
        }
    }
}
