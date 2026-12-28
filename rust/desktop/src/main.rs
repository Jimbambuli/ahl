//! ahl_desktop SOCKET: the desktop's D-Bus for the broker in the device ART (ahl.DesktopBridge). A process of the desktop's side, started by the
//! broker: it connects to the socket the broker listens on and ends with it. Frames: frame.rs; the values in them: value.rs. An answer starts with
//! 'R', an error with 'E' + name + message.
//! Connections and registrations have the numbers the broker gave them, so that it can make them again in a new helper.
//!
//! ahl_desktop ask SECONDS QUESTION: one question to the desktop, for AHL's start (ask.rs).

#![forbid(unsafe_code)]

mod ask;
mod export;
mod frame;
mod value;

use base::bus::zvariant::ObjectPath;
use base::bus::{is_below, Bus, Call, CallError, Event, Message, Rule, Which, LIMIT};
use base::inbox::{inbox, Inbox, Post};
use base::wire::Reader;
use base::{wait, About, Failed, Result};
use export::{Interface, Verdict};
use frame::Frame;
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::os::fd::{AsFd, OwnedFd};
use std::process::ExitCode;
use std::time::{Duration, Instant};
use value::{arguments, string, Out};

const BUS_LIMIT: Duration = Duration::from_secs(10);

fn main() -> ExitCode {
    base::ended("ahl_desktop", run())
}

fn run() -> Result<()> {
    let args: Vec<String> = std::env::args_os().skip(1).map(|a| a.to_string_lossy().into_owned()).collect();
    match &args[..] {
        [word, question @ ..] if word == "ask" => ask::run(question),
        [path] => {
            let broker = socket_with(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).about("a socket")?;
            connect(&broker, &SocketAddrUnix::new(&**path).about("the broker's socket")?).about("the broker's socket")?;
            Desktop::new(broker)?.serve()
        }
        _ => Err(Failed { status: 2, text: "usage: SOCKET | ask SECONDS QUESTION".into() }),
    }
}

/// The broker's operations, by their codes.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Operation {
    Connect = 1,
    Close,
    Call,
    Subscribe,
    Unsubscribe,
    Watch,
    Export,
    Unexport,
    ExportSubtree,
    UnexportSubtree,
    UniqueName,
    Reply,
    Error,
    Emit,
}

impl TryFrom<u32> for Operation {
    type Error = Refusal;

    fn try_from(code: u32) -> std::result::Result<Operation, Refusal> {
        use Operation::*;
        const ALL: [Operation; 14] =
            [Connect, Close, Call, Subscribe, Unsubscribe, Watch, Export, Unexport, ExportSubtree, UnexportSubtree, UniqueName, Reply, Error, Emit];
        ALL.into_iter().find(|o| *o as u32 == code).ok_or_else(|| Refusal::arguments("no such operation"))
    }
}

/// The codes of what the broker gets.
const ANSWER: u32 = 0;
const ON_SIGNAL: u32 = 101;
const ON_NAME: u32 = 102;
const ON_CALL: u32 = 103;

/// Why an operation is not done: the name and the text of the broker's Dbus.Error.
struct Refusal(String, String);

impl Refusal {
    fn arguments(text: &str) -> Refusal {
        Refusal("org.freedesktop.DBus.Error.InvalidArgs".into(), format!("ahl: {text}"))
    }
}

impl From<Failed> for Refusal {
    fn from(e: Failed) -> Refusal {
        Refusal::arguments(&e.text)
    }
}

impl From<CallError> for Refusal {
    fn from(e: CallError) -> Refusal {
        let name = match &e {
            CallError::Refused { name, text } => return Refusal(name.clone(), text.clone()),
            CallError::Late => "Timeout",
            CallError::Closed => "Disconnected",
            CallError::Unfit(_) => "InvalidArgs",
        };
        Refusal(format!("org.freedesktop.DBus.Error.{name}"), e.to_string())
    }
}

type Done = std::result::Result<Out, Refusal>;

/// An answer without a value.
fn done() -> Out {
    let mut out = Out::default();
    out.u8(b'R');
    out
}

/// What an event of a bus is about.
#[derive(Clone)]
enum On {
    /// the answer to the broker's operation with this id
    Asked(u32),
    /// a signal or an owner for the registration with this number
    Registered(i32),
}

enum What {
    /// a signal or a name, by the bus' number for it
    Bus(u32),
    /// subtree: the objects below PATH too, whatever their names
    Object { path: String, subtree: bool, interfaces: Vec<Interface> },
}

struct Registration {
    connection: i32,
    what: What,
}

/// A connection that was asked for: the id of the operation, its number and what became of it.
type Opened = (u32, i32, Result<Bus<On>>);

struct Desktop {
    broker: OwnedFd,
    buses: BTreeMap<i32, Bus<On>>,
    opening: Post<Opened>,
    opened: Inbox<Opened>,
    registrations: BTreeMap<i32, Registration>,
    /// calls to the broker's objects it has not answered yet, with their connections
    calls: HashMap<i32, (i32, Message)>,
    last_call: i32,
    ended: bool,
}

impl Desktop {
    fn new(broker: OwnedFd) -> Result<Desktop> {
        let (opening, opened) = inbox().about("an inbox")?;
        let (buses, registrations, calls) = (BTreeMap::new(), BTreeMap::new(), HashMap::new());
        Ok(Desktop { broker, buses, opening, opened, registrations, calls, last_call: 0, ended: false })
    }

    fn serve(mut self) -> Result<()> {
        while !self.ended {
            let fds: Vec<_> = [self.broker.as_fd(), self.opened.as_fd()].into_iter().chain(self.buses.values().map(|b| b.as_fd())).collect();
            let ready = wait::any(&fds, self.buses.values().filter_map(|b| b.end()).min()).about("waiting")?;
            let now = Instant::now();
            let mut events = vec![];
            for ((number, bus), ready) in self.buses.iter_mut().zip(&ready[2..]) {
                if ready.input || bus.end().is_some_and(|e| e <= now) {
                    events.extend(bus.events().into_iter().map(|e| (*number, e)));
                }
            }
            for (connection, event) in events {
                self.event(connection, event)?;
            }
            for (id, number, bus) in self.opened.take() {
                let made = bus.map(|mut b| {
                    b.take_calls();
                    self.close(number);
                    self.buses.insert(number, b);
                });
                self.answer(id, made.map(|()| done()).map_err(|e| Refusal("org.freedesktop.DBus.Error.NoServer".into(), e.text)))?;
            }
            if ready[0].input {
                let Some(f) = frame::receive(&self.broker)? else { return Ok(()) };
                if let Some(answer) = self.operation(&f).transpose() {
                    self.answer(f.id, answer)?;
                }
            }
        }
        Ok(())
    }

    // ---- to the broker

    fn answer(&mut self, id: u32, answer: Done) -> Result<()> {
        let answer = answer.and_then(|o| if o.fds.len() > frame::MAX_FDS { Err(Refusal::arguments("too many descriptors")) } else { Ok(o) });
        let out = answer.unwrap_or_else(|Refusal(name, text)| {
            let mut out = Out::default();
            out.u8(b'E').string(&name).string(&text);
            out
        });
        self.send(id, ANSWER, out)
    }

    fn send(&mut self, id: u32, code: u32, out: Out) -> Result<()> {
        self.ended |= !frame::send(&self.broker, &Frame { id, code, body: out.bytes, fds: out.fds })?;
        Ok(())
    }

    fn event(&mut self, connection: i32, event: Event<On>) -> Result<()> {
        match event {
            Event::Answer(On::Asked(id), answer) => {
                let mut out = done();
                let answer = answer.map_err(Refusal::from).and_then(|m| Ok(out.message(&m, true)?)).map(|()| out);
                self.answer(id, answer)
            }
            Event::Signal(On::Registered(number), m) => {
                let header = m.header();
                let (Some(path), Some(interface), Some(member)) = (header.path(), header.interface(), header.member()) else { return Ok(()) };
                let mut out = Out::default();
                out.i32(number).string(path).string(interface).string(member);
                match out.message(&m, false) {
                    Ok(()) => self.send(0, ON_SIGNAL, out),
                    Err(e) => {
                        eprintln!("ahl_desktop: the signal {interface}.{member}: {}", e.text);
                        Ok(())
                    }
                }
            }
            Event::Owner(On::Registered(number), owner) => {
                let mut out = Out::default();
                out.i32(number).u8(owner.is_some().into());
                self.send(0, ON_NAME, out)
            }
            Event::Call(m) => self.called(connection, m),
            _ => Ok(()),
        }
    }

    /// A call of another program of the desktop to an object of the broker's.
    fn called(&mut self, connection: i32, m: Message) -> Result<()> {
        let header = m.header();
        let Some(path) = header.path().map(|p| p.as_str()) else { return Ok(()) };
        let objects = || {
            self.registrations.iter().filter(|(_, r)| r.connection == connection).filter_map(|(n, r)| match &r.what {
                What::Object { path, subtree, interfaces } => Some((*n, &**path, *subtree, interfaces)),
                What::Bus(_) => None,
            })
        };
        let at = |is: &dyn Fn(&str, bool) -> bool| -> Vec<(i32, &Interface)> {
            objects().filter(|(_, p, subtree, _)| is(p, *subtree)).flat_map(|(n, _, _, all)| all.iter().map(move |i| (n, i))).collect()
        };
        // (an object of its own goes before those of a subtree)
        let mut here = at(&|p, subtree| p == path && !subtree);
        if here.is_empty() {
            here = at(&|p, subtree| subtree && (p == path || is_below(path, p)));
        }
        let above = if path == "/" { "" } else { path };
        let below: BTreeSet<&str> =
            objects().filter_map(|(_, p, _, _)| p.strip_prefix(above)?.strip_prefix('/')?.split('/').next().filter(|n| !n.is_empty())).collect();
        let verdict = export::call(&m, &here, &below);
        let Some(bus) = self.buses.get(&connection) else { return Ok(()) };
        let sent = match verdict {
            Verdict::Nothing => bus.reply(&m, &()),
            Verdict::Text(text) => bus.reply(&m, &(text,)),
            Verdict::Refuse(name, text) => bus.refuse(&m, &format!("org.freedesktop.DBus.Error.{name}"), &text),
            Verdict::Broker(number) => {
                let mut out = Out::default();
                self.last_call = self.last_call.wrapping_add(1);
                out.i32(number).i64(call_number(self.last_call)).string(path);
                out.string(header.interface().map(|i| i.as_str()).unwrap_or_default()).string(header.member().map(|m| m.as_str()).unwrap_or_default());
                match out.message(&m, true) {
                    Ok(()) if out.fds.len() <= frame::MAX_FDS => {
                        drop(header);
                        self.calls.insert(self.last_call, (connection, m));
                        return self.send(0, ON_CALL, out);
                    }
                    _ => bus.refuse(&m, "org.freedesktop.DBus.Error.InvalidArgs", "arguments that cannot be handed on"),
                }
            }
        };
        if let Err(e) = sent {
            eprintln!("ahl_desktop: an answer: {e}");
        }
        Ok(())
    }

    // ---- the broker's operations

    /// The answer to the operation F; none: it comes later.
    fn operation(&mut self, f: &Frame) -> std::result::Result<Option<Out>, Refusal> {
        let (what, mut r) = (Operation::try_from(f.code)?, Reader::new(&f.body));
        let first = r.i64()?;
        if let Operation::Reply | Operation::Error = what {
            return self.reply(first, what, &mut r, &f.fds).map(Some);
        }
        let number = i32::try_from(first).map_err(|_| Refusal::arguments("no such connection"))?;
        if what == Operation::Connect {
            self.open(f.id, number, &mut r)?;
            return Ok(None);
        }
        let Some(bus) = self.buses.get_mut(&number) else { return Err(Refusal::arguments("no such connection")) };
        let mut out = done();
        match what {
            Operation::Close => self.close(number),
            Operation::UniqueName => {
                out.string(&bus.me());
            }
            Operation::Call => {
                let [service, path, interface, method, signature] = texts(&mut r)?;
                let body = arguments(&mut r, &signature, &f.fds)?;
                let limit = match r.i32()? {
                    i32::MAX => None,
                    ms => Some(u64::try_from(ms).map_or(LIMIT, Duration::from_millis)),
                };
                bus.call(On::Asked(f.id), Call { limit, interactive: true, ..Call::new(&service, &path, &interface, &method) }, &body);
                return Ok(None);
            }
            Operation::Emit => {
                let [path, interface, signal, signature] = texts(&mut r)?;
                bus.emit(&path, &interface, &signal, &arguments(&mut r, &signature, &f.fds)?)?;
            }
            Operation::Subscribe => {
                let registration = r.i32()?;
                let [sender, path, interface, signal] = [string(&mut r)?, string(&mut r)?, string(&mut r)?, string(&mut r)?];
                let rule = Rule { sender: sender.as_deref(), path: path.as_deref(), below: false, interface: interface.as_deref(), signal: signal.as_deref() };
                let listening = bus.listen(On::Registered(registration), &rule)?;
                self.register(number, registration, What::Bus(listening));
            }
            Operation::Watch => {
                let registration = r.i32()?;
                let name = string(&mut r)?.unwrap_or_default();
                if r.u8()? != 0 {
                    bus.tell(Call::new("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "StartServiceByName"), &(&*name, 0u32));
                }
                let watching = bus.watch(On::Registered(registration), &name)?;
                self.register(number, registration, What::Bus(watching));
            }
            Operation::Export | Operation::ExportSubtree => {
                let registration = r.i32()?;
                let [path, xml] = texts(&mut r)?;
                ObjectPath::try_from(&*path).map_err(|_| Refusal::arguments("no path"))?;
                let interfaces = export::interfaces(&xml)?;
                let taken = |r: &Registration| match &r.what {
                    What::Object { path: p, interfaces: there, .. } => {
                        r.connection == number && *p == path && there.iter().any(|t| interfaces.iter().any(|i| i.name == t.name))
                    }
                    What::Bus(_) => false,
                };
                if self.registrations.iter().any(|(n, r)| *n != registration && taken(r)) {
                    return Err(Refusal("org.freedesktop.DBus.Error.ObjectPathInUse".into(), format!("ahl: {path} has this interface already")));
                }
                self.register(number, registration, What::Object { path, subtree: what == Operation::ExportSubtree, interfaces });
            }
            Operation::Unsubscribe | Operation::Unexport | Operation::UnexportSubtree => self.unregister(number, r.i32()?),
            Operation::Connect | Operation::Reply | Operation::Error => {}
        }
        Ok(Some(out))
    }

    /// Opens the connection NUMBER beside what is served: a bus that does not answer holds nothing up.
    fn open(&mut self, id: u32, number: i32, r: &mut Reader) -> Result<()> {
        let (kind, post) = (r.u8()?, self.opening.clone());
        let address = if kind == 2 { string(r)?.ok_or_else(|| Failed::new("no address of a bus"))? } else { String::new() };
        let opening = move || {
            let which = match kind {
                0 => Which::Session,
                2 => Which::At(&address),
                _ => Which::System,
            };
            post.send((id, number, Bus::open(which, BUS_LIMIT)));
        };
        std::thread::Builder::new().name("open".into()).spawn(opening).about("a connection")?;
        Ok(())
    }

    fn close(&mut self, number: i32) {
        self.buses.remove(&number);
        self.registrations.retain(|_, r| r.connection != number);
        self.calls.retain(|_, (c, _)| *c != number);
    }

    fn register(&mut self, connection: i32, number: i32, what: What) {
        if let Some(Registration { connection, what: What::Bus(n) }) = self.registrations.insert(number, Registration { connection, what }) {
            if let Some(bus) = self.buses.get_mut(&connection) {
                bus.forget(n);
            }
        }
    }

    fn unregister(&mut self, connection: i32, number: i32) {
        if self.registrations.get(&number).is_none_or(|r| r.connection != connection) {
            return;
        }
        if let (Some(Registration { what: What::Bus(n), .. }), Some(bus)) = (self.registrations.remove(&number), self.buses.get_mut(&connection)) {
            bus.forget(n);
        }
    }

    /// The broker's answer to a call to one of its objects.
    fn reply(&mut self, call: i64, what: Operation, r: &mut Reader, fds: &[OwnedFd]) -> Done {
        let here = |n: &i32| call_number(*n) == call;
        let found = Some(call as i32).filter(here).and_then(|n| self.calls.remove(&n));
        let Some((connection, m)) = found else { return Err(Refusal::arguments("no such call")) };
        let Some(bus) = self.buses.get(&connection) else { return Err(Refusal::arguments("no such connection")) };
        const FAILED: &str = "org.freedesktop.DBus.Error.Failed";
        if what == Operation::Error {
            let (name, text) = (string(r)?, string(r)?.unwrap_or_default());
            let sent = bus.refuse(&m, name.as_deref().unwrap_or(FAILED), &text);
            // (a name that is none must not leave the caller without an answer)
            sent.or_else(|_| bus.refuse(&m, FAILED, &text))?;
            return Ok(done());
        }
        let answer = string(r).and_then(|s| arguments(r, &s.unwrap_or_default(), fds));
        match answer {
            Ok(body) => bus.reply(&m, &body)?,
            Err(e) => bus.refuse(&m, FAILED, &format!("ahl: a reply that does not fit its type: {}", e.text))?,
        }
        Ok(done())
    }
}

/// The number of a call for the broker: an answer to a helper before this one is none of this one's.
fn call_number(n: i32) -> i64 {
    (i64::from(std::process::id()) << 32) | i64::from(n)
}

/// The next N texts, null as empty.
fn texts<const N: usize>(r: &mut Reader) -> Result<[String; N]> {
    let mut all = [const { String::new() }; N];
    for t in &mut all {
        *t = string(r)?.unwrap_or_default();
    }
    Ok(all)
}
