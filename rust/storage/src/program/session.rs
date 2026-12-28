//! MediaProvider's session: its socket and what waits for room in it, how far its start is, its numbers of the names above the mounts.

use crate::fuse::{request, Op};
use crate::names::Pin;
use rustix::io::Errno;
use rustix::net::{send, SendFlags};
use std::collections::VecDeque;
use std::os::fd::OwnedFd;
use std::time::Instant;

/// How far the session is.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Phase {
    /// INIT, then the names above the mounts: so many answers are still to come
    Starting(u32),
    Serving,
}

pub struct Session {
    pub socket: OwnedFd,
    /// the broker's connection, which ends with it
    pub client: u64,
    pub since: Instant,
    pub phase: Phase,
    waiting: VecDeque<Vec<u8>>,
    pins: [Option<u64>; Pin::ALL.len()],
}

/// What MediaProvider gets back: nobody needs it, or nobody waits for it any more.
#[derive(Default, PartialEq, Eq, Debug)]
pub struct Back {
    /// its numbers, and how often it named each
    pub nodes: Vec<(u64, u64)>,
    /// open files and directories (true)
    pub files: Vec<(u64, bool)>,
}

impl Session {
    pub fn new(socket: OwnedFd, client: u64) -> Session {
        // (the root is 1 to everyone)
        Session { socket, client, since: Instant::now(), phase: Phase::Starting(0), waiting: VecDeque::new(), pins: [Some(1), None, None, None, None] }
    }

    pub fn pin(&self, p: Pin) -> Option<u64> {
        self.pins[p as usize]
    }

    /// MediaProvider has named P by the number FAR; what it gets back for that: one name of each is enough.
    pub fn pinned(&mut self, p: Pin, far: u64) -> Option<(u64, u64)> {
        let old = self.pins[p as usize].replace(far);
        old.map(|o| (o, 1))
    }

    /// Sends a message, or keeps it until there is room; whether there is now one to wait for.
    pub fn send(&mut self, b: &[u8]) -> bool {
        if self.waiting.is_empty() && self.try_send(b) {
            return false;
        }
        self.waiting.push_back(b.to_vec());
        self.waiting.len() == 1
    }

    /// There is room again; whether nothing waits any more.
    pub fn send_waiting(&mut self) -> bool {
        while let Some(b) = self.waiting.pop_front() {
            if !self.try_send(&b) {
                self.waiting.push_front(b);
                return false;
            }
        }
        true
    }

    /// (another error is the session's end, which a read tells)
    fn try_send(&self, b: &[u8]) -> bool {
        !matches!(send(&self.socket, b, SendFlags::NOSIGNAL | SendFlags::DONTWAIT), Err(Errno::AGAIN | Errno::NOBUFS | Errno::INTR))
    }

    pub fn give_back(&mut self, back: &Back, mut unique: impl FnMut() -> u64) -> bool {
        let mut wait = false;
        for (far, count) in back.nodes.iter().filter(|(far, count)| *far > 1 && *count > 0) {
            wait |= self.send(&request(Op::Forget, 0, *far, &count.to_ne_bytes()));
        }
        for (far, directory) in &back.files {
            let mut release = [0; 24];
            release[..8].copy_from_slice(&far.to_ne_bytes());
            // (its answer is nobody's)
            wait |= self.send(&request(if *directory { Op::ReleaseDir } else { Op::Release }, unique(), 1, &release));
        }
        wait
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fuse::{get32, get64};
    use rustix::net::{recv, socketpair, AddressFamily, RecvFlags, SocketFlags, SocketType};

    #[test]
    fn what_has_no_room_waits_in_its_order() {
        let (a, b) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).unwrap();
        let mut s = Session::new(a, 1);
        let big = |i: u32| [&i.to_ne_bytes()[..], &[0; 60_000]].concat();
        let began: Vec<bool> = (0..20).map(|i| s.send(&big(i))).collect();
        assert_eq!(began.iter().filter(|w| **w).count(), 1);
        let mut buffer = vec![0; 100_000];
        for i in 0..20 {
            let (n, _) = recv(&b, &mut buffer[..], RecvFlags::DONTWAIT).unwrap();
            assert_eq!((n, get32(&buffer, 0)), (60_004, i));
            s.send_waiting();
        }
        assert!(s.send_waiting());
    }

    #[test]
    fn what_it_gets_back() {
        let (a, b) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).unwrap();
        let mut s = Session::new(a, 1);
        assert_eq!((s.pin(Pin::Root), s.pin(Pin::Data)), (Some(1), None));
        assert_eq!(
            (s.pinned(Pin::Data, 50), s.pinned(Pin::Data, 50), s.pinned(Pin::Data, 60), s.pin(Pin::Data)),
            (None, Some((50, 1)), Some((50, 1)), Some(60))
        );
        s.give_back(&Back { nodes: vec![(1, 5), (70, 0), (70, 3)], files: vec![(8, true)] }, || 99);
        let mut buffer = [0; 100];
        let mut next = || recv(&b, &mut buffer[..], RecvFlags::DONTWAIT).map(|_| (get32(&buffer, 4), get64(&buffer, 16), get64(&buffer, 40)));
        assert_eq!((next(), next()), (Ok((2, 70, 3)), Ok((29, 1, 8))));
        assert!(next().is_err());
    }
}
