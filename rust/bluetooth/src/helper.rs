//! The state and the loop: requests of the stack app become calls of BlueZ, BlueZ's answers and changes become replies and events.

use crate::bluez::*;
use crate::bonds::Bonds;
use crate::offers::{advertisement_path, application_path, profile_path, Event};
use crate::protocol::{self, Address, Kind, Request, To, Writer};
use crate::session::{Discovery, Do, Link, Notify, Session};
use crate::view::{device_path, interface, object, View};
use base::bus::zvariant::{DynamicType, OwnedObjectPath, Value};
use base::bus::{body, Bus, Call, CallError, Change, Message, Objects, Which};
use base::{bus, env, message, wait, About, Result};
use rustix::io::Errno;
use std::collections::HashMap;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::time::{Duration, Instant};

/// How long an adapter and its devices may take to come, or to go, one after the other: before that a device that is not there says nothing of
/// its pairing.
const SETTLED: Duration = Duration::from_secs(1);
/// How long the end of the last session may take at BlueZ.
const END: Duration = Duration::from_secs(2);

/// What an event of the bus is about.
#[derive(Clone)]
pub enum Key {
    Owner,
    Changes,
    /// all of BlueZ's objects, of this owner
    All(String),
    Answer(Asked),
    /// StartDiscovery, by its number
    Started(u32),
}

/// What a request asked of BlueZ.
#[derive(Clone)]
pub struct Asked {
    session: u32,
    to: To,
    what: What,
}

#[derive(Clone)]
enum What {
    /// done with BlueZ's answer
    Plain,
    Filter,
    Pair(String),
    Remove(Address),
    Connect(String),
    /// of a characteristic (its path) or a descriptor
    Read(Option<String>),
    Write,
    Subscribe(String),
    Unsubscribe,
    /// something offered, by its number
    Profile(u32),
    Advertisement(u32),
    Application(u32),
}

/// bluetoothd by its name on the bus.
#[derive(Clone, PartialEq, Eq)]
enum BlueZ {
    /// not known yet whether there is one
    Unknown,
    None,
    /// its objects are asked for
    Coming(String),
    There(String),
}

/// How far a request is.
enum Done {
    Now,
    /// its reply comes with BlueZ's answer, or has been sent
    Later,
}

pub struct Helper {
    service: OwnedFd,
    bus: Bus<Key>,
    bluez: BlueZ,
    objects: Objects,
    /// the adapter the stack app was told of last (its path) and what it was told
    adapter: Option<String>,
    told: Option<Writer>,
    bonds: Bonds,
    /// when what BlueZ has is compared with the bonds
    settled: Option<Instant>,
    discovery: Discovery,
    session: Option<Session>,
    /// counts the sessions: what BlueZ answers to an earlier one is not this one's
    sessions: u32,
}

impl Helper {
    pub fn new(service: OwnedFd) -> Result<Helper> {
        let mut bus = Bus::open_or_none(Which::System, crate::OPEN)?;
        bus.take_calls();
        let objects = Objects::new(SERVICE, "/");
        objects.listen(&mut bus, &Key::Changes)?;
        bus.watch(Key::Owner, SERVICE)?;
        Ok(Helper {
            service,
            bus,
            bluez: BlueZ::Unknown,
            objects,
            adapter: None,
            told: None,
            bonds: Bonds::load(env("AHL_BLUETOOTH_BONDS").map(Into::into)),
            settled: None,
            discovery: Discovery::default(),
            session: None,
            sessions: 0,
        })
    }

    pub fn serve(mut self) -> Result<()> {
        let mut buffer = vec![0; protocol::MAX];
        loop {
            // a request waits until it is known what BlueZ has (there or not: the limit of one call)
            let known = matches!(self.bluez, BlueZ::None | BlueZ::There(_));
            let subscribers = self.session.as_ref().map(|s| s.offers.sockets()).unwrap_or_default();
            let mut fds: Vec<BorrowedFd> = vec![self.bus.as_fd()];
            fds.extend(subscribers.iter().map(|s| s.2));
            fds.extend(known.then(|| self.service.as_fd()));
            let end = self.bus.end().into_iter().chain(self.settled).min();
            let ready = wait::any(&fds, end).about("waiting")?;
            let left: Vec<_> = subscribers.iter().zip(&ready[1..]).filter(|(_, r)| r.input).map(|((id, d, _), r)| (*id, d.to_string(), r.closed)).collect();
            let asked = known && ready.last().is_some_and(|r| r.input);

            self.events();
            for (id, device, closed) in left {
                let Some(s) = &mut self.session else { break };
                if let Some(e) = s.offers.unsubscribed(&View(&self.objects), id, &device, closed) {
                    self.event(e);
                }
            }
            if self.settled.is_some_and(|t| t <= Instant::now()) {
                self.settled = None;
                self.compare_bonds(true);
            }
            if !asked {
                continue;
            }
            match message::receive(&self.service, &mut buffer) {
                Ok(Some((n, _))) => match protocol::read(&buffer[..n]) {
                    Some((to, request)) => self.request(to, request),
                    None => eprintln!("ahl_bluetooth: a message without its header"),
                },
                Ok(None) => break,
                Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_bluetooth: the service: {e}"),
                Err(e) if e.kind() == std::io::ErrorKind::ConnectionReset => break,
                Err(e) => return Err(e).about("the service"),
            }
        }
        self.end();
        Ok(())
    }

    /// The service has ended: so does the session, and BlueZ gets the time to hear of it.
    fn end(&mut self) {
        self.end_session();
        if let BlueZ::There(_) = &self.bluez {
            // (its answer to this one says that it has read those before)
            let _ = self.bus.ask(Call::new(SERVICE, "/", "org.freedesktop.DBus.Peer", "Ping").no_start().within(END), &());
        }
    }

    // ---- to the service

    fn send(&self, to: To, status: i32, body: &Writer, fd: Option<OwnedFd>) {
        let sent = match body.message(to, status) {
            Some(m) => message::send(&self.service, &m, fd.as_ref().map(|f| f.as_fd()).as_slice()),
            None => {
                eprintln!("ahl_bluetooth: message {} is too long, not sent", to.kind);
                if to.seq != 0 {
                    self.reply(to, Err(Errno::MSGSIZE));
                }
                return;
            }
        };
        if let Err(e) = sent {
            eprintln!("ahl_bluetooth: the service: {e}"); // (one that is no more is noticed at the next receive)
        }
    }

    fn event(&self, e: Event) {
        self.send(To { kind: e.kind as u32, seq: 0 }, 0, &e.body, e.fd);
    }

    fn tell(&self, kind: Kind, body: &Writer) {
        self.send(To { kind: kind as u32, seq: 0 }, 0, body, None);
    }

    fn reply(&self, to: To, result: std::result::Result<(), Errno>) {
        self.send(to, result.map_or_else(|e| -e.raw_os_error(), |()| 0), &Writer::new(), None);
    }

    /// The reply to a request of a device's GATT server that BlueZ answered: how, and what was read.
    fn reply_att(&self, to: To, status: u8, value: Option<&[u8]>) {
        let mut body = Writer::new();
        body.u8(status);
        if to.kind == Kind::GattRead as u32 {
            body.bytes(value.unwrap_or(&[]));
        }
        self.send(to, 0, &body, None);
    }

    /// The adapter as it is now: as an event if it changed, or as the reply to a request.
    fn tell_adapter(&mut self, reply: Option<To>) {
        let there = matches!(self.bluez, BlueZ::There(_));
        let adapter = View(&self.objects).adapter().filter(|_| there).map(str::to_string);
        if adapter != self.adapter {
            eprintln!("ahl_bluetooth: adapter {}", adapter.as_deref().unwrap_or("gone"));
            // what the session had went with the other one, but the profiles
            for seq in self.discovery.gone() {
                self.reply(To { kind: Kind::DiscoveryStart as u32, seq }, Err(Errno::NETDOWN));
            }
            if let Some(s) = &mut self.session {
                s.offers.withdraw(&mut self.bus, there, None);
                s.lose();
            }
            self.adapter = adapter;
            self.settle();
        }
        let mut body = Writer::new();
        View(&self.objects).write_adapter(&mut body, self.adapter.as_deref());
        if reply.is_some() || self.told.as_ref() != Some(&body) {
            self.send(reply.unwrap_or(To { kind: Kind::Adapter as u32, seq: 0 }), 0, &body, None);
            self.told = Some(body);
        }
    }

    fn tell_device(&self, path: &str) {
        let v = View(&self.objects);
        if self.session.is_some() && v.is_device(self.adapter.as_deref(), path) {
            let mut body = Writer::new();
            v.write_device(&mut body, path);
            self.tell(Kind::Device, &body);
        }
    }

    /// A notification of CHARACTERISTIC (.../dev_X/serviceN/charM).
    fn tell_value(&self, characteristic: &str, value: &[u8]) {
        let v = View(&self.objects);
        let Some(device) = characteristic.rsplitn(3, '/').nth(2).filter(|d| v.is_device(self.adapter.as_deref(), d)) else { return };
        let (address, kind, _) = v.device_address(device);
        let mut body = Writer::new();
        body.address(address, kind).u16(handle(characteristic).unwrap_or(0)).bytes(value);
        self.tell(Kind::GattValue, &body);
    }

    // ---- from the bus

    fn events(&mut self) {
        let all = self.bus.events();
        for e in all {
            match e {
                bus::Event::Owner(_, owner) => self.owner(owner),
                bus::Event::Signal(_, m) => self.changed(&m),
                bus::Event::Answer(Key::All(owner), answer) if self.bluez == BlueZ::Coming(owner.clone()) => self.came(owner, answer),
                bus::Event::Answer(Key::Answer(asked), answer) => self.answered(asked, answer),
                bus::Event::Answer(Key::Started(n), answer) => self.started(n, answer.map(|_| ())),
                bus::Event::Answer(..) => {}
                bus::Event::Call(m) => self.called(&m),
                bus::Event::Closed => {
                    eprintln!("ahl_bluetooth: the bus is gone");
                    self.owner(None);
                }
            }
        }
    }

    fn owner(&mut self, owner: Option<String>) {
        if self.bluez != BlueZ::Unknown {
            eprintln!("ahl_bluetooth: bluetoothd {}", if owner.is_some() { "there" } else { "gone" });
        }
        self.objects.clear();
        self.bluez = match owner {
            Some(o) => {
                self.objects.ask_all(&mut self.bus, Key::All(o.clone()));
                BlueZ::Coming(o)
            }
            None => BlueZ::None,
        };
        self.tell_adapter(None);
    }

    /// BlueZ's objects are there.
    fn came(&mut self, owner: String, answer: std::result::Result<Message, CallError>) {
        if let Err(e) = answer.and_then(|m| self.objects.managed(&m)) {
            eprintln!("ahl_bluetooth: BlueZ's objects: {e}");
        }
        self.bluez = BlueZ::There(owner);
        self.tell_adapter(None);
        self.compare_bonds(false);
        self.settle();
        self.tell_devices();
    }

    fn tell_devices(&self) {
        for d in self.adapter.iter().flat_map(|a| View(&self.objects).devices(a)) {
            self.tell_device(d);
        }
    }

    /// A signal of BlueZ's about its objects.
    fn changed(&mut self, m: &Message) {
        if !matches!(self.bluez, BlueZ::There(_)) {
            self.objects.signal(m); // (all of it is told when everything is there)
            return;
        }
        let removed = body::<(OwnedObjectPath, Vec<String>)>(m).ok().filter(|_| m.header().member().is_some_and(|n| n == "InterfacesRemoved"));
        let before = removed.map(|(path, _)| {
            let v = View(&self.objects);
            let device = v.is_device(self.adapter.as_deref(), &path).then(|| v.device_address(&path));
            (device, v.transport_device(&path).map(str::to_string))
        });
        match self.objects.signal(m) {
            None => {}
            Some(Change::Added(path)) => {
                self.tell_adapter(None);
                self.compare_bonds(false);
                self.tell_device(&path);
                self.transport(&path);
            }
            Some(Change::Removed(path)) => {
                let (device, transport) = before.unwrap_or_default();
                if !self.objects.has(&path, DEVICE) && !self.objects.has(&path, GATT_CHARACTERISTIC) {
                    self.session.iter_mut().for_each(|s| s.removed(&path));
                }
                if self.objects.has(&path, DEVICE) {
                    self.tell_device(&path);
                } else if let Some((address, kind, _)) = device {
                    self.settle();
                    if self.session.is_some() {
                        self.tell(Kind::DeviceGone, Writer::new().address(address, kind));
                    }
                }
                if let Some(d) = transport {
                    self.tell_device(&d);
                }
                self.tell_adapter(None);
            }
            Some(Change::Properties { path, interface, names }) => self.properties(&path, &interface, &names),
        }
    }

    fn properties(&mut self, path: &str, interface: &str, names: &[String]) {
        let has = |name: &str| names.iter().any(|n| n == name);
        let v = View(&self.objects);
        match interface {
            ADAPTER | ADVERTISING => {
                let off = has("Powered") && self.adapter.as_deref() == Some(path) && !v.powered(path);
                if off && self.discovery.off() == Do::Stop {
                    self.quietly(path, ADAPTER, "StopDiscovery"); // (it ended with the power, if BlueZ does as it should)
                }
                self.tell_adapter(None);
            }
            DEVICE => {
                if has("Connected") && !v.is(path, "Connected") {
                    // the link is gone, whoever makes the next
                    self.session.iter_mut().for_each(|s| s.links.retain(|p, l| p != path || *l != Link::There));
                }
                if has("Paired") {
                    self.compare_bonds(false);
                }
                self.tell_device(path);
            }
            BATTERY => self.tell_device(path),
            TRANSPORT => self.transport(path),
            GATT_CHARACTERISTIC if has("Value") => {
                let value = self.objects.value(path, interface, "Value").and_then(bytes);
                let Some(s) = self.session.as_mut().filter(|s| s.notify.contains_key(path)) else { return };
                if let Some(v) = value.and_then(|v| s.changed(path, v)) {
                    self.tell_value(path, &v);
                }
            }
            _ => {}
        }
    }

    /// A media transport came or changed: its device's flags tell of it.
    fn transport(&self, path: &str) {
        if let Some(d) = View(&self.objects).transport_device(path) {
            self.tell_device(d);
        }
    }

    /// A call of one of the program's own objects.
    fn called(&mut self, m: &Message) {
        let bus = &self.bus;
        let bluez = matches!(&self.bluez, BlueZ::There(o) | BlueZ::Coming(o) if m.header().sender().is_some_and(|s| s == o.as_str()));
        let event = match &mut self.session {
            _ if !bluez => {
                let _ = bus.refuse(m, &error("NotPermitted"), "not BlueZ");
                None
            }
            None => {
                let _ = bus.refuse(m, "org.freedesktop.DBus.Error.UnknownObject", "no such object");
                None
            }
            Some(s) => s.offers.call(bus, &View(&self.objects), m),
        };
        if let Some(e) = event {
            self.event(e);
        }
    }

    // ---- the pairings of this world

    fn settle(&mut self) {
        self.settled = Some(Instant::now() + SETTLED);
    }

    /// Forgets the pairings BlueZ does not have any more, whoever makes the next with that device; one of a device it does not have only if
    /// ABSENT: an adapter that is pulled out takes its devices with it, and bluetoothd tells them one by one when it comes.
    fn compare_bonds(&mut self, absent: bool) {
        let Some(adapter) = &self.adapter else { return };
        let v = View(&self.objects);
        self.bonds.forget(|a| v.device(adapter, a).map_or(absent, |d| !v.is(&d, "Paired")));
    }

    // ---- requests

    fn request(&mut self, to: To, request: std::result::Result<Request, Errno>) {
        let result = match request {
            Ok(Request::Hello) => {
                self.end_session();
                self.session = Some(Session::default());
                self.tell_adapter(Some(to));
                self.compare_bonds(false);
                self.settle();
                return;
            }
            Ok(Request::Adapter) => return self.tell_adapter(Some(to)),
            Ok(Request::Bye) => return self.end_session(),
            Err(e) if to.kind == Kind::Hello as u32 => Err(e),
            _ if self.session.is_none() => Err(Errno::PROTO),
            _ if self.adapter.is_none() => Err(Errno::NETDOWN),
            r => r.and_then(|r| self.ask(to, r)),
        };
        match result {
            Ok(Done::Now) => self.reply(to, Ok(())),
            Ok(Done::Later) => {}
            Err(e) => self.reply(to, Err(e)),
        }
    }

    fn call(&mut self, to: To, what: What, call: Call, body: &(impl serde::Serialize + DynamicType)) -> std::result::Result<Done, Errno> {
        self.bus.call(Key::Answer(Asked { session: self.sessions, to, what }), call.no_start(), body);
        Ok(Done::Later)
    }

    /// A call without arguments whose answer is of no interest.
    fn quietly(&mut self, path: &str, interface: &str, method: &str) {
        self.bus.tell(Call::new(SERVICE, path, interface, method).no_start(), &());
    }

    fn ask(&mut self, to: To, request: Request) -> std::result::Result<Done, Errno> {
        let (Some(adapter), Some(s)) = (self.adapter.clone(), &mut self.session) else { return Err(Errno::NETDOWN) };
        let v = View(&self.objects);
        let there = |device: Address| v.device(&adapter, device).ok_or(Errno::NOENT);
        let of_adapter = |interface: &'static str, method: &'static str| Call::new(SERVICE, &adapter, interface, method);
        match request {
            Request::Hello | Request::Adapter | Request::Bye => Err(Errno::INVAL), // (request() has done them)
            Request::PowerOn => self.call(to, What::Plain, of_adapter("org.freedesktop.DBus.Properties", "Set"), &(ADAPTER, "Powered", Value::from(true))),
            Request::DiscoveryStart { transport, duplicates } => {
                self.discovery.want();
                let filter = Ordered(vec![("Transport", Value::from(transport)), ("DuplicateData", duplicates.into())]);
                self.call(to, What::Filter, of_adapter(ADAPTER, "SetDiscoveryFilter"), &(filter,))
            }
            Request::DiscoveryStop => match self.discovery.end() {
                Do::Stop => self.call(to, What::Plain, of_adapter(ADAPTER, "StopDiscovery"), &()),
                _ => Ok(Done::Now),
            },
            Request::DeviceList => {
                self.tell_devices();
                Ok(Done::Now)
            }
            Request::Pair(a) => {
                let device = there(a)?;
                if s.pairing.is_some() {
                    return Err(Errno::INPROGRESS);
                }
                s.pairing = Some(device.clone());
                self.call(to, What::Pair(device.clone()), Call { limit: None, ..Call::new(SERVICE, &device, DEVICE, "Pair") }, &())
            }
            Request::PairCancel(a) => {
                let device = there(a)?;
                self.call(to, What::Plain, Call::new(SERVICE, &device, DEVICE, "CancelPairing"), &())
            }
            Request::Remove(a) => {
                let device = there(a)?;
                if !self.bonds.has(a) {
                    return Err(Errno::PERM); // the desktop's pairing
                }
                self.call(to, What::Remove(a), of_adapter(ADAPTER, "RemoveDevice"), &(object(&device),))
            }
            Request::Connect(a) => {
                let device = there(a)?;
                match s.links.get(&device) {
                    Some(Link::Connecting(_)) => return Err(Errno::INPROGRESS),
                    Some(Link::There) => return Ok(Done::Now),
                    None if v.is(&device, "Connected") => return Ok(Done::Now),
                    None => {}
                }
                s.links.insert(device.clone(), Link::Connecting(to.seq));
                self.call(to, What::Connect(device.clone()), Call { limit: None, ..Call::new(SERVICE, &device, DEVICE, "Connect") }, &())
            }
            Request::Disconnect(a) => {
                let device = there(a)?;
                match s.links.remove(&device) {
                    Some(_) => self.call(to, What::Plain, Call::new(SERVICE, &device, DEVICE, "Disconnect"), &()),
                    None => Ok(Done::Now),
                }
            }
            Request::GattDatabase(a) => {
                let device = there(a)?;
                if !v.is(&device, "ServicesResolved") {
                    return Err(Errno::AGAIN);
                }
                let mut body = Writer::new();
                v.write_database(&mut body, &device);
                self.send(to, 0, &body, None);
                Ok(Done::Later)
            }
            Request::GattRead { device, handle, kind } => {
                let at = v.attribute(&there(device)?, kind, handle).ok_or(Errno::NOENT)?;
                let characteristic = (interface(kind) == GATT_CHARACTERISTIC).then(|| at.clone());
                characteristic.iter().for_each(|c| s.read_begins(c));
                self.call(to, What::Read(characteristic), Call::new(SERVICE, &at, interface(kind), "ReadValue"), &(HashMap::<&str, Value>::new(),))
            }
            Request::GattWrite { device, handle, kind, response, value } => {
                let at = v.attribute(&there(device)?, kind, handle).ok_or(Errno::NOENT)?;
                let mut options = HashMap::new();
                if interface(kind) == GATT_CHARACTERISTIC {
                    options.insert("type", Value::from(if response { "request" } else { "command" }));
                }
                self.call(to, What::Write, Call::new(SERVICE, &at, interface(kind), "WriteValue"), &(value, options))
            }
            Request::GattSubscribe { device, handle, enable } => {
                let at = v.attribute(&there(device)?, protocol::Attribute::Characteristic, handle).ok_or(Errno::NOENT)?;
                let on = s.notify.get(&at).copied();
                let (what, method) = match (enable, on) {
                    (true, Some(Notify::On)) | (false, None) => {
                        self.reply_att(to, 0, None);
                        return Ok(Done::Later);
                    }
                    (true, _) => {
                        s.notify.insert(at.clone(), Notify::Asked);
                        (What::Subscribe(at.clone()), "StartNotify")
                    }
                    (false, _) => {
                        s.notify.remove(&at);
                        (What::Unsubscribe, "StopNotify")
                    }
                };
                self.call(to, what, Call::new(SERVICE, &at, GATT_CHARACTERISTIC, method), &())
            }
            Request::ProfileRegister { profile, uuid, server, authentication, name } => {
                s.offers.add_profile(profile, uuid)?;
                let mut options = Ordered(vec![
                    ("Role", Value::from(if server { "server" } else { "client" })),
                    ("RequireAuthentication", authentication.into()),
                    ("RequireAuthorization", false.into()),
                    ("AutoConnect", false.into()),
                ]);
                if server {
                    options.0.push(("Channel", 0u16.into())); // one of BlueZ's choice (profile.c: BTD_PROFILE_CHAN_AUTO); without it no server
                    if !name.is_empty() {
                        options.0.push(("Name", name.into()));
                    }
                }
                let path = profile_path(profile);
                let body = (object(&path), uuid.to_string(), options);
                self.call(to, What::Profile(profile), Call::new(SERVICE, ROOT, PROFILE_MANAGER, "RegisterProfile"), &body)
            }
            Request::ProfileUnregister(n) => {
                if !s.offers.remove_profile(n) {
                    return Err(Errno::NOENT);
                }
                self.call(to, What::Plain, Call::new(SERVICE, ROOT, PROFILE_MANAGER, "UnregisterProfile"), &(object(&profile_path(n)),))
            }
            Request::ProfileConnect { profile, device } => {
                let uuid = s.offers.profile(profile).ok_or(Errno::NOENT)?;
                let device = there(device)?;
                let connect = Call { limit: None, ..Call::new(SERVICE, &device, DEVICE, "ConnectProfile") };
                self.call(to, What::Plain, connect, &(uuid.to_string(),))
            }
            Request::AdvertiseRegister(n, a) => {
                s.offers.add_advertisement(n, &a)?;
                let path = advertisement_path(n);
                let body = (object(&path), HashMap::<&str, Value>::new());
                self.call(to, What::Advertisement(n), of_adapter(ADVERTISING, "RegisterAdvertisement"), &body)
            }
            Request::AdvertiseUnregister(n) => {
                if !s.offers.remove_advertisement(n) {
                    return Err(Errno::NOENT);
                }
                self.call(to, What::Plain, of_adapter(ADVERTISING, "UnregisterAdvertisement"), &(object(&advertisement_path(n)),))
            }
            Request::ServerAdd(n, all) => {
                s.offers.add_application(n, &all)?;
                let path = application_path(n);
                let body = (object(&path), HashMap::<&str, Value>::new());
                self.call(to, What::Application(n), of_adapter(GATT_MANAGER, "RegisterApplication"), &body)
            }
            Request::ServerRemove(n) => {
                if !s.offers.remove_application(&self.bus, n) {
                    return Err(Errno::NOENT);
                }
                self.call(to, What::Plain, of_adapter(GATT_MANAGER, "UnregisterApplication"), &(object(&application_path(n)),))
            }
            Request::ServerRespond { request, status, value } => s.offers.respond(&self.bus, request, status, &value).map(|()| Done::Now),
            Request::ServerNotify { attribute, device, value } => s.offers.notify(attribute, &device_path(&adapter, device), &value).map(|()| Done::Now),
        }
    }

    // ---- BlueZ's answers

    fn status(&self, e: &CallError) -> Errno {
        if self.adapter.is_none() {
            Errno::NETDOWN
        } else {
            errno(e)
        }
    }

    fn started(&mut self, start: u32, answer: std::result::Result<(), CallError>) {
        let (next, waited) = self.discovery.started(start, answer.is_ok());
        if let (Do::Stop, Some(adapter)) = (next, self.adapter.clone()) {
            self.quietly(&adapter, ADAPTER, "StopDiscovery");
        }
        let result = answer.map_err(|e| {
            eprintln!("ahl_bluetooth: StartDiscovery: {e}");
            self.status(&e)
        });
        for seq in waited {
            self.reply(To { kind: Kind::DiscoveryStart as u32, seq }, result);
        }
    }

    fn answered(&mut self, asked: Asked, answer: std::result::Result<Message, CallError>) {
        let Asked { session, to, what } = asked;
        if let Err(e) = &answer {
            eprintln!("ahl_bluetooth: request {}: {e}", to.kind);
        }
        let result = answer.as_ref().map(|_| ()).map_err(|e| self.status(e));
        let Some(s) = self.session.as_mut().filter(|_| session == self.sessions) else { return self.answered_late(what, answer.is_ok()) };
        let att = |write: bool| answer.as_ref().map_or_else(|e| att_status(e, write), |_| 0);
        let gone = answer.is_err() && self.adapter.is_none();
        match what {
            What::Plain => self.reply(to, result),
            What::Filter => {
                let next = if result.is_ok() { self.discovery.filtered(to.seq) } else { Do::Nothing };
                match (next, self.adapter.clone()) {
                    (Do::Start(n), Some(adapter)) => {
                        self.bus.call(Key::Started(n), Call::new(SERVICE, &adapter, ADAPTER, "StartDiscovery").no_start(), &());
                    }
                    (Do::Wait, ..) => {}
                    (Do::Stopped, ..) => self.reply(to, Err(Errno::CANCELED)),
                    _ => self.reply(to, result),
                }
            }
            What::Pair(device) => {
                s.pairing.take_if(|p| *p == device);
                if result.is_ok() {
                    self.paired(&device);
                }
                self.reply(to, result);
            }
            What::Remove(address) => {
                if result.is_ok() {
                    self.bonds.forget(|a| a == address);
                }
                self.reply(to, result);
            }
            What::Connect(device) => {
                if s.links.get(&device) != Some(&Link::Connecting(to.seq)) {
                    self.answered_late(What::Connect(device), result.is_ok()); // (given up meanwhile)
                    return self.reply(to, Err(Errno::CANCELED));
                }
                match result {
                    Ok(()) => s.links.insert(device, Link::There),
                    Err(_) => s.links.remove(&device),
                };
                self.reply(to, result);
            }
            What::Read(characteristic) => {
                let value = answer.as_ref().ok().and_then(|m| body::<(Vec<u8>,)>(m).ok()).map(|v| v.0);
                let held = characteristic.as_ref().and_then(|c| s.read_ends(c, value.as_deref()));
                if let (Some(c), Some(h)) = (characteristic, held) {
                    self.tell_value(&c, &h);
                }
                if gone {
                    self.reply(to, result)
                } else {
                    self.reply_att(to, att(false), value.as_deref())
                }
            }
            What::Write => {
                if gone {
                    self.reply(to, result)
                } else {
                    self.reply_att(to, att(true), None)
                }
            }
            What::Subscribe(c) => {
                // "InProgress": BlueZ notifies this connection already
                let on = answer.as_ref().map_or_else(in_progress, |_| true);
                if let Some(n) = s.notify.get_mut(&c) {
                    if on {
                        *n = Notify::On;
                    } else if *n == Notify::Asked {
                        s.notify.remove(&c);
                    }
                }
                if gone {
                    self.reply(to, result)
                } else {
                    self.reply_att(to, if on { 0 } else { att(true) }, None)
                }
            }
            What::Unsubscribe => {
                if gone {
                    self.reply(to, result)
                } else {
                    self.reply_att(to, att(false), None)
                }
            }
            What::Profile(n) => {
                if result.is_err() {
                    s.offers.remove_profile(n);
                }
                self.reply(to, result);
            }
            What::Advertisement(n) => {
                if result.is_err() {
                    s.offers.remove_advertisement(n);
                }
                self.reply(to, result.map_err(|e| if e == Errno::PERM { Errno::USERS } else { e }));
                // "Maximum advertisements reached"
            }
            What::Application(n) => {
                if result.is_err() {
                    s.offers.remove_application(&self.bus, n);
                }
                self.reply(to, result);
            }
        }
    }

    /// An answer nobody waits for any more: what it brought about is undone, unless the session there now has it too.
    fn answered_late(&mut self, what: What, well: bool) {
        let s = self.session.as_ref();
        match what {
            What::Pair(device) if well => self.paired(&device), // this world's, whatever became of its session
            What::Remove(address) if well => self.bonds.forget(|a| a == address),
            What::Connect(device) if well && !s.is_some_and(|s| s.links.contains_key(&device)) => self.quietly(&device, DEVICE, "Disconnect"),
            What::Subscribe(c) if well && !s.is_some_and(|s| s.notify.contains_key(&c)) => self.quietly(&c, GATT_CHARACTERISTIC, "StopNotify"),
            _ => {}
        }
    }

    fn paired(&mut self, device: &str) {
        self.bonds.add(View(&self.objects).device_address(device).0);
    }

    /// Only what the session has at BlueZ ends, not what the desktop or another program has.
    fn end_session(&mut self) {
        self.sessions = self.sessions.wrapping_add(1);
        let stop = self.discovery.end_session() == Do::Stop;
        let Some(mut s) = self.session.take() else { return };
        s.offers.withdraw(&mut self.bus, matches!(self.bluez, BlueZ::There(_)), self.adapter.as_deref());
        let Some(adapter) = self.adapter.clone() else { return };
        s.notify.keys().for_each(|c| self.quietly(c, GATT_CHARACTERISTIC, "StopNotify"));
        s.pairing.iter().for_each(|d| self.quietly(d, DEVICE, "CancelPairing"));
        for d in s.links.keys() {
            eprintln!("ahl_bluetooth: disconnecting {d}");
            self.quietly(d, DEVICE, "Disconnect");
        }
        if stop {
            self.quietly(&adapter, ADAPTER, "StopDiscovery");
        }
    }
}
