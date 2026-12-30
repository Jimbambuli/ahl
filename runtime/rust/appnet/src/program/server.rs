//! The loop: the doors, the filters' listeners, and the calls that wait for a connection or for room.

use crate::caller::Callers;
use crate::diag::{Cookie, Protocol};
use crate::filter::{self, CALLS};
use crate::kernel::{self, Message, Notice};
use crate::nowhere::Nowhere;
use crate::owned::{Owned, Reached};
use crate::rule::{target, Target};
use crate::say;
use appnet::{listener, ALLOWED, ASKED, BROKER, NAME, REFUSED, SERVED, SOCKET_OF, ZYGOTES};
use base::{About, Failed, Result};
use rustix::event::epoll::{self, Event, EventData, EventFlags};
use rustix::event::Timespec;
use rustix::fs::{fcntl_getfl, fcntl_setfl, OFlags};
use rustix::io::Errno;
use rustix::net::sockopt::{self, Timeout};
use rustix::net::{
    accept_with, ipproto, recvmsg, socket_with, AddressFamily, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, SendFlags, SocketFlags, SocketType,
};
use rustix::process::{getrlimit, set_parent_process_death_signal, setrlimit, Resource, Signal};
use std::collections::{HashMap, HashSet, VecDeque};
use std::convert::Infallible;
use std::io;
use std::mem::MaybeUninit;
use std::net::IpAddr;
use std::os::fd::{AsFd, OwnedFd};
use std::path::Path;
use std::rc::Rc;
use std::time::{Duration, Instant};

/// How often it is looked whether a call that waits was given up (a signal, the thread's end); the kernel does not tell.
const LOOK: Duration = Duration::from_secs(1);
/// Calls of one sandbox that wait at a time.
const WAITING: usize = 1024;
/// Ports of the computer's own that are named for one app.
const NAMED: usize = 16;
/// Sockets whose app is kept: from its naming to its connection others come between.
const SOCKETS_OF: usize = 1024;
/// Data for one call; no datagram is longer.
const DATAGRAM: usize = 65535;
/// Pieces of a message (the kernel's UIO_MAXIOV), and the bytes of what goes with it.
const PIECES: usize = 1024;
const CONTROL: usize = 4096;
const ZERO_COPY: i32 = 0x400_0000;
const NOW: i32 = 0x40; // MSG_DONTWAIT
const NO_SIGNAL: i32 = 0x4000;
const FREE_PORTS: &str = "/proc/sys/net/ipv4/ip_unprivileged_port_start";

enum Entry {
    /// this program's own socket
    Program,
    /// who came to it, about to say what for
    Guest,
    /// the broker
    Broker,
    /// a sandbox' door, for so many zygotes more
    Door(Rc<Of>, u8),
    /// a zygote, about to send its filter's listener
    Zygote(Rc<Of>),
    /// the filter's listener of an app
    App(Rc<Of>),
    /// a call that waits
    Call(Waiting),
}

/// The sandbox a listener is of.
struct Of {
    uid: u32,
    shared: bool,
    name: String,
}

struct Waiting {
    app: u64,
    id: u64,
    call: Done,
    what: What,
    end: Option<Instant>,
}

enum What {
    Connection(Vec<u8>),
    Room(Message, i32),
}

/// How a call goes on.
enum Next {
    Tell(usize),
    /// the kernel does it
    Kernel,
    /// once the socket can be written to
    Wait(OwnedFd, Done, What),
}

/// A connect or bind that went well. A signal may call its caller away just before it is told, which not even the kernel notices, and the same thread then does the same
/// call again, by itself: it hears that it went well, not that it was done before.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Done {
    socket: Cookie,
    thread: u32,
    at: u64,
}

struct Server {
    poll: OwnedFd,
    entries: HashMap<u64, (Rc<OwnedFd>, Entry)>,
    last: u64,
    callers: Callers,
    owned: Owned,
    nowhere: Nowhere,
    /// the ports from this one on are any app's to take
    free_ports: u16,
    /// the last calls that went well (Done)
    done: VecDeque<Done>,
    named: HashSet<(u32, u16)>,
    /// the uids that may reach the computer's own services
    allowed: HashSet<u32>,
    /// for whom a socket is, by the network's service; the last ones
    sockets_of: VecDeque<(Cookie, u32)>,
}

pub fn run(sock: &Path) -> Result<Infallible> {
    set_parent_process_death_signal(Some(Signal::KILL)).about("the end with the world")?;
    let mut most = getrlimit(Resource::Nofile);
    most.current = most.maximum;
    setrlimit(Resource::Nofile, most).about("the number of descriptors")?;
    let callers = Callers::new().about("/proc")?;
    let ours = listener(sock)?;
    let poll = epoll::create(epoll::CreateFlags::CLOEXEC).about("epoll")?;
    let mut s = Server {
        poll,
        entries: HashMap::new(),
        last: 0,
        callers,
        owned: Owned::new(),
        nowhere: Nowhere::new(),
        free_ports: std::fs::read_to_string(FREE_PORTS).ok().and_then(|p| p.trim().parse().ok()).unwrap_or(1024),
        done: VecDeque::new(),
        named: HashSet::new(),
        allowed: HashSet::new(),
        sockets_of: VecDeque::new(),
    };
    kernel::confine(&filter::own(s.callers.needs_files())).about("the filter of its own system calls")?;
    s.enter(ours, Entry::Program).about("epoll")?;
    say("serves");
    loop {
        s.turn()?;
    }
}

impl Server {
    fn enter(&mut self, fd: impl Into<Rc<OwnedFd>>, e: Entry) -> io::Result<()> {
        let fd = fd.into();
        let events = if matches!(e, Entry::Call(_)) { EventFlags::OUT } else { EventFlags::IN };
        self.last += 1;
        epoll::add(&self.poll, &*fd, EventData::new_u64(self.last), events)?;
        self.entries.insert(self.last, (fd, e));
        Ok(())
    }

    /// (deleted by name: an app's socket is open elsewhere too, so that its closing here would leave it in epoll's list)
    fn leave(&mut self, key: u64) -> Option<(Rc<OwnedFd>, Entry)> {
        let e = self.entries.remove(&key)?;
        let _ = epoll::delete(&self.poll, &*e.0);
        Some(e)
    }

    fn calls(&self) -> impl Iterator<Item = (u64, &Waiting)> {
        self.entries.iter().filter_map(|(k, (_, e))| if let Entry::Call(w) = e { Some((*k, w)) } else { None })
    }

    fn turn(&mut self) -> Result<()> {
        let now = Instant::now();
        let end = self.calls().map(|(_, w)| w.end.map_or(now + LOOK, |e| e.min(now + LOOK))).min();
        let left = end.map(|e| e.saturating_duration_since(now)).map(|l| Timespec { tv_sec: l.as_secs() as i64, tv_nsec: l.subsec_nanos().into() });
        let mut events = [MaybeUninit::<Event>::uninit(); 64];
        let ready: Vec<(u64, bool)> = match epoll::wait(&self.poll, &mut events, left.as_ref()) {
            Ok((ready, _)) => ready.iter().map(|e| (e.data.u64(), { e.flags }.contains(EventFlags::IN))).collect(),
            Err(Errno::INTR) => return Ok(()),
            Err(e) => return Err(Failed::new(format!("epoll: {e}"))),
        };
        // one call of each app in turn: none keeps the others waiting
        for (key, input) in ready {
            self.ready(key, input);
        }
        if end.is_some_and(|e| e <= Instant::now()) {
            self.look();
        }
        Ok(())
    }

    /// Calls whose time is over, and those that nobody waits for any more: a connection then goes on by itself, as after a signal.
    fn look(&mut self) {
        let now = Instant::now();
        let over: Vec<u64> = self.calls().filter(|(_, w)| w.end.is_some_and(|e| e <= now)).map(|(k, _)| k).collect();
        for key in over {
            if let Some((_, Entry::Call(w))) = self.leave(key) {
                let e = if matches!(w.what, What::Connection(_)) { Errno::INPROGRESS } else { Errno::AGAIN };
                self.tell(w.app, w.id, Err(e.into()));
            }
        }
        let waits = |w: &Waiting| self.entries.get(&w.app).is_some_and(|(l, _)| kernel::waits(&**l, w.id));
        let given_up: Vec<u64> = self.calls().filter(|(_, w)| !waits(w)).map(|(k, _)| k).collect();
        for key in given_up {
            self.leave(key);
        }
    }

    fn ready(&mut self, key: u64, input: bool) {
        let Some((fd, e)) = self.entries.get_mut(&key) else { return };
        let fd = fd.clone();
        let result = match e {
            Entry::Program => accept(&fd).and_then(|c| self.enter(c, Entry::Guest)),
            Entry::Door(of, left) => {
                let of = of.clone();
                *left -= 1;
                // (closed after the last: for whoever comes later there is nobody)
                if *left == 0 {
                    self.leave(key);
                }
                accept(&fd).and_then(|c| {
                    answer(&c, &filter::apps())?;
                    self.enter(c, Entry::Zygote(of))
                })
            }
            Entry::Guest => {
                let guest = self.leave(key).map(|(fd, _)| fd);
                guest.map_or(Ok(()), |c| self.guest(c))
            }
            Entry::Broker => self.broker(&fd).inspect_err(|_| drop(self.leave(key))),
            Entry::Zygote(of) => {
                let of = of.clone();
                self.leave(key);
                self.zygote(&fd, of)
            }
            Entry::App(_) if input => {
                // (an error: who called has gone)
                if let Ok(n) = kernel::receive(&*fd) {
                    self.call(key, &fd, &n);
                }
                Ok(())
            }
            // the last process with this filter has ended
            Entry::App(_) => {
                self.leave(key);
                let its: Vec<u64> = self.calls().filter(|(_, w)| w.app == key).map(|(k, _)| k).collect();
                its.into_iter().for_each(|k| drop(self.leave(k)));
                Ok(())
            }
            Entry::Call(_) => {
                self.again(key);
                Ok(())
            }
        };
        if let Err(e) = result {
            say(format!("its socket: {e}"));
        }
    }

    /// Who made a sandbox, the broker, or the network's service.
    fn guest(&mut self, c: Rc<OwnedFd>) -> io::Result<()> {
        let mut b = [0u8; NAME + 5];
        let (n, door) = received(&c, &mut b)?;
        match (door, &b[..n]) {
            (Some(door), [_, _, _, _, shared, name @ ..]) => {
                let of = Of { uid: number(&b, 0)?, shared: *shared != 0, name: String::from_utf8_lossy(name).into() };
                self.enter(door, Entry::Door(of.into(), ZYGOTES))?;
            }
            (None, [BROKER]) => return self.enter(c, Entry::Broker),
            (None, [SOCKET_OF, rest @ ..]) => {
                let cookie = Cookie::from(number(rest, 0)?) | Cookie::from(number(rest, 1)?) << 32;
                self.sockets_of.truncate(SOCKETS_OF - 1);
                self.sockets_of.push_front((cookie, number(rest, 2)?));
            }
            _ => return Err(io::Error::other("a message that is none")),
        }
        answer(&c, &[SERVED]).map(drop)
    }

    fn broker(&mut self, c: &OwnedFd) -> io::Result<()> {
        let mut b = vec![0u8; 64 << 10];
        let n = received(c, &mut b)?.0;
        match &b[..n] {
            [] => Err(io::Error::other("the broker has gone")),
            [ASKED] => answer(c, &[SERVED]).map(drop),
            [ALLOWED, uids @ ..] => {
                self.allowed = (0..uids.len() / 4).map(|i| number(uids, i)).collect::<io::Result<_>>()?;
                // (refused once more later, it is worth a word again)
                self.named.retain(|(uid, _)| !self.allowed.contains(uid));
                Ok(())
            }
            _ => Err(io::Error::other("a word of the broker's that is none")),
        }
    }

    fn zygote(&mut self, c: &OwnedFd, of: Rc<Of>) -> io::Result<()> {
        // nothing else is asked with a listener's ioctls
        let Some(l) = received(c, &mut [0u8; 1])?.1.filter(|l| kernel::is_listener(l)) else {
            return Err(io::Error::other(format!("{}: no filter's listener", of.name)));
        };
        say(format!("{}: its sockets are made here", of.name));
        self.enter(l, Entry::App(of))?;
        answer(c, &[SERVED]).map(drop)
    }

    /// Whether the caller still waited for it.
    fn tell(&self, app: u64, id: u64, result: io::Result<usize>) -> bool {
        self.entries.get(&app).is_some_and(|(l, _)| kernel::tell(&**l, id, &result).is_ok())
    }

    fn call(&mut self, app: u64, l: &OwnedFd, n: &Notice) {
        if n.number as u32 == CALLS.socket {
            // (an error of the caller's: too many descriptors)
            if let Err(e) = make(&n.args).and_then(|s| kernel::give(l, n.id, &s, n.args[1] & CLOSE_ON_EXEC != 0)) {
                self.tell(app, n.id, Err(e));
            }
            return;
        }
        match self.on_socket(app, l, n) {
            Err(e) => drop(self.tell(app, n.id, Err(e))),
            Ok(Next::Tell(v)) => drop(self.tell(app, n.id, Ok(v))),
            Ok(Next::Kernel) => drop(kernel::go_on(l, n.id)),
            Ok(Next::Wait(s, call, what)) => {
                let end = sockopt::socket_timeout(&s, Timeout::Send).ok().flatten().map(|t| Instant::now() + t);
                let too_many = self.calls().filter(|(_, w)| w.app == app).count() >= WAITING;
                if too_many || self.enter(s, Entry::Call(Waiting { app, id: n.id, call, what, end })).is_err() {
                    self.tell(app, n.id, Err(Errno::NOBUFS.into()));
                }
            }
        }
    }

    /// connect, bind, listen, sendto, sendmsg
    fn on_socket(&mut self, app: u64, l: &OwnedFd, n: &Notice) -> io::Result<Next> {
        let call = n.number as u32;
        let s = self.callers.descriptor(n.thread, n.args[0])?;
        let family = match sockopt::socket_domain(&s) {
            Ok(f) => f,
            Err(Errno::NOTSOCK) => return Ok(Next::Kernel),
            Err(e) => return Err(e.into()),
        };
        if family != AddressFamily::INET && family != AddressFamily::INET6 {
            return Ok(Next::Kernel);
        }
        let stream = sockopt::socket_type(&s)? == SocketType::STREAM;
        let protocol = match stream {
            true => Some(Protocol::Tcp),
            false if sockopt::socket_protocol(&s)? == Some(ipproto::UDP) => Some(Protocol::Udp),
            false => None, // (ping: no service is behind it)
        };
        let cookie = sockopt::socket_cookie(&s)?;
        let this = Done { socket: cookie, thread: n.thread, at: n.at };
        let sends = [(CALLS.sendto, 3), (CALLS.sendmsg, 2)].iter().find(|(c, _)| *c == call).map(|(_, at)| n.args[*at] as i32);
        let mut m = match sends {
            Some(_) if stream => return Ok(Next::Kernel), // (its address means nothing: the filter refuses a fast open)
            Some(flags) if flags & ZERO_COPY != 0 => return Err(Errno::OPNOTSUPP.into()),
            Some(_) if call == CALLS.sendto => sent_to(n)?,
            Some(_) => sent_as_message(n)?,
            None if call == CALLS.listen => Message::default(),
            None => Message { address: sockaddr(n, n.args[1], n.args[2] as u32)?, ..Message::default() },
        };
        // what was read and taken is the caller's, no later thread's of its number
        if !kernel::waits(l, n.id) {
            return Err(Errno::SRCH.into());
        }
        if call == CALLS.listen {
            self.owned.add(cookie);
            rustix::net::listen(&s, n.args[1] as i32)?;
            return Ok(Next::Tell(0));
        }
        if protocol == Some(Protocol::Udp) {
            self.owned.add(cookie); // (each of these gives it a port)
        }
        if call == CALLS.bind {
            return self.once(this, Errno::INVAL, kernel::bind_to(&s, &m.address)).map(Next::Tell);
        }
        // (an address of IPv6 on a socket of IPv4: the kernel has an error of its own for it)
        let foreign = family == AddressFamily::INET && m.address.starts_with(&AddressFamily::INET6.as_raw().to_ne_bytes());
        let mut to = protocol.filter(|_| !foreign).map(|p| (p, target(&m.address, sends.is_some())));
        if let Some((p, Target::Loopback(ip, port))) = to {
            if !self.may(app, cookie, p, ip, port)? {
                let nowhere = if p == Protocol::Tcp { self.nowhere.instead_of(&m.address, ip) } else { None };
                m.address = nowhere.ok_or(Errno::CONNREFUSED)?;
                to = None;
            }
        }
        if let Some(flags) = sends {
            return send(s, this, m, flags);
        }
        let (blocks, result) = without_waiting(&s, &m.address)?;
        // the service may have come after the first look; nothing was sent to it yet
        if let Some((Protocol::Tcp, Target::Loopback(ip, port))) = to {
            if !self.may(app, cookie, Protocol::Tcp, ip, port)? {
                let _ = kernel::connect_to(&s, &[0; 16]); // (no family: ends the connection)
                return Err(Errno::CONNREFUSED.into());
            }
        }
        match result {
            Err(e) if blocks && (is(&e, Errno::INPROGRESS) || is(&e, Errno::ALREADY)) => Ok(Next::Wait(s, this, What::Connection(m.address))),
            r => self.once(this, Errno::ISCONN, r).map(Next::Tell),
        }
    }

    /// What CALL's thread hears of its RESULT; BEFORE: the kernel's error for what is done already.
    fn once(&mut self, call: Done, before: Errno, result: io::Result<usize>) -> io::Result<usize> {
        match result {
            Ok(v) => {
                self.done.truncate(WAITING - 1);
                self.done.push_front(call);
                Ok(v)
            }
            // (kept: the next word may be lost as well)
            Err(e) if is(&e, before) && self.done.contains(&call) => Ok(0),
            e => e,
        }
    }

    /// Whether an app may reach who receives at a loopback address. UDP where nobody is goes to the kernel, as an app may do that before its server is there; a service that
    /// takes the port later is reached then, but the app could have taken it itself: so only where it can.
    fn may(&mut self, app: u64, socket: Cookie, p: Protocol, ip: IpAddr, port: u16) -> io::Result<bool> {
        let Some((_, Entry::App(of))) = self.entries.get(&app) else { return Err(Errno::SRCH.into()) };
        let of = of.clone();
        let uid = match self.sockets_of.iter().find(|(c, _)| of.shared && *c == socket) {
            Some((_, uid)) => *uid,
            None => of.uid,
        };
        if self.allowed.contains(&uid) {
            return Ok(true);
        }
        match self.owned.reached(p, ip, port) {
            Ok(Reached::Apps) => return Ok(true),
            Ok(Reached::Nobody) => return Ok(p == Protocol::Udp && (port == 0 || port >= self.free_ports)),
            Ok(Reached::Computer) => self.refused(&of.name, uid, p, ip, port),
            Err(e) => say(format!("the list of sockets: {e}")),
        }
        Ok(false)
    }

    /// A service of the computer: the log and the broker hear of it once.
    fn refused(&mut self, name: &str, uid: u32, p: Protocol, ip: IpAddr, port: u16) {
        if self.named.iter().filter(|(u, _)| *u == uid).count() >= NAMED || !self.named.insert((uid, port)) {
            return;
        }
        say(format!("{name}: refused uid {uid} a service of this computer, {p:?} {ip} {port}"));
        let word = [&[REFUSED][..], &uid.to_le_bytes(), &u32::from(port).to_le_bytes()].concat();
        for (c, e) in self.entries.values() {
            // (one that does not read hears nothing: nobody waits here)
            if matches!(e, Entry::Broker) && rustix::net::send(&**c, &word, SendFlags::NOSIGNAL | SendFlags::DONTWAIT).is_err() {
                say("the broker does not hear");
            }
        }
    }

    /// The socket of a call that waits can be written to: it is connected, or failed, or has room.
    fn again(&mut self, key: u64) {
        let Some((s, Entry::Call(w))) = self.leave(key) else { return };
        let r = match &w.what {
            What::Connection(address) => without_waiting(&*s, address).and_then(|(_, r)| r),
            What::Room(m, flags) => kernel::send(&*s, m, flags | NOW | NO_SIGNAL),
        };
        if r.as_ref().is_err_and(|e| is(e, Errno::ALREADY) || is(e, Errno::AGAIN)) {
            if let Err(e) = self.enter(s, Entry::Call(w)) {
                say(format!("a call that waits: {e}"));
            }
            return;
        }
        let r = match w.what {
            What::Connection(_) => self.once(w.call, Errno::ISCONN, r),
            What::Room(..) => r,
        };
        self.tell(w.app, w.id, r);
    }
}

fn is(e: &io::Error, what: Errno) -> bool {
    e.raw_os_error() == Some(what.raw_os_error())
}

fn answer(c: &OwnedFd, what: &[u8]) -> io::Result<usize> {
    Ok(rustix::net::send(c, what, SendFlags::NOSIGNAL)?)
}

fn accept(s: &OwnedFd) -> io::Result<OwnedFd> {
    Ok(accept_with(s, SocketFlags::CLOEXEC)?)
}

/// A message, and a descriptor that came with it.
fn received(c: &OwnedFd, b: &mut [u8]) -> io::Result<(usize, Option<OwnedFd>)> {
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut with = RecvAncillaryBuffer::new(&mut space);
    let n = recvmsg(c, &mut [io::IoSliceMut::new(b)], &mut with, RecvFlags::CMSG_CLOEXEC | RecvFlags::DONTWAIT)?.bytes;
    let fd = with.drain().find_map(|m| if let RecvAncillaryMessage::ScmRights(mut f) = m { f.next() } else { None });
    Ok((n, fd))
}

/// The I-th number of a message.
fn number(b: &[u8], i: usize) -> io::Result<u32> {
    b.get(4 * i..4 * i + 4).and_then(|n| n.try_into().ok()).map(u32::from_le_bytes).ok_or_else(|| io::Error::other("a message too short"))
}

/// A sockaddr of a caller; the kernel takes none longer than 128 bytes.
fn sockaddr(n: &Notice, at: u64, size: u32) -> io::Result<Vec<u8>> {
    match size {
        0..=128 => kernel::read(n.thread, at, size as usize),
        _ => Err(Errno::INVAL.into()),
    }
}

/// What sendto(socket, data, size, flags, address, size) sends.
fn sent_to(n: &Notice) -> io::Result<Message> {
    if n.args[2] > DATAGRAM as u64 {
        return Err(Errno::MSGSIZE.into());
    }
    Ok(Message { address: sockaddr(n, n.args[4], n.args[5] as u32)?, data: kernel::read(n.thread, n.args[1], n.args[2] as usize)?, control: vec![] })
}

/// What sendmsg(socket, struct msghdr, flags) sends: the structure read once, then what it names.
fn sent_as_message(n: &Notice) -> io::Result<Message> {
    let word = |b: &[u8], at: usize| u64::from_ne_bytes(std::array::from_fn(|i| b[8 * at + i]));
    let h = kernel::read(n.thread, n.args[1], 56)?;
    let (address, pieces, count, control, size) = (word(&h, 0), word(&h, 2), word(&h, 3), word(&h, 4), word(&h, 5));
    if count > PIECES as u64 {
        return Err(Errno::MSGSIZE.into());
    }
    if size > CONTROL as u64 {
        return Err(Errno::NOBUFS.into());
    }
    let mut data = Vec::new();
    for p in kernel::read(n.thread, pieces, 16 * count as usize)?.chunks(16) {
        let (at, size) = (word(p, 0), word(p, 1));
        if size > (DATAGRAM - data.len()) as u64 {
            return Err(Errno::MSGSIZE.into());
        }
        data.extend(kernel::read(n.thread, at, size as usize)?);
    }
    Ok(Message { address: sockaddr(n, address, word(&h, 1) as u32)?, data, control: kernel::read(n.thread, control, size as usize)? })
}

const CLOSE_ON_EXEC: u64 = 0o200_0000; // SOCK_CLOEXEC
const NONBLOCK: u32 = 0o4000; // SOCK_NONBLOCK

/// socket(): what the kernel gives an app without rights, but in the computer's network. TCP, UDP and ping, no other protocol: Landlock knows those alone.
fn make(args: &[u64; 6]) -> io::Result<OwnedFd> {
    let family = AddressFamily::from_raw(args[0] as u16);
    let kind = SocketType::from_raw(args[1] as u32 & 0xf);
    let flags = SocketFlags::from_bits_retain(args[1] as u32 & NONBLOCK) | SocketFlags::CLOEXEC;
    let protocol = match (family, kind, args[2] as u32) {
        (AddressFamily::NETLINK, SocketType::RAW | SocketType::DGRAM, 0) => None, // NETLINK_ROUTE
        (_, SocketType::STREAM, 0 | 6) => Some(ipproto::TCP),
        (_, SocketType::DGRAM, 0 | 17) => Some(ipproto::UDP),
        (AddressFamily::INET, SocketType::DGRAM, 1) => Some(ipproto::ICMP),
        (AddressFamily::INET6, SocketType::DGRAM, 58) => Some(ipproto::ICMPV6),
        (_, SocketType::RAW, _) => return Err(Errno::PERM.into()),
        _ => return Err(Errno::PROTONOSUPPORT.into()),
    };
    Ok(socket_with(family, kind, flags, protocol)?)
}

fn send(s: OwnedFd, this: Done, m: Message, flags: i32) -> io::Result<Next> {
    match kernel::send(&s, &m, flags | NOW | NO_SIGNAL) {
        Err(e) if is(&e, Errno::AGAIN) && flags & NOW == 0 && !fcntl_getfl(&s)?.contains(OFlags::NONBLOCK) => Ok(Next::Wait(s, this, What::Room(m, flags))),
        r => r.map(Next::Tell),
    }
}

/// connect() that does not wait, on a socket whose caller may: whether it does, and what the kernel said. (The flag is the open socket's, so the app's too: it is another
/// for this one call, and nobody else uses a socket that is about to connect.)
fn without_waiting(s: impl AsFd, address: &[u8]) -> io::Result<(bool, io::Result<usize>)> {
    let flags = fcntl_getfl(&s)?;
    if flags.contains(OFlags::NONBLOCK) {
        return Ok((false, kernel::connect_to(s, address)));
    }
    fcntl_setfl(&s, flags | OFlags::NONBLOCK)?;
    let r = kernel::connect_to(&s, address);
    fcntl_setfl(&s, flags)?;
    Ok((true, r))
}
