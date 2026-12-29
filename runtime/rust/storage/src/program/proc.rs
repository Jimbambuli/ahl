//! What /proc says of processes and threads.

use rustix::event::{poll, PollFd, PollFlags, Timespec};
use rustix::fs::{open, Mode, OFlags};
use rustix::io::{read, Errno};
use rustix::process::{pidfd_open, Pid, PidfdFlags};
use std::os::fd::{AsFd, OwnedFd};

fn small_file(path: &str, buffer: &mut [u8]) -> Option<usize> {
    let f = open(path, OFlags::RDONLY | OFlags::CLOEXEC, Mode::empty()).ok()?;
    read(&f, buffer).ok().filter(|n| *n > 0)
}

pub struct Thread {
    pub process: i32,
    pub parent: i32,
    /// its number in its own pid namespace
    pub inner: u32,
    /// a SIGKILL has come to it that it has not died of yet
    pub killed: bool,
}

/// None: there is no such thread.
pub fn thread(tid: u32) -> Option<Thread> {
    let mut b = [0; 4096];
    let n = small_file(&format!("/proc/{tid}/status"), &mut b)?;
    status(&b[..n])
}

fn status(b: &[u8]) -> Option<Thread> {
    let (mut process, mut parent, mut inner, mut killed) = (None, None, None, false);
    for line in b.split(|c| *c == b'\n') {
        // (the name, which the process chooses, is one line: a line feed in it is escaped)
        let Some((key, value)) = std::str::from_utf8(line).ok().and_then(|l| l.split_once(':')) else { continue };
        let last = value.split_ascii_whitespace().last();
        match key {
            "Tgid" => process = last.and_then(|v| v.parse().ok()),
            "PPid" => parent = last.and_then(|v| v.parse().ok()),
            "NSpid" => inner = last.and_then(|v| v.parse().ok()),
            "SigPnd" | "ShdPnd" => killed |= last.and_then(|v| u64::from_str_radix(v, 16).ok()).is_some_and(|s| s & (1 << 8) != 0),
            _ => {}
        }
    }
    Some(Thread { process: process?, parent: parent?, inner: inner?, killed })
}

/// The state's letter and the parent of /proc/PID/stat or /proc/PID/task/TID/stat; none: gone.
pub fn stat(path: &str) -> Option<(u8, i32)> {
    let mut b = [0; 512];
    let n = small_file(path, &mut b)?;
    stat_line(&b[..n])
}

fn stat_line(b: &[u8]) -> Option<(u8, i32)> {
    // (the name in parentheses may have any of them itself)
    let rest = &b[b.iter().rposition(|c| *c == b')')? + 1..];
    let mut fields = std::str::from_utf8(rest).ok()?.split_ascii_whitespace();
    Some((*fields.next()?.as_bytes().first()?, fields.next()?.parse().ok()?))
}

/// Whether the process PID, a child, is stopped.
pub fn is_stopped(pid: i32) -> bool {
    stat(&format!("/proc/{pid}/stat")).is_some_and(|(state, _)| matches!(state, b'T' | b't'))
}

pub fn pidfd(pid: i32) -> rustix::io::Result<OwnedFd> {
    pidfd_open(Pid::from_raw(pid).ok_or(Errno::SRCH)?, PidfdFlags::empty())
}

/// Whether the process of a pidfd has ended.
pub fn gone(pidfd: impl AsFd) -> bool {
    let mut p = [PollFd::new(&pidfd, PollFlags::IN)];
    poll(&mut p, Some(&Timespec { tv_sec: 0, tv_nsec: 0 })) != Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_status() {
        let text = b"Name:\tx\\nTgid:\t1\nState:\tS\nTgid:\t70\nPid:\t71\nPPid:\t69\nNSpid:\t71\t5\nSigPnd:\t0000000000000000\nShdPnd:\t0000000000000100\n";
        let t = status(text).unwrap();
        assert!((t.process, t.parent, t.inner, t.killed) == (70, 69, 5, true));
        assert!(!status(b"Tgid:\t1\nPPid:\t1\nNSpid:\t1\nSigPnd:\tfffffffffffffeff\n").unwrap().killed);
        assert!(status(b"Tgid:\t70\n").is_none() && status(b"Tgid:\tx\nPPid:\t1\nNSpid:\t1\n").is_none() && status(b"\xff:\n:").is_none());
    }

    #[test]
    fn a_stat() {
        assert_eq!(stat_line(b"7 (a) S 9 (b) T 12 7 7"), Some((b'T', 12)));
        assert!(stat_line(b"7 (a").is_none() && stat_line(b"7 (a)").is_none() && stat_line(b"7 (a) S x").is_none());
    }

    #[test]
    fn this_one_and_an_ended_one() {
        let me = std::process::id();
        let t = thread(me).unwrap();
        assert!(t.process == me as i32 && !t.killed && !is_stopped(me as i32) && !gone(pidfd(me as i32).unwrap()));
        let mut child = std::process::Command::new("true").spawn().unwrap();
        let fd = pidfd(child.id() as i32).unwrap();
        child.wait().unwrap();
        assert!(gone(fd) && thread(child.id()).is_none() && pidfd(0).is_err());
    }
}
