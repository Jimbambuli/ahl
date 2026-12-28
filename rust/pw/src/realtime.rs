//! Real time for the thread the cycles run on. PipeWire's module-rt takes it where the user's limits allow it. Else the desktop gives it (rtkit, by the
//! Realtime portal), asked for by ahl_realtime outside the helper's sandbox at the other end of a socket (AHL_REALTIME_FD, ahl sandbox helper):
//! the sandbox has no bus, and its thread's number is another one outside.
//!
//! Asked once for a thread when a sound starts; refused, or taken back since (rtkit does so when a thread starves the machine), again when a
//! sound starts AGAIN later. Without real time all works the same, with gaps while the CPUs are overloaded.
#![allow(unsafe_code)]

use rustix::event::{poll, PollFd, PollFlags, Timespec};
use rustix::net::{recv, send, RecvFlags, SendFlags};
use rustix::process::{getrlimit, setrlimit, Resource, Rlimit};
use std::os::fd::{AsFd, BorrowedFd, FromRawFd, OwnedFd};
use std::time::{Duration, Instant};

const AGAIN: Duration = Duration::from_secs(600);
/// The first cycle has been by then.
const SOON: Duration = Duration::from_millis(200);
/// What rtkit gives a thread at most without a pause (RTTimeUSecMax), µs; it wants to see the limit.
const WITHOUT_PAUSE: u64 = 200_000;

pub struct Realtime {
    name: &'static str,
    /// none: nobody to ask
    helper: Option<OwnedFd>,
    look: Option<Instant>,
    /// the last thread asked for, and when
    asked: Option<(i32, Instant)>,
    /// what was said last
    granted: Option<bool>,
}

impl Realtime {
    pub fn new(name: &'static str) -> Realtime {
        let fd = std::env::var("AHL_REALTIME_FD").ok().and_then(|f| f.parse().ok()).filter(|f| *f > 2);
        // SAFETY: who started the program made this descriptor for it and names it to nobody else
        let helper = fd.map(|f| unsafe { OwnedFd::from_raw_fd(f) }).filter(|f| rustix::io::fcntl_setfd(f, rustix::io::FdFlags::CLOEXEC).is_ok());
        Realtime { name, helper, look: None, asked: None, granted: None }
    }

    /// The graph runs a stream or a filter from now on.
    pub fn starts(&mut self) {
        self.look.get_or_insert(Instant::now() + SOON);
    }

    /// When turn wants to be called.
    pub fn end(&self) -> Option<Instant> {
        self.look
    }

    /// The descriptor an answer comes on.
    pub fn fd(&self) -> Option<BorrowedFd<'_>> {
        self.helper.as_ref().filter(|_| self.asked.is_some()).map(|h| h.as_fd())
    }

    /// THREAD: the one the cycles run on, if there was one (Stream::thread).
    pub fn turn(&mut self, thread: Option<i32>) {
        self.answers();
        if self.look.is_none_or(|l| l > Instant::now()) {
            return;
        }
        self.look = None;
        let Some(thread) = thread else { return }; // (the sound was short: the next one looks)
        if has(thread) {
            return self.say(true, "");
        }
        if self.asked.is_some_and(|(t, when)| t == thread && when.elapsed() < AGAIN) {
            return;
        }
        let Some(h) = &self.helper else { return self.say(false, "nobody to ask") };
        let own = getrlimit(Resource::Rttime).maximum.map_or(WITHOUT_PAUSE, |m| m.min(WITHOUT_PAUSE));
        let limited = setrlimit(Resource::Rttime, Rlimit { current: Some(own), maximum: Some(own) });
        if limited.is_ok() && send(h, &thread.to_ne_bytes(), SendFlags::NOSIGNAL | SendFlags::DONTWAIT).is_ok() {
            self.asked = Some((thread, Instant::now()));
        } else {
            self.helper = None;
            self.say(false, "nobody to ask");
        }
    }

    fn answers(&mut self) {
        let Some(h) = &self.helper else { return };
        let mut fds = [PollFd::new(h, PollFlags::IN)];
        if !poll(&mut fds, Some(&Timespec { tv_sec: 0, tv_nsec: 0 })).is_ok_and(|n| n > 0) {
            return;
        }
        let mut b = [0; 160];
        match recv(h, &mut b[..], RecvFlags::DONTWAIT) {
            Ok((n, _)) if n > 0 => {
                let why = String::from_utf8_lossy(&b[..n]).trim().replace('\n', " ");
                self.say(why == "granted", &why);
            }
            _ => self.helper = None,
        }
    }

    fn say(&mut self, granted: bool, why: &str) {
        if self.granted.replace(granted) == Some(granted) {
            return;
        }
        match granted {
            true => eprintln!("{}: real time: granted", self.name),
            false => eprintln!("{}: real time: refused ({why}); asked again when a sound starts, after {} s at the earliest", self.name, AGAIN.as_secs()),
        }
    }
}

/// Has the thread of this process real time (SCHED_FIFO or SCHED_RR)?
fn has(thread: i32) -> bool {
    let stat = std::fs::read_to_string(format!("/proc/self/task/{thread}/stat")).unwrap_or_default();
    matches!(policy(&stat), Some(1 | 2))
}

/// The policy in a thread's stat (proc_pid_stat(5): the 41st field; the second is a name in brackets, of any characters).
fn policy(stat: &str) -> Option<u32> {
    stat.rsplit_once(')')?.1.split_whitespace().nth(41 - 3)?.parse().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn policies() {
        let own = std::fs::read_to_string("/proc/self/stat").unwrap();
        assert_eq!(policy(&own), Some(0));
        let fields: Vec<String> = (4..=52).map(|n| n.to_string()).collect();
        assert_eq!(policy(&format!("7 (a) b) S {}", fields.join(" "))), Some(41));
        assert_eq!(policy("7 (x) S 1 2"), None);
        assert!(!has(1 << 30));
    }

    #[test]
    fn asked_once() {
        let (own, other) =
            rustix::net::socketpair(rustix::net::AddressFamily::UNIX, rustix::net::SocketType::SEQPACKET, rustix::net::SocketFlags::CLOEXEC, None).unwrap();
        let mut r = Realtime { name: "test", helper: Some(own), look: None, asked: None, granted: None };
        let me = rustix::thread::gettid().as_raw_nonzero().get();
        let sound = |r: &mut Realtime, t| {
            r.starts();
            std::thread::sleep(r.end().unwrap().saturating_duration_since(Instant::now()));
            r.turn(t);
            assert_eq!(r.end(), None);
        };
        let mut b = [0; 8];
        let mut told = || recv(&other, &mut b[..], RecvFlags::DONTWAIT).ok().map(|(n, _)| n);
        sound(&mut r, None);
        assert_eq!(told(), None);
        sound(&mut r, Some(me));
        assert_eq!(told(), Some(4));
        sound(&mut r, Some(me));
        assert_eq!(told(), None);
        send(&other, b"granted", SendFlags::empty()).unwrap();
        r.turn(None);
        assert_eq!(r.granted, Some(true));
        drop(other);
        r.turn(None);
        assert!(r.fd().is_none());
    }
}
