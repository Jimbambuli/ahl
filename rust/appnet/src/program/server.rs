//! The loop: the doors, the filters' listeners, and the calls that wait for a connection or for room.

use crate::caller::Callers;
use crate::diag::{Cookie, Protocol};
use crate::filter::{self, CALLS};
use crate::kernel::{self, Notice};
use crate::owned::{Owned, Reached};
use crate::rule::{target, Target};
use crate::say;
use appnet::{listener, NAME, SERVED, ZYGOTES};
use base::{About, Failed, Result};
use rustix::event::epoll::{self, Event, EventData, EventFlags};
use rustix::event::Timespec;
use rustix::fs::{fcntl_getfl, fcntl_setfl, OFlags};
use rustix::io::Errno;
use rustix::net::sockopt::{self, Timeout};
use rustix::net::{
    accept_with, ipproto, recvmsg, send, socket_with, AddressFamily, RecvAncillaryBuffer, RecvAncillaryMessage, RecvFlags, SendFlags, SocketFlags, SocketType,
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
/// Ports of the computer's own that the log names for one sandbox.
const NAMED: usize = 16;
/// Data for one sendto; no datagram is longer.
const DATAGRAM: usize = 65535;
const ZERO_COPY: i32 = 0x400_0000;
const NOW: i32 = 0x40; // MSG_DONTWAIT
const NO_SIGNAL: i32 = 0x4000;

enum Entry {
    /// this program's own socket
    Program,
    /// who made a sandbox, about to say so
    Maker,
    /// a sandbox' door, for so many zygotes more
    Door(Rc<str>, u8),
    /// a zygote, about to send its filter's listener
    Zygote(Rc<str>),
    /// the filter's listener of an app
    App(Rc<str>),
    /// a call that waits
    Call(Waiting),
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
    Room { data: Vec<u8>, flags: i32, address: Vec<u8> },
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
    /// the last calls that went well (Done)
    done: VecDeque<Done>,
    named: HashSet<(Rc<str>, IpAddr, u16)>,
}

pub fn run(sock: &Path) -> Result<Infallible> {
    set_parent_process_death_signal(Some(Signal::KILL)).about("the end with the world")?;
    let mut most = getrlimit(Resource::Nofile);
    most.current = most.maximum;
    setrlimit(Resource::Nofile, most).about("the number of descriptors")?;
    let callers = Callers::new().about("/proc")?;
    let ours = listener(sock)?;
    let poll = epoll::create(epoll::CreateFlags::CLOEXEC).about("epoll")?;
    let mut s = Server { poll, entries: HashMap::new(), last: 0, callers, owned: Owned::new(), done: VecDeque::new(), named: HashSet::new() };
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
            Entry::Program => accept(&fd).and_then(|c| self.enter(c, Entry::Maker)),
            Entry::Door(name, left) => {
                let name = name.clone();
                *left -= 1;
                // (closed after the last: for whoever comes later there is nobody)
                if *left == 0 {
                    self.leave(key);
                }
                accept(&fd).and_then(|c| {
                    send(&c, &filter::apps(), SendFlags::NOSIGNAL)?;
                    self.enter(c, Entry::Zygote(name))
                })
            }
            Entry::Maker => {
                self.leave(key);
                self.maker(&fd)
            }
            Entry::Zygote(name) => {
                let name = name.clone();
                self.leave(key);
                self.zygote(&fd, name)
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
            say(format!("a sandbox' door: {e}"));
        }
    }

    fn maker(&mut self, c: &OwnedFd) -> io::Result<()> {
        let mut name = [0u8; NAME];
        let (n, door) = with_descriptor(c, &mut name)?;
        let name: Rc<str> = String::from_utf8_lossy(&name[..n]).into();
        self.enter(door, Entry::Door(name, ZYGOTES))?;
        send(c, &[SERVED], SendFlags::NOSIGNAL)?;
        Ok(())
    }

    fn zygote(&mut self, c: &OwnedFd, name: Rc<str>) -> io::Result<()> {
        let (_, l) = with_descriptor(c, &mut [0u8; 1])?;
        // nothing else is asked with a listener's ioctls
        if !kernel::is_listener(&l) {
            return Err(io::Error::other(format!("{name}: no filter's listener")));
        }
        self.enter(l, Entry::App(name.clone()))?;
        send(c, &[SERVED], SendFlags::NOSIGNAL)?;
        say(format!("{name}: its sockets are made here"));
        Ok(())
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

    /// connect, bind, listen, sendto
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
        let (address, data) = if call == CALLS.listen {
            (vec![], vec![])
        } else if call != CALLS.sendto {
            (address(n, 1, 2)?, vec![])
        } else if stream {
            return Ok(Next::Kernel); // (its address means nothing: the filter refuses a fast open)
        } else if n.args[3] as i32 & ZERO_COPY != 0 {
            return Err(Errno::OPNOTSUPP.into());
        } else if n.args[2] > DATAGRAM as u64 {
            return Err(Errno::MSGSIZE.into());
        } else {
            (address(n, 4, 5)?, kernel::read(n.thread, n.args[1], n.args[2] as usize)?)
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
            self.owned.add(cookie); // (each of the three gives it a port)
        }
        if call == CALLS.bind {
            return self.once(this, Errno::INVAL, kernel::bind_to(&s, &address)).map(Next::Tell);
        }
        let to = protocol.map(|p| (p, target(&address, call == CALLS.sendto)));
        if let Some((p, Target::Loopback(ip, port))) = to {
            self.may(app, p, ip, port)?;
        }
        if call == CALLS.sendto {
            return sendto(s, this, data, n.args[3] as i32, address);
        }
        let (blocks, result) = without_waiting(&s, &address)?;
        // the service may have come after the first look; nothing was sent to it yet
        if let Some((Protocol::Tcp, Target::Loopback(ip, port))) = to {
            self.may(app, Protocol::Tcp, ip, port).inspect_err(|_| drop(kernel::connect_to(&s, &[0; 16])))?;
            // (no family: ends the connection)
        }
        match result {
            Err(e) if blocks && (is(&e, Errno::INPROGRESS) || is(&e, Errno::ALREADY)) => Ok(Next::Wait(s, this, What::Connection(address))),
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

    /// Whether an app may reach who receives at a loopback address.
    fn may(&mut self, app: u64, p: Protocol, ip: IpAddr, port: u16) -> io::Result<()> {
        match self.owned.reached(p, ip, port) {
            Ok(Reached::Apps) => return Ok(()),
            Ok(Reached::Nobody) => {}
            Ok(Reached::Computer) => self.name(app, p, ip, port),
            Err(e) => say(format!("the list of sockets: {e}")),
        }
        Err(Errno::CONNREFUSED.into())
    }

    fn name(&mut self, app: u64, p: Protocol, ip: IpAddr, port: u16) {
        let Some((_, Entry::App(name))) = self.entries.get(&app) else { return };
        let new = (name.clone(), ip, port);
        if self.named.iter().filter(|(n, ..)| n == name).count() < NAMED && !self.named.contains(&new) {
            say(format!("{name}: refused a service of this computer, {p:?} {ip} {port}"));
            self.named.insert(new);
        }
    }

    /// The socket of a call that waits can be written to: it is connected, or failed, or has room.
    fn again(&mut self, key: u64) {
        let Some((s, Entry::Call(w))) = self.leave(key) else { return };
        let r = match &w.what {
            What::Connection(address) => without_waiting(&*s, address).and_then(|(_, r)| r),
            What::Room { data, flags, address } => kernel::send_to(&*s, data, flags | NOW | NO_SIGNAL, address),
        };
        if r.as_ref().is_err_and(|e| is(e, Errno::ALREADY) || is(e, Errno::AGAIN)) {
            if let Err(e) = self.enter(s, Entry::Call(w)) {
                say(format!("a call that waits: {e}"));
            }
            return;
        }
        let r = match w.what {
            What::Connection(_) => self.once(w.call, Errno::ISCONN, r),
            What::Room { .. } => r,
        };
        self.tell(w.app, w.id, r);
    }
}

fn is(e: &io::Error, what: Errno) -> bool {
    e.raw_os_error() == Some(what.raw_os_error())
}

fn accept(s: &OwnedFd) -> io::Result<OwnedFd> {
    Ok(accept_with(s, SocketFlags::CLOEXEC)?)
}

/// A message with one descriptor.
fn with_descriptor(c: &OwnedFd, b: &mut [u8]) -> io::Result<(usize, OwnedFd)> {
    let mut space = [MaybeUninit::uninit(); rustix::cmsg_space!(ScmRights(1))];
    let mut with = RecvAncillaryBuffer::new(&mut space);
    let n = recvmsg(c, &mut [io::IoSliceMut::new(b)], &mut with, RecvFlags::CMSG_CLOEXEC | RecvFlags::DONTWAIT)?.bytes;
    let fd = with.drain().find_map(|m| if let RecvAncillaryMessage::ScmRights(mut f) = m { f.next() } else { None });
    fd.map(|f| (n, f)).ok_or_else(|| io::Error::other("a message without a descriptor"))
}

/// The sockaddr of a call; the kernel takes none longer than 128 bytes.
fn address(n: &Notice, at: usize, size: usize) -> io::Result<Vec<u8>> {
    match n.args[size] as u32 {
        size @ 0..=128 => kernel::read(n.thread, n.args[at], size as usize),
        _ => Err(Errno::INVAL.into()),
    }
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

fn sendto(s: OwnedFd, this: Done, data: Vec<u8>, flags: i32, address: Vec<u8>) -> io::Result<Next> {
    match kernel::send_to(&s, &data, flags | NOW | NO_SIGNAL, &address) {
        Err(e) if is(&e, Errno::AGAIN) && flags & NOW == 0 && !fcntl_getfl(&s)?.contains(OFlags::NONBLOCK) => {
            Ok(Next::Wait(s, this, What::Room { data, flags, address }))
        }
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
