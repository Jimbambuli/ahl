//! The loop: the one thread that waits for everything and owns all state. epoll, not wait::any: a world has a descriptor per app and per process of
//! the system's packages here, and most calls are one short question.

use crate::callers::Processes;
use crate::data::{CachedReads, Done, Threads, MOUNT_JOBS};
use crate::fuse::{self, Me, Name};
use crate::hold::{Hold, Round};
use crate::mount::{Mount, Sandbox};
use crate::relay::{Call, Parked};
use crate::session::{Phase, Session};
use crate::{proc, say};
use base::inbox::{inbox, Inbox};
use base::{message, About, Failed, Result};
use rustix::event::{epoll, Timespec};
use rustix::fs::{fcntl_setfl, stat, Mode, OFlags};
use rustix::io::Errno;
use rustix::net::{accept_with, bind, listen, send, shutdown, socket_with, AddressFamily, SendFlags, Shutdown, SocketAddrUnix, SocketFlags, SocketType};
use rustix::process::{getgid, getrlimit, getuid, umask, Resource};
use std::collections::HashMap;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::path::Path;
use std::sync::atomic::Ordering::SeqCst;
use std::time::{Duration, Instant};
use storage::{answer, kernel, Message, Owner, MESSAGE_MAX};

const MOUNTS_MAX: usize = 1024;
const CLIENTS_MAX: usize = 64;
/// So many requests of one mount before another's turn.
const TURN: u32 = 8;
const SPARE: usize = 16;
/// Above the numbers of the names above the mounts (Pin::node).
const FIRST_ID: u64 = 16;

/// How long a call waits for MediaProvider's answer.
const CALL: Duration = Duration::from_secs(30);
/// ... and for a session; a session has CALL for its start, while MediaProvider starts.
const SESSION: Duration = Duration::from_secs(5);
const SECOND: Duration = Duration::from_secs(1);
const LOOK_FOR_KILLED: Duration = Duration::from_millis(20);

/// Whose a descriptor in the epoll set is.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Source {
    Listener,
    Watcher,
    Data,
    Session,
    Client(u64),
    Mount(u64),
    Process(i32),
}

impl Source {
    fn data(self) -> epoll::EventData {
        let (kind, id) = match self {
            Source::Listener => (0, 0),
            Source::Watcher => (1, 0),
            Source::Data => (2, 0),
            Source::Session => (3, 0),
            Source::Client(id) => (4, id),
            Source::Mount(id) => (5, id),
            Source::Process(pid) => (6, pid as u64),
        };
        epoll::EventData::new_u64((kind << 56) | id)
    }
    fn of(data: epoll::EventData) -> Option<Source> {
        let id = data.u64() & ((1 << 56) - 1);
        Some(match data.u64() >> 56 {
            0 => Source::Listener,
            1 => Source::Watcher,
            2 => Source::Data,
            3 => Source::Session,
            4 => Source::Client(id),
            5 => Source::Mount(id),
            6 => Source::Process(id as i32),
            _ => return None,
        })
    }
}

pub struct Server {
    epoll: OwnedFd,
    listener: OwnedFd,
    watcher: OwnedFd,
    done: Inbox<Done>,
    pub threads: Threads,
    clients: HashMap<u64, OwnedFd>,
    pub mounts: HashMap<u64, Mount>,
    pub processes: Processes,
    pub session: Option<Session>,
    pub calls: HashMap<u64, Call>,
    /// calls that came while there was no session
    pub parked: Vec<Parked>,
    /// calls that wait and whose thread a signal has come to (mount, the kernel's number): the thread. The kernel says it once: of a kill that
    /// follows it says nothing more
    pub signalled: HashMap<(u64, u64), u32>,
    hold: Option<Hold>,
    pub volume: Name,
    pub me: Me,
    /// open files; one app leaves the others as much room as it has taken itself (half of all at most): a device's limits are each process' own, here
    /// one program serves all
    pub files_max: usize,
    /// numbers of nodes, files, mounts and connections: none twice
    pub ids: u64,
    pub buffers: Buffers,
    pub cached_reads: CachedReads,
    killed_looked: Instant,
    late_looked: Instant,
}

pub fn run(sock: &Path, watcher: OwnedFd) -> Result<std::convert::Infallible> {
    umask(Mode::from_raw_mode(0o077));
    let listener = socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket")?;
    let _ = std::fs::remove_file(sock);
    bind(&listener, &SocketAddrUnix::new(sock).about(sock.display())?).about(sock.display())?;
    listen(&listener, 64).about(sock.display())?;
    let (post, done) = inbox().about("the threads' inbox")?;
    let files = getrlimit(Resource::Nofile).current.map_or(1 << 20, |n| n.min(1 << 20)) as usize;
    let now = Instant::now();
    let mut s = Server {
        epoll: epoll::create(epoll::CreateFlags::CLOEXEC).about("epoll")?,
        listener,
        watcher,
        done,
        threads: Threads::start(&post)?,
        clients: HashMap::new(),
        mounts: HashMap::new(),
        processes: Processes::default(),
        session: None,
        calls: HashMap::new(),
        parked: vec![],
        signalled: HashMap::new(),
        hold: None,
        volume: b"0"[..].into(),
        me: Me { uid: getuid().as_raw(), gid: getgid().as_raw() },
        files_max: files / 4 * 3,
        ids: FIRST_ID,
        buffers: Buffers::default(),
        cached_reads: CachedReads::new(),
        killed_looked: now,
        late_looked: now,
    };
    let add = |fd: BorrowedFd, source: Source| epoll::add(&s.epoll, fd, source.data(), epoll::EventFlags::IN).about("epoll");
    add(s.listener.as_fd(), Source::Listener)?;
    add(s.watcher.as_fd(), Source::Watcher)?;
    add(s.done.as_fd(), Source::Data)?;
    let mut events = Vec::with_capacity(64);
    loop {
        events.clear();
        match epoll::wait(&s.epoll, rustix::buffer::spare_capacity(&mut events), s.time_left().as_ref()) {
            Ok(_) | Err(Errno::INTR) => {}
            Err(e) => return Err(Failed::new(format!("waiting: {e}"))),
        }
        for e in &events {
            // (one that an earlier of these events ended is no longer there: no number is used twice)
            let (source, flags) = (Source::of(e.data), e.flags);
            match source {
                Some(Source::Listener) => s.accept(),
                Some(Source::Watcher) => {
                    let mut b = [0; 64];
                    if let Ok(n @ 1..) = rustix::io::read(&s.watcher, &mut b) {
                        let _ = send(&s.watcher, &b[..n], SendFlags::NOSIGNAL | SendFlags::DONTWAIT);
                    }
                }
                Some(Source::Data) => s.data_done(),
                Some(Source::Session) => s.session_ready(flags),
                Some(Source::Client(id)) => s.client_ready(id),
                Some(Source::Mount(id)) => s.mount_ready(id, flags),
                Some(Source::Process(pid)) => s.processes.ended(pid),
                None => {}
            }
        }
        s.time();
    }
}

/// Buffers for messages, all of fuse::MESSAGE_MAX.
#[derive(Default)]
pub struct Buffers(Vec<Vec<u8>>);

impl Buffers {
    pub fn take(&mut self) -> Vec<u8> {
        self.0.pop().unwrap_or_else(|| vec![0; fuse::MESSAGE_MAX])
    }
    fn give(&mut self, b: Vec<u8>) {
        if b.len() == fuse::MESSAGE_MAX && self.0.len() < SPARE {
            self.0.push(b);
        }
    }
}

impl Server {
    pub fn id(&mut self) -> u64 {
        self.ids += 1;
        self.ids
    }

    // --- the time
    /// Until something is to be done without an event.
    fn time_left(&self) -> Option<Timespec> {
        let killed = (!self.signalled.is_empty()).then(|| self.killed_looked + LOOK_FOR_KILLED);
        let starting = self.session.as_ref().is_some_and(|s| s.phase != Phase::Serving);
        let late = (starting || !self.calls.is_empty() || !self.parked.is_empty()).then(|| self.late_looked + SECOND);
        let next = [killed, late, self.hold.as_ref().map(Hold::next)].into_iter().flatten().min()?;
        let left = next.saturating_duration_since(Instant::now());
        Some(Timespec { tv_sec: left.as_secs() as i64, tv_nsec: left.subsec_nanos().into() })
    }

    fn time(&mut self) {
        let now = Instant::now();
        if !self.signalled.is_empty() && now >= self.killed_looked + LOOK_FOR_KILLED {
            self.killed_looked = now;
            self.killed_calls();
        }
        if now >= self.late_looked + SECOND {
            self.late_looked = now;
            self.late_calls(now, CALL, SESSION);
            if self.session.as_ref().is_some_and(|s| s.phase != Phase::Serving && now - s.since > CALL) {
                say("MediaProvider did not start the session");
                self.end_session();
            }
        }
        if self.hold.as_ref().is_some_and(|h| now >= h.next()) {
            self.hold_round();
        }
    }

    fn hold_round(&mut self) {
        let app = |m: &&Mount| m.owner != Owner::Processes;
        let sandboxes = self.mounts.values().filter(app).filter_map(|m| m.sandbox.as_ref());
        let roots: Vec<i32> = sandboxes.filter(|s| s.lives()).map(|s| s.pid).collect();
        let calls = self.waits();
        let Some(h) = &mut self.hold else { return };
        let client = h.client;
        match h.round(&roots, calls) {
            Round::Nothing => {}
            Round::Tell { rest: true, text } => self.tell(client, Ok(&text)),
            Round::Tell { rest: false, text } => self.tell(client, Err((Errno::BUSY, &text))),
            Round::TimeIsUp => self.end_hold("the time is up"),
        }
    }

    fn end_hold(&mut self, why: &str) {
        if let Some(h) = self.hold.take() {
            say(h.end(why));
        }
    }

    // --- the mounts
    fn mount_ready(&mut self, id: u64, flags: epoll::EventFlags) {
        let mut b = self.buffers.take();
        self.cached_reads.turn();
        for _ in 0..TURN {
            let Some(device) = self.mounts.get(&id).map(|m| m.device.clone()) else { break };
            // (one that has ended is read to hear it, paused or not)
            if device.busy.load(SeqCst) >= MOUNT_JOBS && !flags.contains(epoll::EventFlags::ERR) {
                device.paused.store(true, SeqCst);
                // (looked at again: a job that was done meanwhile may not have seen that somebody waits)
                if device.busy.load(SeqCst) >= MOUNT_JOBS {
                    let _ = epoll::modify(&self.epoll, &device.fd, Source::Mount(id).data(), epoll::EventFlags::empty());
                    break;
                }
                device.paused.store(false, SeqCst);
            }
            match rustix::io::read(&device.fd, &mut b[..]) {
                Ok(n) if n >= fuse::IN_HEADER => self.request(id, &mut b, n),
                Err(Errno::INTR | Errno::NOENT) => {}
                Err(Errno::AGAIN) => break,
                r => {
                    match r {
                        Err(Errno::NODEV) => {}
                        Err(e) => say(format!("a mount's request: {e}")),
                        Ok(_) => say("a mount's request: too short"),
                    }
                    self.unmounted(id);
                    break;
                }
            }
        }
        self.buffers.give(b);
    }

    fn data_done(&mut self) {
        for done in self.done.take() {
            match done {
                Done::Changed { mount, node, device, unique, answer, message } => {
                    if answer.is_ok() {
                        self.changed(mount, node);
                    }
                    match answer {
                        Ok(b) => device.answer(unique, &b),
                        Err(e) => device.refuse(unique, e),
                    }
                    self.buffers.give(message);
                }
                Done::Free { mount } => {
                    if let Some(m) = self.mounts.get(&mount).filter(|m| m.device.paused.swap(false, SeqCst)) {
                        let _ = epoll::modify(&self.epoll, &m.device.fd, Source::Mount(mount).data(), epoll::EventFlags::IN);
                    }
                }
            }
        }
    }

    fn new_mount(&mut self, client: u64, owner: Owner, device: OwnedFd, of: i32, own: Vec<Vec<u8>>) -> std::result::Result<(), Errno> {
        if self.mounts.len() >= MOUNTS_MAX {
            return Err(Errno::MFILE);
        }
        // storagemount, which becomes the sandbox's bwrap, or the one it names
        let pid = if of > 0 { Some(of) } else { self.clients.get(&client).and_then(|c| kernel::peer(c).ok().flatten()) };
        let sandbox = pid.filter(|p| is_of_this_namespace(*p)).map(|pid| proc::pidfd(pid).map(|pidfd| Sandbox { pid, pidfd })).transpose()?;
        fcntl_setfl(&device, OFlags::RDWR | OFlags::NONBLOCK)?;
        let id = self.id();
        epoll::add(&self.epoll, &device, Source::Mount(id).data(), epoll::EventFlags::IN)?;
        self.mounts.insert(id, Mount::new(device, owner, sandbox, own));
        Ok(())
    }

    /// The app's sandbox has ended, or the kernel ended the connection.
    fn unmounted(&mut self, id: u64) {
        let Some(m) = self.mounts.remove(&id) else { return };
        let _ = epoll::delete(&self.epoll, &m.device.fd);
        self.forget_mount(id, &m);
        say(match m.owner {
            Owner::App(uid) => format!("the mount of uid {uid} has ended"),
            Owner::Processes => "the mount of the system's packages has ended".into(),
        });
    }

    // --- the session
    fn new_session(&mut self, client: u64, user: &[u8], end: OwnedFd) -> std::result::Result<(), Errno> {
        if self.session.is_some() {
            self.end_session();
        }
        fcntl_setfl(&end, OFlags::RDWR | OFlags::NONBLOCK)?;
        epoll::add(&self.epoll, &end, Source::Session.data(), epoll::EventFlags::IN)?;
        self.volume = user.into();
        self.session = Some(Session::new(end, client));
        self.start_session();
        Ok(())
    }

    /// Room for what waits is asked for once there is some that does.
    pub fn session_waits(&self, waits: bool) {
        if let Some(s) = self.session.as_ref().filter(|_| waits) {
            let _ = epoll::modify(&self.epoll, &s.socket, Source::Session.data(), epoll::EventFlags::IN | epoll::EventFlags::OUT);
        }
    }

    fn session_ready(&mut self, flags: epoll::EventFlags) {
        if let Some(s) = self.session.as_mut().filter(|_| flags.contains(epoll::EventFlags::OUT)) {
            if s.send_waiting() {
                let _ = epoll::modify(&self.epoll, &s.socket, Source::Session.data(), epoll::EventFlags::IN);
            }
        }
        let mut b = self.buffers.take();
        for _ in 0..4 * TURN {
            let Some(s) = &self.session else { break };
            match message::receive(&s.socket, &mut b) {
                Ok(Some((n, mut fds))) => self.answered(&mut b[..n], fds.pop()),
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => break,
                Err(e) if matches!(e.kind(), std::io::ErrorKind::InvalidData | std::io::ErrorKind::Interrupted) => {}
                Ok(None) | Err(_) => {
                    self.end_session();
                    break;
                }
            }
        }
        self.buffers.give(b);
    }

    pub fn end_session(&mut self) {
        let Some(s) = self.session.take() else { return };
        let _ = epoll::delete(&self.epoll, &s.socket);
        let _ = shutdown(&s.socket, Shutdown::Both);
        self.session_lost();
        say("MediaProvider's session has ended");
        if s.phase != Phase::Serving {
            self.tell(s.client, Err((Errno::NOTCONN, "no session")));
        }
        if let Some(c) = self.clients.get(&s.client) {
            let _ = shutdown(c, Shutdown::Both);
        }
    }

    // --- the messages
    fn accept(&mut self) {
        if let Ok(c) = accept_with(&self.listener, SocketFlags::CLOEXEC) {
            let id = self.id();
            if epoll::add(&self.epoll, &c, Source::Client(id).data(), epoll::EventFlags::IN).is_ok() {
                self.clients.insert(id, c);
            }
        }
        if self.clients.len() >= CLIENTS_MAX {
            let _ = epoll::modify(&self.epoll, &self.listener, Source::Listener.data(), epoll::EventFlags::empty());
        }
    }

    pub fn tell(&self, client: u64, what: std::result::Result<&str, (Errno, &str)>) {
        if let Some(c) = self.clients.get(&client) {
            let _ = send(c, &answer(what), SendFlags::NOSIGNAL | SendFlags::DONTWAIT);
        }
    }

    fn client_ready(&mut self, id: u64) {
        let Some(c) = self.clients.get(&id) else { return };
        let mut b = vec![0; MESSAGE_MAX];
        let message = message::receive(c, &mut b).ok().flatten().and_then(|(n, fds)| Message::read(&b[..n], fds));
        let Some(message) = message else { return self.client_gone(id) };
        let done = match message {
            // (answered when it serves, or has ended)
            Ok(Message::Session { user, end }) => match self.new_session(id, &user, end) {
                Ok(()) => return,
                Err(e) => Err(e),
            },
            Ok(Message::Mount { owner, device, sandbox, own }) => self.new_mount(id, owner, device, sandbox, own),
            Ok(Message::Process(p)) => {
                let pid = p.pid;
                // (its end is an event)
                let added = self.processes.add(p);
                added.and_then(|pidfd| epoll::add(&self.epoll, pidfd, Source::Process(pid).data(), epoll::EventFlags::IN | epoll::EventFlags::ONESHOT))
            }
            Ok(Message::State) => return self.tell(id, Ok(&self.state())),
            Ok(Message::Hold) if self.hold.is_some() => return self.tell(id, Err((Errno::ALREADY, "held"))),
            Ok(Message::Hold) => {
                self.hold = Some(Hold::new(id));
                return;
            }
            Err(e) => Err(e),
        };
        match done {
            Ok(()) => self.tell(id, Ok("")),
            Err(e) => self.tell(id, Err((e, &e.to_string()))),
        }
    }

    fn client_gone(&mut self, id: u64) {
        self.clients.remove(&id);
        if self.clients.len() + 1 == CLIENTS_MAX {
            let _ = epoll::modify(&self.epoll, &self.listener, Source::Listener.data(), epoll::EventFlags::IN);
        }
        if self.session.as_ref().is_some_and(|s| s.client == id) {
            self.end_session(); // the broker unmounts
        }
        if self.hold.as_ref().is_some_and(|h| h.client == id) {
            self.end_hold("the machine is awake, or the broker has ended");
        }
    }

    fn state(&self) -> String {
        let session = self.session.as_ref().map_or(-1, |s| i32::from(s.phase == Phase::Serving));
        let (nodes, files) = self.mounts.values().fold((0, 0), |(n, f), m| (n + m.nodes(), f + m.handles.len()));
        let (calls, parked, signalled) = (self.calls.len(), self.parked.len(), self.signalled.len());
        let (mounts, processes) = (self.mounts.len(), self.processes.len());
        format!("session {session} calls {calls} waiting {parked} interrupted {signalled} mounts {mounts} nodes {nodes} files {files} processes {processes}")
    }
}

/// Whether the number is the world's: a process of another pid namespace (a shell started outside the world) has one there that means nothing here.
fn is_of_this_namespace(pid: i32) -> bool {
    let inode = |of: &str| stat(format!("/proc/{of}/ns/pid")).map(|s| s.st_ino).ok();
    inode("self").is_some_and(|own| inode(&pid.to_string()) == Some(own))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sources() {
        for s in [Source::Listener, Source::Watcher, Source::Data, Source::Session, Source::Client(77), Source::Mount(1 << 40), Source::Process(i32::MAX)] {
            assert_eq!(Source::of(s.data()), Some(s));
        }
        assert!(Source::of(epoll::EventData::new_u64(u64::MAX)).is_none());
        assert!(is_of_this_namespace(std::process::id() as i32) && !is_of_this_namespace(i32::MAX));
    }
}
