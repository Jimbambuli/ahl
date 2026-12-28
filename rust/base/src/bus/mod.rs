//! The desktop's D-Bus for a program with one thread that waits (wait::any): the bus is a descriptor like the others. A thread reads the bus and
//! hands every message to the inbox; what is asked, who is listened to and which names are there is state of the one thread that owns the Bus.
//! Nothing here waits for the other side but open() and ask(), and both have a limit.
//!
//! K is the program's own type for what an event is about: a call's answer comes back with the K it was asked with.
//!
//! The other side is not trusted: a signal counts only from the owner of the name that was listened to (a program can send any signal to a
//! connection directly, past its match rules), a body only in the type that is asked for (body()), an answer only once and in time.

mod objects;

pub use objects::{Change, Objects, Props};
pub use zbus::zvariant;
pub use zbus::Message;

use crate::inbox::{inbox, Inbox, Post};
use crate::{wait, About, Failed, Result};
use futures_lite::{future, StreamExt};
use std::collections::{HashMap, VecDeque};
use std::fmt;
use std::os::fd::{AsFd, BorrowedFd};
use std::sync::mpsc::channel;
use std::time::{Duration, Instant};
use zbus::connection::Builder;
use zbus::message::{Flags, Type};
use zbus::{Connection, MessageStream};
use zvariant::{DynamicDeserialize, DynamicType};

const DBUS: &str = "org.freedesktop.DBus";
const DBUS_PATH: &str = "/org/freedesktop/DBus";
/// How long an answer may take where a call names no limit of its own (libdbus' and GDBus' default).
pub const LIMIT: Duration = Duration::from_secs(25);

pub enum Which<'a> {
    Session,
    System,
    /// by its address
    At(&'a str),
}

/// Why a call has no answer.
#[derive(Clone, Debug, PartialEq)]
pub enum CallError {
    /// the other side's (or the bus') error, by its name
    Refused { name: String, text: String },
    /// the limit is over
    Late,
    /// the bus is gone
    Closed,
    /// what was to be sent, or what came, is not of the form it has to have
    Unfit(String),
}

impl CallError {
    /// The error's name on the bus; empty where it is none of the other side's.
    pub fn name(&self) -> &str {
        match self {
            CallError::Refused { name, .. } => name,
            _ => "",
        }
    }
}

impl fmt::Display for CallError {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            CallError::Refused { name, text } => write!(f, "{name}: {text}"),
            CallError::Late => write!(f, "no answer in time"),
            CallError::Closed => write!(f, "the bus is gone"),
            CallError::Unfit(what) => write!(f, "{what}"),
        }
    }
}

fn unfit(e: impl fmt::Display) -> CallError {
    CallError::Unfit(e.to_string())
}

/// The types of MESSAGE's body as they are in its header. (zvariant's Signature is the same for a structure alone and for its members.)
pub fn signature(message: &Message) -> String {
    let bytes: &[u8] = message.data().bytes();
    let number = |at: usize| {
        let b = <[u8; 4]>::try_from(bytes.get(at..at + 4)?).ok()?;
        let n = if bytes[0] == b'l' { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) };
        usize::try_from(n).ok()
    };
    // (an array of structures of a code and a value: a path, a text, a signature or a number)
    let find = || {
        let (mut at, end) = (16, 16 + number(12)?);
        while at < end {
            let (code, kind) = (*bytes.get(at)?, *bytes.get(at + 2)?);
            let (value, next) = match kind {
                b'g' => (at + 4, at + 4 + 1 + usize::from(*bytes.get(at + 4)?) + 1),
                b'u' => (at + 4, at + 8),
                b's' | b'o' => (at + 4, at + 8 + number(at + 4)? + 1),
                _ => return None,
            };
            if (code, kind) == (8, b'g') {
                return String::from_utf8(bytes.get(value + 1..next - 1)?.to_vec()).ok();
            }
            at = next.next_multiple_of(8);
        }
        None
    };
    find().unwrap_or_default()
}

/// The body of MESSAGE, if it is a T: `body::<(String, bool)>(&m)`. (A body that is one structure is read as its members.)
pub fn body<T: for<'d> DynamicDeserialize<'d>>(message: &Message) -> std::result::Result<T, CallError> {
    message.body().deserialize().map_err(unfit)
}

/// An entry of a dictionary of values (a{sv}), if it is there and a T: `entry::<f64>(dict, "rssi")`.
pub fn entry<'a, T: TryFrom<&'a zvariant::Value<'a>>>(dict: &'a zvariant::Value<'a>, key: &str) -> Option<T> {
    let zvariant::Value::Dict(dict) = dict else { return None };
    let (_, value) = dict.iter().find(|(k, _)| matches!(k, zvariant::Value::Str(k) if k.as_str() == key))?;
    let value = if let zvariant::Value::Value(inner) = value { inner } else { value };
    T::try_from(value).ok()
}

/// A method of an object of a service.
#[derive(Clone, Debug)]
pub struct Call<'a> {
    pub service: &'a str,
    pub path: &'a str,
    /// empty: none is named
    pub interface: &'a str,
    pub method: &'a str,
    /// how long the answer may take; none: for as long as the bus is there
    pub limit: Option<Duration>,
    /// the bus may start the service
    pub start: bool,
    /// the service may ask the user (polkit)
    pub interactive: bool,
}

impl<'a> Call<'a> {
    pub fn new(service: &'a str, path: &'a str, interface: &'a str, method: &'a str) -> Call<'a> {
        Call { service, path, interface, method, limit: Some(LIMIT), start: true, interactive: false }
    }

    pub fn within(self, limit: Duration) -> Call<'a> {
        Call { limit: Some(limit), ..self }
    }

    /// Only if the service runs already.
    pub fn no_start(self) -> Call<'a> {
        Call { start: false, ..self }
    }

    fn message(&self, body: &(impl serde::Serialize + DynamicType), answer: bool) -> zbus::Result<Message> {
        let mut m = Message::method_call(self.path, self.method)?.destination(self.service)?;
        if !self.interface.is_empty() {
            m = m.interface(self.interface)?;
        }
        for (set, flag) in [(!answer, Flags::NoReplyExpected), (!self.start, Flags::NoAutoStart), (self.interactive, Flags::AllowInteractiveAuth)] {
            if set {
                m = m.with_flags(flag)?;
            }
        }
        m.build(body)
    }
}

/// Which signals; what is none is any.
#[derive(Clone, Debug, Default)]
pub struct Rule<'a> {
    pub sender: Option<&'a str>,
    pub path: Option<&'a str>,
    /// PATH stands for the objects below it too
    pub below: bool,
    pub interface: Option<&'a str>,
    pub signal: Option<&'a str>,
}

impl Rule<'_> {
    fn text(&self) -> zbus::Result<String> {
        let mut r = zbus::MatchRule::builder().msg_type(Type::Signal);
        if let Some(s) = self.sender {
            r = r.sender(s)?;
        }
        if let Some(p) = self.path {
            r = if self.below { r.path_namespace(p)? } else { r.path(p)? };
        }
        if let Some(i) = self.interface {
            r = r.interface(i)?;
        }
        if let Some(m) = self.signal {
            r = r.member(m)?;
        }
        Ok(r.build().to_string())
    }
}

pub enum Event<K> {
    Answer(K, std::result::Result<Message, CallError>),
    Signal(K, Message),
    /// a watched name has this owner now, or none; first as it is when it is watched, then as it changes
    Owner(K, Option<String>),
    /// a call of another program to this one, which answers it with reply() or refuse(); only after take_calls()
    Call(Message),
    /// the bus is gone, and with it every answer that was awaited; nothing comes any more
    Closed,
}

/// What an answer is for.
enum For<K> {
    Program(K),
    /// ask() waits for it
    Here,
    OwnerOf(String),
    /// a match rule: only an error is worth a word
    Listening,
}

struct Asked<K> {
    what: For<K>,
    end: Option<Instant>,
}

struct Listener<K> {
    number: u32,
    key: K,
    sender: Option<String>,
    path: Option<String>,
    below: bool,
    interface: Option<String>,
    signal: Option<String>,
    rule: String,
}

struct Name<K> {
    owner: Option<String>,
    known: bool,
    watchers: Vec<(u32, K)>,
    /// how many listen to its signals
    listeners: u32,
}

pub struct Bus<K> {
    /// none: there is no bus
    connection: Option<Connection>,
    inbox: Inbox<Option<Message>>,
    asked: HashMap<u32, Asked<K>>,
    listeners: Vec<Listener<K>>,
    names: HashMap<String, Name<K>>,
    ready: VecDeque<Event<K>>,
    /// ask()'s answer
    here: Option<std::result::Result<Message, CallError>>,
    last: u32,
    calls: bool,
    closed: bool,
}

impl<K: Clone> Bus<K> {
    /// A connection of its own to the bus, there within LIMIT.
    pub fn open(which: Which, limit: Duration) -> Result<Bus<K>> {
        let builder = match which {
            Which::Session => Builder::session(),
            Which::System => Builder::system(),
            Which::At(address) => Builder::address(address),
        }
        .about("the bus")?;
        let (post, inbox) = inbox().about("the bus")?;
        let (made, there) = channel();
        std::thread::Builder::new().name("bus".into()).spawn(move || read(builder, &made, &post)).about("the bus")?;
        let connection = there.recv_timeout(limit).map_err(|_| Failed::new("the bus: no answer in time"))?.about("the bus")?;
        Ok(Bus::with(Some(connection), inbox))
    }

    /// The same for a program that goes on without a bus: none that ends, but one that is gone from the start, which refuses every call.
    pub fn open_or_none(which: Which, limit: Duration) -> Result<Bus<K>> {
        Bus::open(which, limit).or_else(|e| {
            eprintln!("{}", e.text);
            Ok(Bus::with(None, inbox().about("the bus")?.1))
        })
    }

    fn with(connection: Option<Connection>, inbox: Inbox<Option<Message>>) -> Bus<K> {
        Bus {
            closed: connection.is_none(),
            connection,
            inbox,
            asked: HashMap::new(),
            listeners: vec![],
            names: HashMap::new(),
            ready: VecDeque::new(),
            here: None,
            last: 0,
            calls: false,
        }
    }

    /// This connection's own name.
    pub fn me(&self) -> String {
        self.connection.as_ref().and_then(|c| c.unique_name()).map(|n| n.to_string()).unwrap_or_default()
    }

    /// Calls of other programs come as Event::Call from now on; before, each is refused: there is no such object.
    pub fn take_calls(&mut self) {
        self.calls = true;
    }

    /// Until when wait::any may wait for this bus.
    pub fn end(&self) -> Option<Instant> {
        if !self.ready.is_empty() {
            return Some(Instant::now());
        }
        self.asked.values().filter_map(|a| a.end).min()
    }

    /// events() has something though the descriptor has not: for a program with several buses, which asks only those that have.
    pub fn due(&self) -> bool {
        !self.ready.is_empty() || self.end().is_some_and(|e| e <= Instant::now())
    }

    /// Asks CALL with the arguments BODY (a tuple; `&()`: none); its answer or why there is none comes as Event::Answer with KEY.
    pub fn call(&mut self, key: K, call: Call, body: &(impl serde::Serialize + DynamicType)) {
        if let Err(e) = self.send_call(For::Program(key.clone()), call, body) {
            self.ready.push_back(Event::Answer(key, Err(e)));
        }
    }

    /// The same without an answer, whatever becomes of it.
    pub fn tell(&mut self, call: Call, body: &(impl serde::Serialize + DynamicType)) {
        let _ = call.message(body, false).map_err(unfit).and_then(|m| self.send(&m));
    }

    /// Asks CALL and waits for the answer: for what is asked before a program serves. Events that come meanwhile are kept.
    pub fn ask(&mut self, call: Call, body: &(impl serde::Serialize + DynamicType)) -> std::result::Result<Message, CallError> {
        self.here = None;
        self.send_call(For::Here, call, body)?;
        loop {
            self.take();
            if let Some(answer) = self.here.take() {
                return answer;
            }
            if self.closed {
                return Err(CallError::Closed);
            }
            let end = self.asked.values().filter_map(|a| a.end).min();
            wait::any(&[self.inbox.as_fd()], end).map_err(unfit)?;
        }
    }

    fn send_call(&mut self, what: For<K>, call: Call, body: &(impl serde::Serialize + DynamicType)) -> std::result::Result<(), CallError> {
        let m = call.message(body, true).map_err(unfit)?;
        self.send(&m)?;
        // (the answer cannot be missed: this thread alone takes from the inbox)
        self.asked.insert(m.primary_header().serial_num().get(), Asked { what, end: call.limit.and_then(|l| Instant::now().checked_add(l)) });
        Ok(())
    }

    fn send(&self, m: &Message) -> std::result::Result<(), CallError> {
        let Some(connection) = self.connection.as_ref().filter(|_| !self.closed) else { return Err(CallError::Closed) };
        future::block_on(connection.send(m)).map_err(|e| match e {
            zbus::Error::InputOutput(_) => CallError::Closed,
            e => unfit(e),
        })
    }

    /// Hands on the signals of RULE as Event::Signal with KEY, for as long as the number returned is not given to forget(). A sender that is a
    /// name of a service: from whoever owns it when the signal comes.
    pub fn listen(&mut self, key: K, rule: &Rule) -> Result<u32> {
        let own = |s: Option<&str>| s.map(str::to_string);
        let text = rule.text().about("a match rule")?;
        self.dbus(For::Listening, "AddMatch", &text);
        if let Some(name) = rule.sender.filter(|s| is_service(s)) {
            self.name(name).listeners += 1;
        }
        self.last += 1;
        self.listeners.push(Listener {
            number: self.last,
            key,
            sender: own(rule.sender),
            path: own(rule.path),
            below: rule.below,
            interface: own(rule.interface),
            signal: own(rule.signal),
            rule: text,
        });
        Ok(self.last)
    }

    /// Hands on who owns NAME as Event::Owner with KEY, for as long as the number returned is not given to forget().
    pub fn watch(&mut self, key: K, name: &str) -> Result<u32> {
        if zbus::names::WellKnownName::try_from(name).is_err() && zbus::names::UniqueName::try_from(name).is_err() {
            return Err(Failed::new(format!("{name}: no name of the bus")));
        }
        self.last += 1;
        let number = self.last;
        let n = self.name(name);
        n.watchers.push((number, key.clone()));
        if n.known {
            let owner = n.owner.clone();
            self.ready.push_back(Event::Owner(key, owner));
        }
        Ok(number)
    }

    /// Ends what listen() or watch() returned NUMBER for.
    pub fn forget(&mut self, number: u32) {
        if let Some(i) = self.listeners.iter().position(|l| l.number == number) {
            let l = self.listeners.remove(i);
            self.dbus(For::Listening, "RemoveMatch", &l.rule);
            if let Some(n) = l.sender.and_then(|s| self.names.get_mut(&s)) {
                n.listeners -= 1;
            }
        }
        for n in self.names.values_mut() {
            n.watchers.retain(|w| w.0 != number);
        }
        let unused: Vec<String> = self.names.iter().filter(|(_, n)| n.listeners == 0 && n.watchers.is_empty()).map(|(name, _)| name.clone()).collect();
        for name in unused {
            self.names.remove(&name);
            self.dbus(For::Listening, "RemoveMatch", &owner_rule(&name));
        }
    }

    /// NAME, whose owner is asked for and followed from the first use on.
    fn name(&mut self, name: &str) -> &mut Name<K> {
        if !self.names.contains_key(name) {
            // (in this order: a change after the answer is not missed, and what a call made after this one brings about comes after the answer)
            self.dbus(For::Listening, "AddMatch", &owner_rule(name));
            self.dbus(For::OwnerOf(name.into()), "GetNameOwner", name);
        }
        let known = self.closed;
        self.names.entry(name.into()).or_insert_with(|| Name { owner: None, known, watchers: vec![], listeners: 0 })
    }

    fn dbus(&mut self, what: For<K>, method: &str, argument: &str) {
        let _ = self.send_call(what, Call { limit: None, ..Call::new(DBUS, DBUS_PATH, DBUS, method) }, &(argument,));
    }

    /// Answers the call M with BODY.
    pub fn reply(&self, m: &Message, body: &(impl serde::Serialize + DynamicType)) -> std::result::Result<(), CallError> {
        if m.primary_header().flags().contains(Flags::NoReplyExpected) {
            return Ok(());
        }
        let answer = Message::method_return(&m.header()).and_then(|b| b.build(body)).map_err(unfit)?;
        self.send(&answer)
    }

    /// Answers the call M with the error NAME.
    pub fn refuse(&self, m: &Message, name: &str, text: &str) -> std::result::Result<(), CallError> {
        if m.primary_header().flags().contains(Flags::NoReplyExpected) {
            return Ok(());
        }
        let answer = Message::error(&m.header(), name).and_then(|b| b.build(&(text,))).map_err(unfit)?;
        self.send(&answer)
    }

    /// A signal of this program's object PATH.
    pub fn emit(&self, path: &str, interface: &str, signal: &str, body: &(impl serde::Serialize + DynamicType)) -> std::result::Result<(), CallError> {
        let m = Message::signal(path, interface, signal).and_then(|b| b.build(body)).map_err(unfit)?;
        self.send(&m)
    }

    /// All that has come, without waiting; answers whose time is over are among it.
    pub fn events(&mut self) -> Vec<Event<K>> {
        self.take();
        self.ready.drain(..).collect()
    }

    fn take(&mut self) {
        for m in self.inbox.take() {
            match m {
                Some(m) => self.message(m),
                None => self.close(),
            }
        }
        let now = Instant::now();
        let late: Vec<u32> = self.asked.iter().filter(|(_, a)| a.end.is_some_and(|e| e <= now)).map(|(n, _)| *n).collect();
        for n in late {
            self.answered(n, Err(CallError::Late));
        }
    }

    fn close(&mut self) {
        self.closed = true;
        let open: Vec<u32> = self.asked.keys().copied().collect();
        for n in open {
            self.answered(n, Err(CallError::Closed));
        }
        let names: Vec<String> = self.names.keys().cloned().collect();
        for n in names {
            self.owner(&n, None);
        }
        self.ready.push_back(Event::Closed);
    }

    fn answered(&mut self, number: u32, answer: std::result::Result<Message, CallError>) {
        // (not asked, or its time was over)
        let Some(Asked { what, .. }) = self.asked.remove(&number) else { return };
        match what {
            For::Program(key) => self.ready.push_back(Event::Answer(key, answer)),
            For::Here => self.here = Some(answer),
            For::OwnerOf(name) => self.owner(&name, answer.and_then(|m| body::<String>(&m)).ok()),
            For::Listening => {
                if let Err(e @ CallError::Refused { .. }) = answer {
                    eprintln!("the bus: {e}");
                }
            }
        }
    }

    fn owner(&mut self, name: &str, owner: Option<String>) {
        let Some(n) = self.names.get_mut(name) else { return };
        if n.known && n.owner == owner {
            return;
        }
        (n.known, n.owner) = (true, owner.clone());
        for (_, key) in &n.watchers {
            self.ready.push_back(Event::Owner(key.clone(), owner.clone()));
        }
    }

    fn message(&mut self, m: Message) {
        let header = m.header();
        match header.message_type() {
            Type::MethodReturn | Type::Error => {
                let Some(number) = header.reply_serial() else { return };
                let answer = match header.error_name() {
                    Some(name) => Err(CallError::Refused { name: name.to_string(), text: first_text(&m) }),
                    None => Ok(m.clone()),
                };
                self.answered(number.get(), answer);
            }
            Type::MethodCall if self.calls => self.ready.push_back(Event::Call(m.clone())),
            Type::MethodCall => {
                let _ = self.refuse(&m, "org.freedesktop.DBus.Error.UnknownObject", "no such object");
            }
            Type::Signal => self.signal(&m),
        }
    }

    fn signal(&mut self, m: &Message) {
        let header = m.header();
        let (Some(sender), Some(path), Some(interface), Some(member)) = (header.sender(), header.path(), header.interface(), header.member()) else {
            return;
        };
        let (sender, path) = (sender.as_str(), path.as_str());
        if sender == DBUS && interface.as_str() == DBUS && member.as_str() == "NameOwnerChanged" {
            if let Ok((name, _, new)) = body::<(String, String, String)>(m) {
                self.owner(&name, Some(new).filter(|n| !n.is_empty()));
            }
        }
        let is = |wanted: &Option<String>, there: &str| wanted.as_ref().is_none_or(|w| w == there);
        for l in &self.listeners {
            let from = l.sender.as_ref().is_none_or(|s| s == sender || self.names.get(s).is_some_and(|n| n.owner.as_deref() == Some(sender)));
            let at = l.path.as_ref().is_none_or(|p| path == p || (l.below && is_below(path, p)));
            if from && at && is(&l.interface, interface) && is(&l.signal, member) {
                self.ready.push_back(Event::Signal(l.key.clone(), m.clone()));
            }
        }
    }
}

impl<K> AsFd for Bus<K> {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.inbox.as_fd()
    }
}

impl<K> Drop for Bus<K> {
    /// Ends the thread that reads.
    fn drop(&mut self) {
        if let Some(c) = self.connection.take() {
            let _ = future::block_on(c.close());
        }
    }
}

/// The thread of a bus: connects and hands on what comes until the end, which is a None. (It runs zbus' tasks too, which would have one of their own.)
fn read(builder: Builder, made: &std::sync::mpsc::Sender<zbus::Result<Connection>>, post: &Post<Option<Message>>) {
    let connection = match future::block_on(builder.internal_executor(false).build()) {
        Ok(c) => c,
        Err(e) => {
            let _ = made.send(Err(e));
            return;
        }
    };
    // (listening before anything is asked)
    let mut messages = MessageStream::from(&connection);
    if made.send(Ok(connection.clone())).is_err() {
        let _ = future::block_on(connection.close()); // too late
        return;
    }
    let tasks = connection.executor().clone();
    drop(connection);
    let hand_on = async {
        while let Some(Ok(m)) = messages.next().await {
            if !post.send(Some(m)) {
                return;
            }
        }
        post.send(None);
    };
    let run = async {
        loop {
            tasks.tick().await;
        }
    };
    future::block_on(future::or(hand_on, run));
}

/// PATH is an object below ABOVE.
pub fn is_below(path: &str, above: &str) -> bool {
    path.strip_prefix(above).is_some_and(|rest| above == "/" || rest.starts_with('/'))
}

/// A name a service has, not the one the bus gave its connection, and not the bus' own.
fn is_service(name: &str) -> bool {
    !name.starts_with(':') && name != DBUS
}

fn owner_rule(name: &str) -> String {
    format!("type='signal',sender='{DBUS}',path='{DBUS_PATH}',interface='{DBUS}',member='NameOwnerChanged',arg0='{name}'")
}

/// An error's text: the first of its arguments, if that is one.
fn first_text(m: &Message) -> String {
    let body = m.body();
    let fields = body.deserialize::<zvariant::Structure>().map(zvariant::Structure::into_fields).unwrap_or_default();
    match fields.first() {
        Some(zvariant::Value::Str(s)) => s.to_string(),
        _ => String::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_structure_alone_and_its_members() {
        let of = |body: &dyn Fn(zbus::message::Builder) -> zbus::Result<Message>| {
            let calls =
                ["C", "Longer", "TheLongestOfThem"].map(|m| Message::method_call("/a/b", m).unwrap().interface("a.B").unwrap().destination("c.D").unwrap());
            let all = calls.map(|c| signature(&body(c).unwrap()));
            assert!(all[0] == all[1] && all[1] == all[2]);
            all[0].clone()
        };
        assert_eq!((&*of(&|b| b.build(&(true, "x"))), &*of(&|b| b.build(&((true, "x"),)))), ("bs", "(bs)"));
        assert_eq!((&*of(&|b| b.build(&())), &*of(&|b| b.build(&("x",))), &*of(&|b| b.build(&(vec![(1u8, 2i64)],)))), ("", "s", "a(yx)"));
        assert_eq!(of(&|b| b.build(&((1u8,), (2u8,)))), "(y)(y)");
    }
}
