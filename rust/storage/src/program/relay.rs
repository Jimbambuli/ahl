//! A request of a kernel's on its way to MediaProvider, and the answer on its way back: what is answered here, what goes on, and the numbers of both
//! sides put into each other's.

use crate::callers::Who;
use crate::data::Job;
use crate::fuse::{self, Body, Caller, Data, Entry, Name, Notice, Op, Request};
use crate::mount::{Handle, Mount};
use crate::names::{child, fixed, hidden, holds_own, is_own_place, own_place, Kind, Pin};
use crate::server::Server;
use crate::session::{Back, Phase, Session};
use crate::{proc, say};
use rustix::fs::{ftruncate, seek, SeekFrom};
use rustix::io::Errno;
use std::os::fd::OwnedFd;
use std::sync::Arc;
use std::time::{Duration, Instant};
use storage::kernel::{LowerFile, LOWER_FILE};

/// Calls under way, and those that wait for a session.
const CALLS_MAX: usize = 16384;
/// The kernel's own limit for a call, where it has one: behind all of this program's.
const KERNEL_LIMIT_S: u16 = 120;

/// What MediaProvider has been asked, by the number of the message.
pub enum Call {
    Init,
    /// the session's start: a name above the mounts
    Pin(Pin),
    Kernel(KernelCall),
}

pub struct KernelCall {
    mount: u64,
    /// the kernel's number of it
    unique: u64,
    op: Op,
    node: u64,
    thread: u32,
    uid: u32,
    since: Instant,
    /// nobody does any more once it was answered without MediaProvider: what its answer brings is given back
    waited_for: bool,
    /// what the entry is that it is about, or the directory that is listed
    kind: Kind,
    /// the name above the mounts that is looked up
    pin: Option<Pin>,
    /// MediaProvider's number of the node
    far: u64,
    /// the entry's name in it
    name: Option<Name>,
    /// a move's new place, as far and name
    to: Option<(u64, Name)>,
    changes: bool,
}

pub struct Parked {
    mount: u64,
    unique: u64,
    thread: u32,
    since: Instant,
    message: Vec<u8>,
}

enum Answer {
    Now(Vec<u8>),
    Later,
}
use Answer::{Later, Now};

type Result<T> = std::result::Result<T, Errno>;

impl Server {
    pub fn waits(&self) -> usize {
        self.calls.len() + self.parked.len()
    }

    /// The request in the first N bytes of B, which is left with another buffer if a thread needs this one.
    pub fn request(&mut self, mount: u64, b: &mut Vec<u8>, n: usize) {
        let unique = fuse::get64(b, 8);
        let answer = Request::read(&b[..n]).and_then(|r| self.handle(mount, &r, b, n));
        let Some(m) = self.mounts.get(&mount) else { return };
        match answer {
            Ok(Now(body)) => m.device.answer(unique, &body),
            Ok(Later) => {}
            Err(e) => m.device.refuse(unique, e),
        }
    }

    fn handle(&mut self, id: u64, r: &Request, b: &mut Vec<u8>, n: usize) -> Result<Answer> {
        let me = self.me;
        let m = self.mounts.get_mut(&id).ok_or(Errno::NOTCONN)?;
        match &r.body {
            Body::Init(i) => return Ok(Now(fuse::init_out(i, KERNEL_LIMIT_S).to_vec())),
            Body::Forget(all) => {
                let nodes = all.iter().filter_map(|(node, count)| m.forget(*node, *count)).collect();
                self.give_back(&Back { nodes, files: vec![] });
                return Ok(Later);
            }
            Body::Interrupt(unique) => {
                self.signal(id, *unique);
                return Ok(Later);
            }
            Body::Ioctl { handle, command, room } => return lower_file(m, *handle, *command, *room).map(Now),
            _ if r.op == Op::Destroy => return Ok(Later),
            _ => {}
        }

        // where: the names above the mounts within, an own directory's place (what is there is the mount over it), a node
        if is_own_place(r.node) {
            return match r.op {
                Op::GetAttr => Ok(Now(fuse::directory_attributes(r.node, fuse::VALID_S, me).to_vec())),
                Op::Lookup => Err(Errno::NOENT),
                _ => Err(Errno::ACCESS),
            };
        }
        let serving = self.session.as_ref().filter(|s| s.phase == Phase::Serving);
        let at = |m: &Mount, node: u64, by_name: bool| match Pin::of_node(node) {
            Some(p) => (p.kind(), serving.and_then(|s| s.pin(p))),
            None => (m.node(node).map_or(Kind::Plain, |n| n.kind), m.far(node, by_name)),
        };
        let pin = Pin::of_node(r.node);
        let (kind, far) = at(m, r.node, !matches!(r.body, Body::File { .. }));

        // an open file
        let mut caller = None;
        if let Body::File { at, handle, data, cut } = r.body {
            let h = m.handles.get(&handle).ok_or(Errno::BADF)?;
            if let (Some(file), Some(work)) = (&h.file, data) {
                if let Data::Seek { offset, whence } = work {
                    return seek_file(file, offset, whence).map(|at| Now(at.to_ne_bytes().to_vec()));
                }
                if let Some(read) = self.cached_reads.read(file, work) {
                    m.device.answer(r.unique, read);
                    return Ok(Later);
                }
                let (file, node, device) = (file.clone(), h.node, m.device.clone());
                let message = if r.changes { std::mem::replace(b, self.buffers.take()) } else { vec![] };
                self.threads.give(Job { mount: id, node, device, file, unique: r.unique, data: work, message });
                return Ok(Later);
            }
            let by = Caller { uid: h.uid, thread: 0 };
            caller = Some(by);
            let its = h.far;
            match (r.op, its) {
                (Op::Release | Op::ReleaseDir, _) => {
                    m.close(handle);
                    let Some(its) = its else { return Ok(Now(vec![])) };
                    fuse::put64(b, at, its);
                    // (the node may be forgotten by now, MediaProvider looks at the handle alone)
                    self.forward(KernelCall::new(id, r, by, kind), far.unwrap_or(1), 0, &mut b[..n]);
                    return Ok(Later);
                }
                (Op::Flush, None) => return Ok(Now(vec![])),
                (Op::SetAttr, None) => {
                    if let (Some(size), Some(file)) = (cut, &h.file) {
                        ftruncate(file, size)?;
                    }
                }
                (Op::GetAttr, None) => {}
                (_, None) => return Err(Errno::NOTCONN),
                (_, Some(its)) => fuse::put64(b, at, its),
            }
        }
        if far.is_none() && (r.op == Op::GetAttr || (r.op == Op::SetAttr && caller.is_some())) {
            if let Some(s) = m.open_file(r.node) {
                return Ok(Now(fuse::file_attributes(&s, me).to_vec()));
            }
        }

        // a name
        let mut looked_up = None;
        if let Body::Entry(name) | Body::Move { name, .. } = &r.body {
            if let Some(place) = own_place(kind, name, &m.own).filter(|_| r.op == Op::Lookup) {
                return Ok(Now(fuse::directory_entry(place, fuse::VALID_S, me).to_vec()));
            }
            if hidden(kind, name, &m.own) {
                return Err(Errno::NOENT);
            }
            if r.op == Op::Lookup {
                looked_up = Pin::at(kind, name, &self.volume);
            } else if matches!(r.op, Op::Unlink | Op::RmDir | Op::Rename | Op::Rename2) && fixed(kind, name, &m.own, &self.volume) {
                return Err(Errno::BUSY);
            }
        }
        // the names above the mounts within are there, whatever MediaProvider says
        let always = match (looked_up, pin) {
            (Some(p), _) => Some(fuse::directory_entry(p.node(), 0, me).to_vec()),
            (None, Some(p)) if r.op == Op::GetAttr => Some(fuse::directory_attributes(p.node(), 0, me).to_vec()),
            _ => None,
        };
        if far.is_none() {
            if let Some(a) = always {
                return Ok(Now(a));
            }
        }

        // --- MediaProvider's
        if m.waits + self.calls.len() + self.parked.len() >= CALLS_MAX {
            return Err(Errno::AGAIN);
        }
        if serving.is_none() {
            // MediaProvider starts (anew)
            m.waits += 1;
            self.parked.push(Parked { mount: id, unique: r.unique, thread: r.thread, since: Instant::now(), message: b[..n].to_vec() });
            return Ok(Later);
        }
        let far = far.ok_or(if pin.is_some() { Errno::NOENT } else { Errno::STALE })?;
        if matches!(r.op, Op::Open | Op::OpenDir | Op::Create) {
            let mine = m.handles.len() + m.waits;
            if mine + self.mounts.values().map(|m| m.handles.len()).sum::<usize>() >= self.files_max {
                return Err(Errno::MFILE);
            }
        }
        let m = self.mounts.get(&id).ok_or(Errno::NOTCONN)?;
        let mut to = None;
        if let Body::Move { to: directory, new, .. } = &r.body {
            let (kind, far) = at(m, *directory, false);
            if hidden(kind, new, &m.own) {
                return Err(Errno::NOENT);
            }
            if fixed(kind, new, &m.own, &self.volume) {
                return Err(Errno::BUSY);
            }
            let far = far.ok_or(Errno::STALE)?;
            fuse::put64(b, fuse::IN_HEADER, far);
            to = Some((far, new.clone()));
        }
        let caller = match caller.map_or_else(|| self.processes.who(m, r.op, r.thread), Who::Own) {
            Who::Own(c) => c,
            // (the sandbox's bwrap itself, before there is a process of an app: it binds the mount)
            _ if always.is_some() => return Ok(Now(always.unwrap_or_default())),
            // a file handed to it open: looked at (fstat, fstatfs) with the right it was opened with; opened again (/proc/self/fd/N) with its own
            other => match (r.op, other, m.opened(r.node).next()) {
                (Op::GetAttr | Op::StatFs, _, Some(h)) => Caller { uid: h.uid, thread: 0 },
                (Op::Open, Who::Other(c), Some(_)) => Caller { uid: c.uid, thread: 0 },
                _ => return Err(Errno::ACCESS),
            },
        };
        let mut call = KernelCall::new(id, r, caller, kind);
        if let Body::Entry(name) | Body::Move { name, .. } = &r.body {
            (call.kind, call.name) = (child(kind, name, &self.volume), Some(name.clone()));
        }
        (call.pin, call.to) = (looked_up, to);
        self.forward(call, far, caller.thread, &mut b[..n]);
        Ok(Later)
    }

    fn forward(&mut self, mut call: KernelCall, far: u64, thread: u32, b: &mut [u8]) {
        call.far = far;
        let unique = self.unique();
        fuse::address(b, unique, far, Caller { uid: call.uid, thread });
        if let Some(m) = self.mounts.get_mut(&call.mount) {
            m.waits += 1;
        }
        self.calls.insert(unique, Call::Kernel(call));
        self.send(b);
    }

    /// The number of a message to MediaProvider: even (an odd one is FUSE's mark of an interrupt's answer), none twice.
    fn unique(&mut self) -> u64 {
        self.id() << 1
    }

    fn send(&mut self, b: &[u8]) {
        let waits = self.session.as_mut().is_some_and(|s| s.send(b));
        self.session_waits(waits);
    }

    fn give_back(&mut self, back: &Back) {
        if *back == Back::default() {
            return;
        }
        let Some(mut s) = self.session.take() else { return };
        let waits = s.give_back(back, || self.unique());
        self.session = Some(s);
        self.session_waits(waits);
    }

    // --- calls that end without an answer
    /// A signal has come to the thread of a call. One that does not kill is no reason to fail a stat: the call goes on. (One that is not found: its file's data
    /// are under way, which end by themselves, or it was answered just now.)
    fn signal(&mut self, mount: u64, unique: u64) {
        let calls = self.calls.values().filter_map(|c| match c {
            Call::Kernel(c) if c.waited_for => Some((c.mount, c.unique, c.thread)),
            _ => None,
        });
        let mut all = calls.chain(self.parked.iter().map(|p| (p.mount, p.unique, p.thread)));
        if let Some((_, _, thread)) = all.find(|c| (c.0, c.1) == (mount, unique)) {
            self.signalled.insert((mount, unique), thread);
        }
    }

    pub fn killed_calls(&mut self) {
        let is_killed = |thread: u32| thread != 0 && proc::thread(thread).is_none_or(|t| t.killed);
        let killed: Vec<(u64, u64)> = self.signalled.iter().filter(|(_, t)| is_killed(**t)).map(|(c, _)| *c).collect();
        if !killed.is_empty() {
            self.give_up(Errno::INTR, |c| killed.contains(&(c.mount, c.unique)), |p| killed.contains(&(p.mount, p.unique)));
        }
    }

    pub fn late_calls(&mut self, now: Instant, call: Duration, session: Duration) {
        let late = self.give_up(Errno::IO, |c| now.saturating_duration_since(c.since) > call, |_| false);
        if late > 0 {
            say(format!("no answer from MediaProvider within {} s to {late} calls", call.as_secs()));
        }
        self.give_up(Errno::NOTCONN, |_| false, |p| now.saturating_duration_since(p.since) > session);
    }

    /// Answers calls that MediaProvider has not; how many.
    fn give_up(&mut self, e: Errno, call: impl Fn(&KernelCall) -> bool, parked: impl Fn(&Parked) -> bool) -> usize {
        let mut given_up = vec![];
        for c in self.calls.values_mut() {
            if let Call::Kernel(c) = c {
                if c.waited_for && call(c) {
                    c.waited_for = false;
                    given_up.push((c.mount, c.unique));
                }
            }
        }
        let mounts = &mut self.mounts;
        self.parked.retain(|p| {
            let goes = parked(p);
            if goes {
                given_up.push((p.mount, p.unique));
                if let Some(m) = mounts.get_mut(&p.mount) {
                    m.waits -= 1;
                }
            }
            !goes
        });
        for c in &given_up {
            self.signalled.remove(c);
            if let Some(m) = self.mounts.get(&c.0) {
                m.device.refuse(c.1, e);
            }
        }
        given_up.len()
    }

    /// The mount M has ended: its calls are nobody's, and MediaProvider gets back what it named and opened for it.
    pub fn forget_mount(&mut self, id: u64, m: &Mount) {
        self.give_up(Errno::NOTCONN, |c| c.mount == id, |p| p.mount == id);
        let files = m.handles.values().filter_map(|h| Some((h.far?, h.directory))).collect();
        self.give_back(&Back { nodes: m.forgotten().collect(), files });
    }

    // --- the session
    pub fn start_session(&mut self) {
        let unique = self.unique();
        self.calls.insert(unique, Call::Init);
        self.send(&fuse::session_init(unique));
    }

    fn look_up_pin(&mut self, p: Pin) {
        let Some(up) = p.above().and_then(|a| self.session.as_ref()?.pin(a)) else { return };
        let (unique, name) = (self.unique(), [p.name(&self.volume), b"\0"].concat());
        self.calls.insert(unique, Call::Pin(p));
        if let Some(Session { phase: Phase::Starting(left), .. }) = &mut self.session {
            *left += 1;
        }
        self.send(&fuse::request(Op::Lookup, unique, up, &name));
    }

    /// The answer to the look for P at the session's start.
    fn start_pinned(&mut self, p: Pin, e: Option<Entry>) {
        let Some(s) = &mut self.session else { return };
        if let Phase::Starting(left) = &mut s.phase {
            *left -= 1;
        }
        if let Some(far) = e.map(|e| e.node()).filter(|far| *far != 0) {
            let nodes = s.pinned(p, far).into_iter().collect();
            self.give_back(&Back { nodes, files: vec![] });
            for below in Pin::ALL.into_iter().filter(|b| b.above() == Some(p)) {
                self.look_up_pin(below);
            }
        }
        let Some(s) = self.session.as_mut().filter(|s| s.phase == Phase::Starting(0)) else { return };
        s.phase = Phase::Serving;
        let client = s.client;
        self.tell(client, Ok("ready"));
        for mut p in std::mem::take(&mut self.parked) {
            if let Some(m) = self.mounts.get_mut(&p.mount) {
                m.waits -= 1;
            }
            let n = p.message.len();
            self.request(p.mount, &mut p.message, n);
        }
    }

    /// The session has ended: every call fails, and its numbers mean nothing any more.
    pub fn session_lost(&mut self) {
        self.give_up(Errno::NOTCONN, |_| true, |_| false);
        for c in std::mem::take(&mut self.calls).into_values() {
            if let Call::Kernel(c) = c {
                if let Some(m) = self.mounts.get_mut(&c.mount) {
                    m.waits -= 1;
                }
            }
        }
        self.mounts.values_mut().for_each(Mount::session_ended);
    }

    // --- MediaProvider's messages
    pub fn answered(&mut self, b: &mut [u8], fd: Option<OwnedFd>) {
        let Some((header, body)) = b.split_at_mut_checked(fuse::OUT_HEADER) else { return };
        let (error, unique) = (fuse::get32(header, 4) as i32, fuse::get64(header, 8));
        if unique == 0 {
            return self.notice(error, body);
        }
        let result = match error {
            0 => Ok(()),
            -4095..0 => Err(Errno::from_raw_os_error(-error)),
            _ => Err(Errno::IO),
        };
        match self.calls.remove(&unique) {
            None => {}
            Some(Call::Init) if result.is_err() || !fuse::session_opened(body) => {
                say("MediaProvider refused the session");
                self.end_session();
            }
            Some(Call::Init) => self.look_up_pin(Pin::Volume),
            Some(Call::Pin(p)) => self.start_pinned(p, Entry::first(body).filter(|_| result.is_ok()).map(|(e, _)| e)),
            Some(Call::Kernel(c)) => self.finish(c, result, body, fd),
        }
    }

    fn finish(&mut self, c: KernelCall, result: Result<()>, body: &mut [u8], fd: Option<OwnedFd>) {
        if let Some(m) = self.mounts.get_mut(&c.mount) {
            m.waits -= 1;
        }
        if !c.waited_for {
            if result.is_ok() {
                self.give_back(&brought(c.op, body));
            }
            return;
        }
        self.signalled.remove(&(c.mount, c.unique));
        let (Some(mount), Some(session)) = (self.mounts.get_mut(&c.mount), &mut self.session) else { return };
        let mut t = Translation { call: &c, mount, session, volume: &self.volume, ids: &mut self.ids, back: Back::default(), me: self.me };
        let result = result.and_then(|()| t.answer(body, fd));
        let back = t.back;
        self.give_back(&back);
        if result.is_ok() {
            self.happened(&c);
        }
        let Some(m) = self.mounts.get(&c.mount) else { return };
        match (result, c.pin, Pin::of_node(c.node)) {
            (Ok(n), ..) => m.device.answer(c.unique, &body[..n]),
            // the names above the mounts within the mount stay, whatever has become of them below
            (Err(_), Some(p), _) => m.device.answer(c.unique, &fuse::directory_entry(p.node(), 0, self.me)),
            // (the root itself MediaProvider does not know)
            (Err(Errno::NOENT), _, Some(p)) if c.op == Op::GetAttr => m.device.answer(c.unique, &fuse::directory_attributes(p.node(), 0, self.me)),
            (Err(e), ..) => m.device.refuse(c.unique, e),
        }
    }

    /// A call has changed something: the other apps' mounts are told before its caller hears of it.
    fn happened(&mut self, c: &KernelCall) {
        if c.changes {
            self.changed(c.mount, Some(c.node));
        }
        let Some(name) = c.name.as_ref().filter(|_| matches!(c.op, Op::Unlink | Op::RmDir | Op::Rename | Op::Rename2)) else { return };
        let from = &(c.far, name.clone());
        for (_, m) in self.mounts.iter_mut().filter(|(id, _)| **id != c.mount) {
            m.entry_gone(from);
            if let Some(to) = &c.to {
                m.entry_gone(to);
            }
        }
        if let (Some(to), Some(m)) = (&c.to, self.mounts.get_mut(&c.mount)) {
            m.moved(from, to.0, &to.1);
        }
    }

    /// The file of a node was changed at MOUNT.
    pub fn changed(&mut self, mount: u64, node: Option<u64>) {
        let Some(far) = node.and_then(|n| self.mounts.get(&mount)?.far(n, false)) else { return };
        for (_, m) in self.mounts.iter_mut().filter(|(id, _)| **id != mount) {
            m.changed_elsewhere(far);
        }
    }

    fn notice(&mut self, code: i32, body: &[u8]) {
        match fuse::notice(code, body) {
            Some(Notice::Changed(far)) => self.mounts.values().for_each(|m| m.attributes_changed(far)),
            Some(Notice::Gone { directory, name }) => {
                let entry = (directory, name);
                self.mounts.values_mut().for_each(|m| m.entry_gone(&entry));
            }
            None => {}
        }
    }
}

impl KernelCall {
    fn new(mount: u64, r: &Request, caller: Caller, kind: Kind) -> KernelCall {
        KernelCall {
            mount,
            unique: r.unique,
            op: r.op,
            node: r.node,
            thread: r.thread,
            uid: caller.uid,
            since: Instant::now(),
            waited_for: true,
            kind,
            pin: None,
            far: 0,
            name: None,
            to: None,
            changes: r.changes,
        }
    }
}

/// The world's descriptor filter asks what file an open one is (struct fuse_ioctl_out, LowerFile).
fn lower_file(m: &Mount, handle: u64, command: u32, room: u32) -> Result<Vec<u8>> {
    if command != LOWER_FILE || (room as usize) < size_of::<LowerFile>() || m.sandbox.is_none() {
        return Err(Errno::NOTTY);
    }
    let lower = m.handles.get(&handle).and_then(|h| m.is_lower(h.node, h.file.as_ref()?));
    let mut b = vec![0; 16];
    for n in lower.map_or([0, 0], |s| [s.st_dev, s.st_ino]) {
        b.extend_from_slice(&n.to_ne_bytes());
    }
    Ok(b)
}

/// (the reads and writes use no position)
fn seek_file(file: &OwnedFd, offset: u64, whence: u32) -> Result<u64> {
    let to = match whence {
        0 => SeekFrom::Start(offset),
        2 => SeekFrom::End(offset as i64),
        3 => SeekFrom::Data(offset),
        4 => SeekFrom::Hole(offset),
        _ => return Err(Errno::INVAL),
    };
    seek(file, to)
}

/// What the answer to OP brings that somebody has to give back.
fn brought(op: Op, body: &mut [u8]) -> Back {
    let mut back = Back::default();
    match op {
        Op::Lookup | Op::MkDir | Op::MkNod | Op::Create => {
            if let Some((e, rest)) = Entry::first(body) {
                back.nodes.push((e.node(), 1));
                if op == Op::Create {
                    back.files.extend(fuse::opened_handle(rest).map(|h| (h, false)));
                }
            }
        }
        Op::Open | Op::OpenDir => back.files.extend(fuse::opened_handle(body).map(|h| (h, op == Op::OpenDir))),
        Op::ReadDirPlus => {
            fuse::each_listed(body, |_, e| {
                back.nodes.push((e.node(), 1));
                true
            });
        }
        _ => {}
    }
    back
}

/// MediaProvider's answer to a call, made the kernel's.
struct Translation<'a> {
    call: &'a KernelCall,
    mount: &'a mut Mount,
    session: &'a mut Session,
    volume: &'a [u8],
    ids: &'a mut u64,
    back: Back,
    me: fuse::Me,
}

impl Translation<'_> {
    /// The length of what goes to the kernel.
    fn answer(&mut self, body: &mut [u8], fd: Option<OwnedFd>) -> Result<usize> {
        let (n, c) = (body.len(), self.call);
        match c.op {
            Op::Lookup | Op::MkDir | Op::MkNod | Op::Create => {
                let (mut e, rest) = Entry::first(body).ok_or(Errno::IO)?;
                let handle = fuse::opened_handle(rest);
                if c.op == Op::Create && handle.is_none() {
                    self.back.nodes.push((e.node(), 1));
                    return Err(Errno::IO);
                }
                let node = self.entry(&mut e, c.kind, c.pin, c.name.as_ref().ok_or(Errno::IO)?);
                match (node, handle) {
                    (Ok(node), Some(far)) if c.op == Op::Create => self.opened(rest, far, node, fd),
                    (Err(e), far) => {
                        self.back.files.extend(far.filter(|_| c.op == Op::Create).map(|h| (h, false)));
                        return Err(e);
                    }
                    _ => {}
                }
            }
            Op::Open | Op::OpenDir => {
                let far = fuse::opened_handle(body).ok_or(Errno::IO)?;
                self.opened(body, far, c.node, fd);
            }
            Op::GetAttr | Op::SetAttr => {
                let node = self.mount.node_mut(c.node);
                let inode = fuse::translate_attributes(body, node.as_ref().is_some_and(|n| n.nudged), self.me).ok_or(Errno::IO)?;
                if let Some(node) = node {
                    node.inode = inode;
                }
            }
            Op::ReadDirPlus => return Ok(self.listing(body)),
            _ => {}
        }
        Ok(n)
    }

    /// The node here of an entry.
    fn entry(&mut self, e: &mut Entry, kind: Kind, pin: Option<Pin>, name: &Name) -> Result<u64> {
        let far = e.node();
        if far == 0 {
            return Err(Errno::NOENT);
        }
        if !e.is_usual() {
            self.back.nodes.push((far, 1));
            return Err(Errno::IO);
        }
        if let Some(p) = pin {
            self.back.nodes.extend(self.session.pinned(p, far));
            e.translate(p.node(), false, self.me);
            return Ok(p.node());
        }
        *self.ids += 1;
        let node = self.mount.entered(far, kind, self.call.far, name, *self.ids);
        let mut nudged = false;
        if let Some(n) = self.mount.node_mut(node) {
            (n.inode, nudged) = (e.inode(), n.nudged);
        }
        e.translate(node, nudged, self.me);
        Ok(node)
    }

    fn opened(&mut self, body: &mut [u8], far: u64, node: u64, fd: Option<OwnedFd>) {
        let (directory, node) = (self.call.op == Op::OpenDir, Some(node).filter(|n| self.mount.node(*n).is_some()));
        // Without the lower file's descriptor MediaProvider changes what is read (location taken out, video converted): never into the page cache, which
        // outlives the permission. Another file's (the converted video, once there is one): the kernel's size is the original's, by which the page
        // cache would cut or fill it
        let cached = directory || fd.as_ref().is_some_and(|f| self.mount.is_lower(node, f).is_some());
        *self.ids += 1;
        let handle = Handle { far: Some(far), node, uid: self.call.uid, file: fd.map(Arc::new), directory };
        self.mount.open(*self.ids, handle);
        fuse::translate_opened(body, *self.ids, !cached);
        if let Some(n) = node.filter(|_| cached && !directory) {
            self.mount.device.attributes_changed(n); // its size may be another than the kernel remembers: asked for at the first read
        }
    }

    /// The numbers of a listing, without the names nobody sees.
    fn listing(&mut self, body: &mut [u8]) -> usize {
        let kind = self.call.kind;
        fuse::each_listed(body, |name, e| {
            let (stays, far) = (!holds_own(kind, name), e.node());
            if far == 0 {
                return stays;
            }
            // a name above or at a mount within the mount gets no entry here: the kernel keeps the one it has
            if !stays || child(kind, name, self.volume) != Kind::Plain || matches!(kind, Kind::Data | Kind::Obb) {
                self.back.nodes.push((far, 1));
                e.clear();
            } else if self.entry(e, Kind::Plain, None, &name.into()).is_err() {
                e.clear();
            }
            stays
        })
    }
}
