//! testconfined serve|here|landlock: what a program can do to another process, whose number is on the standard input; a line per way: NAME ok, or the error.
//!   serve     as ahl_midi in the helper's sandbox (part hostbox): what it cannot, then the thread it asks real time for
//!   here      the same without a sandbox: that the ways are ones
//!   landlock  a signal after pw::alone, without a filter
#![allow(unsafe_code)]

use std::io::{BufRead, Error, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd};
use std::os::unix::net::UnixStream;

fn say(name: &str, r: i64) {
    match r {
        0.. => println!("{name} ok"),
        _ => println!("{name} {}", Error::last_os_error()),
    }
}

/// Landlock's version in this kernel; signals from 6 on.
fn abi_of_landlock() -> i64 {
    // SAFETY: asks (LANDLOCK_CREATE_RULESET_VERSION), points at nothing
    unsafe { libc::syscall(libc::SYS_landlock_create_ruleset, std::ptr::null::<u8>(), 0usize, 1) }
}

fn main() {
    let mode = std::env::args().nth(1).unwrap_or_default();
    let mut line = String::new();
    std::io::stdin().lock().read_line(&mut line).expect("a number");
    let other: i32 = line.trim().parse().expect("a number");
    if mode == "landlock" {
        // SAFETY: numbers alone (as every sandbox of AHL's has it, else Landlock refuses)
        let set = unsafe { libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) };
        assert_eq!(set, 0);
        println!("abi {} {}", abi_of_landlock(), pw::alone());
        // SAFETY: signal 0 only asks
        say("kill", unsafe { libc::kill(other, 0) }.into());
        // SAFETY: as above
        return say("own", unsafe { libc::kill(std::process::id() as i32, 0) }.into());
    }
    let (socket, mut peer) = UnixStream::pair().expect("a socket pair");
    let mut word = [0u8; 8];
    let own = libc::iovec { iov_base: word.as_mut_ptr().cast(), iov_len: 8 };
    let theirs = libc::iovec { iov_base: (&raw const word).cast_mut().cast(), iov_len: 8 };
    let limit = libc::rlimit64 { rlim_cur: 1 << 20, rlim_max: 1 << 20 };
    let mut info = [0u8; 128]; // siginfo_t
    info[8..12].copy_from_slice(&(-1i32).to_ne_bytes()); // SI_QUEUE
                                                         // SAFETY: signals that only ask (0) or are ignored (SIGURG); a process of the test's own; what is pointed at is there for the calls
    unsafe {
        say("kill", libc::kill(other, 0).into());
        say("tkill", libc::syscall(libc::SYS_tkill, other, 0));
        say("tgkill", libc::syscall(libc::SYS_tgkill, other, other, 0));
        say("sigqueue", libc::syscall(libc::SYS_rt_sigqueueinfo, other, libc::SIGURG, info.as_ptr()));
        say("tgsigqueue", libc::syscall(libc::SYS_rt_tgsigqueueinfo, other, other, libc::SIGURG, info.as_ptr()));
        let fd = libc::syscall(libc::SYS_pidfd_open, other, 0);
        say("pidfd", if fd < 0 { fd } else { libc::syscall(libc::SYS_pidfd_send_signal, fd, 0, 0, 0) });
        say("owner", libc::fcntl(socket.as_raw_fd(), libc::F_SETOWN, other).into());
        say("limit", libc::prlimit64(other, libc::RLIMIT_CORE, &limit, std::ptr::null_mut()).into());
        // (it may have nothing at this address: it was looked into then)
        let r = libc::process_vm_readv(other, &own, 1, &theirs, 1, 0) as i64;
        say("read", if r < 0 && Error::last_os_error().raw_os_error() == Some(libc::EFAULT) { 0 } else { r });
        say("trace", libc::ptrace(0x4206, other, 0, 0)); // PTRACE_SEIZE
    }
    for f in ["cmdline", "environ", "mem"] {
        match std::fs::File::open(format!("/proc/{other}/{f}")) {
            Ok(_) => println!("{f} ok"),
            Err(e) => println!("{f} {e}"),
        }
    }
    println!("landlock {}", abi_of_landlock() < 6 || pw::alone());
    println!("processes {}", std::fs::read_dir("/proc").map_or(0, |d| d.flatten().filter(|e| e.file_name().as_encoded_bytes()[0].is_ascii_digit()).count()));
    let _ = peer.write_all(b"x");
    if let Some(fd) = std::env::var("AHL_REALTIME_FD").ok().and_then(|f| f.parse().ok()) {
        // SAFETY: made for this program
        let mut ask = unsafe { std::fs::File::from_raw_fd(fd) };
        // SAFETY: no arguments
        let own = unsafe { libc::gettid() };
        for t in [own, other] {
            let mut b = [0; 200];
            let n = ask.write_all(&t.to_ne_bytes()).and_then(|()| ask.read(&mut b)).unwrap_or(0);
            println!("real time {t} {}", String::from_utf8_lossy(&b[..n]));
        }
    }
}
