//! What the world offers at BlueZ, objects of this program on the bus that BlueZ asks: RFCOMM profiles, advertisements, GATT services. All of
//! it is a session's.

use crate::bluez::*;
use crate::protocol::{Address, AddressType, Advertisement, Attribute, Kind, ServerAttribute, Uuid, Writer};
use crate::view::{interface, object, View};
use base::bus::zvariant::{Fd, ObjectPath, OwnedFd as BusFd, OwnedObjectPath, OwnedValue, Value};
use base::bus::{body, Bus, Call, Message};
use rustix::io::Errno;
use rustix::net::{socketpair, AddressFamily, SendFlags, SocketFlags, SocketType};
use std::collections::{BTreeMap, HashMap};
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};

const OWN: &str = "/io/github/jimbambuli/ahl";
/// The client characteristic configuration, which is BlueZ's own.
const CONFIGURATION: Uuid = Uuid([0, 0, 0x29, 0x02, 0, 0, 0x10, 0, 0x80, 0, 0, 0x80, 0x5F, 0x9B, 0x34, 0xFB]);
/// The most requests of devices that wait for the app's answer.
const MOST_WAITING: usize = 1024;

const PROPERTIES: &str = "org.freedesktop.DBus.Properties";
const MANAGER: &str = "org.freedesktop.DBus.ObjectManager";

pub type Values = Ordered<&'static str, Value<'static>>;
type Options = HashMap<String, OwnedValue>;

/// A message to the stack app, with a descriptor perhaps.
pub struct Event {
    pub kind: Kind,
    pub body: Writer,
    pub fd: Option<OwnedFd>,
}

fn event(kind: Kind, write: impl FnOnce(&mut Writer)) -> Event {
    let mut body = Writer::new();
    write(&mut body);
    Event { kind, body, fd: None }
}

/// An error for BlueZ: its name and text.
type Refusal = (String, String);

fn refusal(name: &str, text: &str) -> Refusal {
    (error(name), text.into())
}

struct Characteristic {
    /// it has notifications or indications
    notifies: bool,
    /// the devices (object paths) that subscribed: the socket BlueZ reads their notifications from
    subscribers: BTreeMap<String, OwnedFd>,
}

struct Offered {
    id: u16,
    kind: Attribute,
    path: String,
    values: Values,
    characteristic: Option<Characteristic>,
}

struct Application {
    root: String,
    attributes: Vec<Offered>,
}

/// A device's read or write that the app has not answered yet.
struct Waiting {
    application: u32,
    read: bool,
    call: Message,
}

#[derive(Default)]
pub struct Offers {
    /// by the caller's numbers
    profiles: BTreeMap<u32, Uuid>,
    advertisements: BTreeMap<u32, Values>,
    applications: BTreeMap<u32, Application>,
    waiting: BTreeMap<u32, Waiting>,
    last: u32,
}

/// One of the program's objects.
enum At<'a> {
    Profile(u32),
    Advertisement(u32, &'a Values),
    Application(&'a Application),
    Attribute(u32, &'a Offered),
}

pub fn profile_path(n: u32) -> String {
    format!("{OWN}/profile{n}")
}
pub fn advertisement_path(n: u32) -> String {
    format!("{OWN}/advertisement{n}")
}
pub fn application_path(n: u32) -> String {
    format!("{OWN}/gatt{n}")
}

impl Offers {
    // ---- what the app wants offered

    pub fn add_profile(&mut self, n: u32, uuid: Uuid) -> Result<(), Errno> {
        if self.profiles.contains_key(&n) {
            return Err(Errno::EXIST);
        }
        self.profiles.insert(n, uuid);
        Ok(())
    }
    pub fn profile(&self, n: u32) -> Option<Uuid> {
        self.profiles.get(&n).copied()
    }
    pub fn remove_profile(&mut self, n: u32) -> bool {
        self.profiles.remove(&n).is_some()
    }

    pub fn add_advertisement(&mut self, n: u32, a: &Advertisement) -> Result<(), Errno> {
        if self.advertisements.contains_key(&n) {
            return Err(Errno::EXIST);
        }
        self.advertisements.insert(n, advertisement(a));
        Ok(())
    }
    pub fn remove_advertisement(&mut self, n: u32) -> bool {
        self.advertisements.remove(&n).is_some()
    }

    /// One service with its characteristics and their descriptors, each after what it belongs to.
    pub fn add_application(&mut self, n: u32, all: &[ServerAttribute]) -> Result<(), Errno> {
        if self.applications.contains_key(&n) {
            return Err(Errno::EXIST);
        }
        let served = |id: u16| self.applications.values().flat_map(|a| &a.attributes).any(|a| a.id == id);
        let root = application_path(n);
        let service = format!("{root}/service");
        let mut characteristic: Option<String> = None;
        let mut attributes: Vec<Offered> = vec![];
        for a in all {
            if attributes.is_empty() != (a.kind == Attribute::Service) || served(a.id) || attributes.iter().any(|b| b.id == a.id) {
                return Err(Errno::INVAL);
            }
            let mut values = Ordered(vec![("UUID", Value::from(a.uuid.to_string()))]);
            let above = |p: &str| ObjectPath::try_from(p.to_string()).map(Value::from).map_err(|_| Errno::INVAL);
            let mut own = None;
            let path = match a.kind {
                Attribute::Service => {
                    values.0.push(("Primary", (a.flags & 1 != 0).into()));
                    service.clone()
                }
                Attribute::Characteristic => {
                    let notifies = a.flags & (property("notify") | property("indicate")) != 0;
                    values.0.push(("Service", above(&service)?));
                    values.0.push(("Flags", flags(Some(a.flags), a.permissions).into()));
                    if notifies {
                        values.0.push(("NotifyAcquired", false.into()));
                    }
                    own = Some(Characteristic { notifies, subscribers: BTreeMap::new() });
                    characteristic.insert(format!("{service}/char{:04x}", a.id)).clone()
                }
                Attribute::Descriptor => {
                    let c = characteristic.as_deref().ok_or(Errno::INVAL)?;
                    if a.uuid == CONFIGURATION {
                        continue;
                    }
                    values.0.push(("Characteristic", above(c)?));
                    values.0.push(("Flags", flags(None, a.permissions).into()));
                    format!("{c}/desc{:04x}", a.id)
                }
            };
            attributes.push(Offered { id: a.id, kind: a.kind, path, values, characteristic: own });
        }
        if attributes.is_empty() {
            return Err(Errno::INVAL);
        }
        self.applications.insert(n, Application { root, attributes });
        Ok(())
    }

    /// Its requests under way are answered as failed.
    pub fn remove_application<K: Clone>(&mut self, bus: &Bus<K>, n: u32) -> bool {
        let there = self.applications.remove(&n).is_some();
        self.waiting.retain(|_, w| {
            if w.application == n {
                let _ = bus.refuse(&w.call, &error("Failed"), "not answered");
            }
            w.application != n
        });
        there
    }

    /// Takes everything back; at BlueZ too, if there is one, what is an adapter's on ADAPTER.
    pub fn withdraw<K: Clone>(&mut self, bus: &mut Bus<K>, bluez: bool, adapter: Option<&str>) {
        let mut tell = |at: &str, interface: &str, method: &str, path: String| {
            bus.tell(Call::new(SERVICE, at, interface, method).no_start(), &(object(&path),));
        };
        if bluez {
            self.profiles.keys().for_each(|n| tell(ROOT, PROFILE_MANAGER, "UnregisterProfile", profile_path(*n)));
        }
        if let (true, Some(at)) = (bluez, adapter) {
            self.advertisements.keys().for_each(|n| tell(at, ADVERTISING, "UnregisterAdvertisement", advertisement_path(*n)));
            self.applications.keys().for_each(|n| tell(at, GATT_MANAGER, "UnregisterApplication", application_path(*n)));
        }
        for n in self.applications.keys().copied().collect::<Vec<_>>() {
            self.remove_application(bus, n);
        }
        *self = Offers { last: self.last, ..Offers::default() };
    }

    // ---- the app's answers and notifications

    pub fn respond<K: Clone>(&mut self, bus: &Bus<K>, request: u32, status: u8, value: &[u8]) -> Result<(), Errno> {
        let w = self.waiting.remove(&request).ok_or(Errno::NOENT)?;
        let sent = match (status, w.read) {
            (0, true) => bus.reply(&w.call, &(value,)),
            (0, false) => bus.reply(&w.call, &()),
            _ => {
                let (name, text) = att_error(status);
                bus.refuse(&w.call, &name, &text)
            }
        };
        sent.map_err(|_| Errno::NETDOWN)
    }

    pub fn notify(&self, id: u16, device: &str, value: &[u8]) -> Result<(), Errno> {
        let a = self.applications.values().flat_map(|a| &a.attributes).find(|a| a.id == id);
        let socket = a.and_then(|a| a.characteristic.as_ref()?.subscribers.get(device)).ok_or(Errno::NOTCONN)?;
        rustix::net::send(socket, value, SendFlags::NOSIGNAL).map(|_| ())
    }

    /// The sockets of the subscribed devices, to wait for their end.
    pub fn sockets(&self) -> Vec<(u16, &str, BorrowedFd<'_>)> {
        let characteristics = self.applications.values().flat_map(|a| &a.attributes).filter_map(|a| Some((a.id, a.characteristic.as_ref()?)));
        characteristics.flat_map(|(id, c)| c.subscribers.iter().map(move |(d, s)| (id, d.as_str(), s.as_fd()))).collect()
    }

    /// A subscribed device's socket has something: it subscribes no more, if that is its end.
    pub fn unsubscribed(&mut self, view: &View, id: u16, device: &str, closed: bool) -> Option<Event> {
        let a = self.applications.values_mut().flat_map(|a| &mut a.attributes).find(|a| a.id == id)?;
        let subscribers = &mut a.characteristic.as_mut()?.subscribers;
        // (BlueZ writes nothing there; what comes all the same is not kept)
        if !closed && rustix::io::read(subscribers.get(device)?, &mut [0u8; 512]).is_ok_and(|n| n > 0) {
            return None;
        }
        subscribers.remove(device)?;
        Some(event(Kind::ServerSubscribed, |w| {
            at_device(w.u16(id), view, device).flag(false).u16(0);
        }))
    }

    // ---- BlueZ's calls

    fn at(&self, path: &str) -> Option<At<'_>> {
        let name = path.strip_prefix(OWN)?.strip_prefix('/')?;
        let number = |kind: &str| name.strip_prefix(kind)?.parse::<u32>().ok();
        if let Some(n) = number("profile") {
            return self.profiles.contains_key(&n).then_some(At::Profile(n));
        }
        if let Some(n) = number("advertisement") {
            return self.advertisements.get(&n).map(|v| At::Advertisement(n, v));
        }
        self.applications.iter().find_map(|(n, a)| match a.root == path {
            true => Some(At::Application(a)),
            false => a.attributes.iter().find(|o| o.path == path).map(|o| At::Attribute(*n, o)),
        })
    }

    /// A call of BlueZ's (of nobody else: the caller sees to it): answers it, or keeps it for the app to answer; what the app is told of it.
    pub fn call<K: Clone>(&mut self, bus: &Bus<K>, view: &View, m: &Message) -> Option<Event> {
        match self.answer(bus, view, m) {
            Ok(event) => event,
            Err((name, text)) => {
                let _ = bus.refuse(m, &name, &text);
                None
            }
        }
    }

    fn answer<K: Clone>(&mut self, bus: &Bus<K>, view: &View, m: &Message) -> Result<Option<Event>, Refusal> {
        let header = m.header();
        let dbus = |name: &str, text: &str| (format!("org.freedesktop.DBus.Error.{name}"), text.to_string());
        let path = header.path().map(|p| p.to_string()).unwrap_or_default();
        let method = header.member().map(|n| n.to_string()).unwrap_or_default();
        let at = self.at(&path).ok_or_else(|| dbus("UnknownObject", "no such object"))?;
        let unknown = || dbus("UnknownMethod", "no such method");
        let form = |e| dbus("InvalidArgs", &format!("{e}"));
        let done = |event| {
            let _ = bus.reply(m, &());
            Ok(Some(event))
        };
        match header.interface().map(|i| i.to_string()).as_deref() {
            Some(PROPERTIES) => {
                let (of, values) = at.values().ok_or_else(unknown)?;
                let asked = match &*method {
                    "GetAll" => (body::<(String,)>(m).map_err(form)?.0, None),
                    "Get" => body::<(String, String)>(m).map(|(i, n)| (i, Some(n))).map_err(form)?,
                    _ => return Err(unknown()),
                };
                if asked.0 != of {
                    return Err(dbus("UnknownInterface", "no such interface"));
                }
                let _ = match asked.1 {
                    None => bus.reply(m, &(values,)),
                    Some(n) => bus.reply(m, &(values.get(&n).ok_or_else(|| dbus("UnknownProperty", "no such property"))?,)),
                };
                return Ok(None);
            }
            Some(MANAGER) => {
                let At::Application(a) = at else { return Err(unknown()) };
                if method != "GetManagedObjects" {
                    return Err(unknown());
                }
                let all = a.attributes.iter().map(|o| (object(&o.path), Ordered(vec![(interface(o.kind), &o.values)])));
                let all = Ordered(all.collect());
                let _ = bus.reply(m, &(all,));
                return Ok(None);
            }
            _ => {}
        }
        match (at, &*method) {
            (At::Profile(n), "Release") => {
                self.profiles.remove(&n);
                done(event(Kind::ProfileReleased, |w| {
                    w.u32(n);
                }))
            }
            (At::Profile(n), "RequestDisconnection") => {
                let (device,) = body::<(OwnedObjectPath,)>(m).map_err(form)?;
                done(event(Kind::ProfileDisconnect, |w| {
                    at_device(w.u32(n), view, &device);
                }))
            }
            (At::Profile(n), "NewConnection") => {
                let (device, socket, _) = body::<(OwnedObjectPath, BusFd, Options)>(m).map_err(|_| refusal("Rejected", "no socket"))?;
                eprintln!("ahl_bluetooth: profile {n}: a connection with {}", device.as_str());
                let told = event(Kind::ProfileConnection, |w| {
                    at_device(w.u32(n), view, &device);
                });
                done(Event { fd: Some(socket.into()), ..told })
            }
            (At::Advertisement(n, _), "Release") => {
                self.advertisements.remove(&n);
                done(event(Kind::AdvertiseReleased, |w| {
                    w.u32(n);
                }))
            }
            (At::Attribute(application, o), _) if o.kind != Attribute::Service => {
                let id = o.id;
                self.attribute_call(bus, view, m, (application, id, &method)).map(Some)
            }
            _ => Err(unknown()),
        }
    }

    fn attribute_call<K: Clone>(&mut self, bus: &Bus<K>, view: &View, m: &Message, on: (u32, u16, &str)) -> Result<Event, Refusal> {
        let (application, id, method) = on;
        let form = |_| refusal("InvalidArguments", "arguments of another form");
        let (value, options) = match method {
            "WriteValue" => body::<(Vec<u8>, Options)>(m).map(|(v, o)| (Some(v), o)).map_err(form)?,
            "ReadValue" | "AcquireNotify" => (None, body::<(Options,)>(m).map_err(form)?.0),
            _ => return Err(refusal("NotSupported", method)), // StartNotify, StopNotify: notifications go through AcquireNotify alone
        };
        let device = match options.get("device").map(|v| &**v) {
            Some(Value::ObjectPath(p)) => p.to_string(),
            _ => return Err(refusal("Failed", "no device")),
        };
        let number = |name: &str| options.get(name).and_then(|v| u16::try_from(&**v).ok()).unwrap_or(0);
        let (offset, mtu) = (number("offset"), number("mtu"));
        if method == "AcquireNotify" {
            let there = self.applications.get_mut(&application).and_then(|a| a.attributes.iter_mut().find(|a| a.id == id));
            let c = there.and_then(|a| a.characteristic.as_mut()).filter(|c| c.notifies).ok_or_else(|| refusal("NotSupported", method))?;
            if c.subscribers.contains_key(&device) {
                return Err(refusal("Failed", "subscribed already"));
            }
            let pair = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None);
            let (mine, bluez) = pair.map_err(|_| refusal("Failed", "no socket"))?;
            // (a device that does not take its notifications does not hold the helper)
            rustix::io::ioctl_fionbio(&mine, true).map_err(|_| refusal("Failed", "no socket"))?;
            bus.reply(m, &(Fd::from(&bluez), mtu)).map_err(|_| refusal("Failed", "no socket"))?;
            c.subscribers.insert(device.clone(), mine);
            return Ok(event(Kind::ServerSubscribed, |w| {
                at_device(w.u16(id), view, &device).flag(true).u16(mtu);
            }));
        }
        if self.waiting.len() >= MOST_WAITING {
            return Err(refusal("Failed", "too many requests"));
        }
        self.last = self.last.checked_add(1).unwrap_or(1);
        let request = self.last;
        self.waiting.insert(request, Waiting { application, read: value.is_none(), call: m.clone() });
        Ok(event(if value.is_some() { Kind::ServerWrite } else { Kind::ServerRead }, |w| {
            at_device(w.u32(request).u16(id), view, &device).u16(offset).u16(mtu);
            if let Some(v) = &value {
                w.bytes(v);
            }
        }))
    }
}

impl At<'_> {
    /// Its interface and properties.
    fn values(&self) -> Option<(&'static str, Values)> {
        match self {
            At::Profile(_) => Some((PROFILE, Ordered(vec![]))),
            At::Advertisement(_, v) => Some((ADVERTISEMENT, copy(v))),
            At::Attribute(_, o) => Some((interface(o.kind), copy(&o.values))),
            At::Application(_) => None,
        }
    }
}

fn copy(v: &Values) -> Values {
    Ordered(v.0.iter().filter_map(|(n, v)| Some((*n, v.try_clone().ok()?))).collect())
}

/// The device of this path: its address and type.
fn at_device<'w>(w: &'w mut Writer, view: &View, device: &str) -> &'w mut Writer {
    let (address, kind, _): (Address, AddressType, u16) = view.device_address(device);
    w.address(address, kind)
}

fn property(name: &str) -> u16 {
    crate::protocol::PROPERTIES.iter().find(|p| p.0 == name).map_or(0, |p| p.1)
}

/// The flags of a characteristic with these properties, or of a descriptor, as BlueZ has them (doc/org.bluez.GattCharacteristic.rst): how its value
/// may be read and written, by the strictest of its permissions.
fn flags(properties: Option<u16>, permissions: u16) -> Vec<&'static str> {
    let strictest = |of: [(u16, &'static str); 3]| of.into_iter().find(|(bit, _)| permissions & bit != 0).map(|(_, name)| name);
    let read = strictest([(0x04, "encrypt-authenticated-read"), (0x02, "encrypt-read"), (0x01, "read")]);
    let write = strictest([(0x40, "encrypt-authenticated-write"), (0x20, "encrypt-write"), (0x10, "write")]);
    let Some(properties) = properties else { return read.into_iter().chain(write).collect() };
    let has = |name: &str| properties & property(name) != 0;
    let plain = |name: &'static str| Some(name).filter(|n| has(n));
    let more = ["write-without-response", "authenticated-signed-writes"].into_iter().filter(|n| write.is_some() && has(n));
    read.filter(|_| has("read"))
        .into_iter()
        .chain(write.filter(|_| has("write")))
        .chain(more)
        .chain(plain("broadcast"))
        .chain(plain("notify"))
        .chain(plain("indicate"))
        .collect()
}

fn advertisement(a: &Advertisement) -> Values {
    let texts = |all: &[Uuid]| Value::from(all.iter().map(Uuid::to_string).collect::<Vec<_>>());
    let structures = |all: &[(u8, Vec<u8>)]| Value::from(all.iter().map(|(t, d)| (*t, Value::from(d.clone()))).collect::<HashMap<_, _>>());
    let includes: Vec<&str> = [(a.name, "local-name"), (a.tx_power, "tx-power")].into_iter().filter(|i| i.0).map(|i| i.1).collect();
    let mut v = vec![
        ("Type", Value::from(if a.connectable { "peripheral" } else { "broadcast" })),
        ("Discoverable", a.discoverable.into()),
        ("Includes", includes.into()),
        ("ServiceUUIDs", texts(&a.services)),
        ("SolicitUUIDs", texts(&a.solicited)),
        ("ManufacturerData", a.manufacturer.iter().map(|(id, d)| (*id, Value::from(d.clone()))).collect::<HashMap<_, _>>().into()),
        ("ServiceData", a.service_data.iter().map(|(u, d)| (u.to_string(), Value::from(d.clone()))).collect::<HashMap<_, _>>().into()),
        ("Data", structures(&a.data)),
        ("ScanResponseData", structures(&a.scan_response)),
    ];
    let set = [
        ("Timeout", (a.timeout != 0).then(|| a.timeout.into())),
        ("MinInterval", (a.shortest != 0).then(|| a.shortest.into())),
        ("MaxInterval", (a.longest != 0).then(|| a.longest.into())),
        ("TxPower", a.power.map(Value::from)),
        ("SecondaryChannel", a.channel.map(Value::from)),
    ];
    v.extend(set.into_iter().filter_map(|(name, value)| Some((name, value?))));
    Ordered(v)
}
