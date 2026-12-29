//! The messages between the Bluetooth stack app and this helper: ahl_bluetooth.h (aosp/vendor/ahl/hal/bluetooth). A request becomes a type of its
//! own before anything is done with it.

use base::wire::Reader;
use rustix::io::Errno;
use std::fmt;

/// The longest message.
pub const MAX: usize = 65536;
const HEADER: usize = 16;
const VERSION: u32 = 1;
/// No value, where 0 is one.
pub const NONE: i16 = i16::MIN;
/// A failure BlueZ has no error of the attribute protocol for (Android's GATT_ERROR).
pub const ATT_ERROR: u8 = 0x85;

macro_rules! kinds {
    ($($name:ident = $value:literal)*) => {
        #[derive(Clone, Copy, PartialEq, Eq, Debug)]
        pub enum Kind { $($name = $value),* }
        impl Kind {
            fn of(value: u32) -> Option<Kind> {
                match value { $($value => Some(Kind::$name),)* _ => None }
            }
        }
    };
}
kinds! {
    Hello = 1 Adapter = 2 PowerOn = 3 DiscoveryStart = 4 DiscoveryStop = 5 Device = 6 DeviceGone = 7 DeviceList = 8 Bye = 9 Pair = 10 PairCancel = 11
    Remove = 12 Connect = 13 Disconnect = 14 GattDatabase = 15 GattRead = 16 GattWrite = 17 GattSubscribe = 18 GattValue = 19 ProfileRegister = 20
    ProfileUnregister = 21 ProfileConnect = 22 ProfileConnection = 23 ProfileDisconnect = 24 ProfileReleased = 25 AdvertiseRegister = 26
    AdvertiseUnregister = 27 AdvertiseReleased = 28 ServerAdd = 29 ServerRemove = 30 ServerRead = 31 ServerWrite = 32 ServerRespond = 33
    ServerSubscribed = 34 ServerNotify = 35
}

/// A device's address in the order it is written in.
#[derive(Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Debug, Default)]
pub struct Address(pub [u8; 6]);

impl Address {
    /// AA:BB:CC:DD:EE:FF, or with another sign between: BlueZ's paths have _
    pub fn parse(text: &str, between: char) -> Option<Address> {
        let mut parts = text.split(between);
        let mut a = [0; 6];
        for b in &mut a {
            *b = parts.next().filter(|p| p.len() == 2 && !p.starts_with('+')).and_then(|p| u8::from_str_radix(p, 16).ok())?;
        }
        parts.next().is_none().then_some(Address(a))
    }

    pub fn text(&self, between: &str) -> String {
        self.0.map(|b| format!("{b:02X}")).join(between)
    }
}

impl fmt::Display for Address {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str(&self.text(":"))
    }
}

/// How a device is addressed.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum AddressType {
    BrEdr = 0,
    LePublic = 1,
    LeRandom = 2,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Uuid(pub [u8; 16]);

impl Uuid {
    pub fn parse(text: &str) -> Option<Uuid> {
        let digits: Vec<u8> = text.bytes().filter(|b| *b != b'-').map(|b| (b as char).to_digit(16).map(|d| d as u8)).collect::<Option<_>>()?;
        let bytes: Vec<u8> = digits.chunks_exact(2).map(|p| (p[0] << 4) | p[1]).collect();
        (digits.len() == 32).then(|| bytes.try_into().ok().map(Uuid)).flatten()
    }
}

impl fmt::Display for Uuid {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        for (i, b) in self.0.iter().enumerate() {
            write!(f, "{}{b:02x}", if matches!(i, 4 | 6 | 8 | 10) { "-" } else { "" })?;
        }
        Ok(())
    }
}

/// The three kinds of a GATT server's attributes.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Attribute {
    Service = 1,
    Characteristic = 2,
    Descriptor = 3,
}

impl Attribute {
    fn of(value: u8) -> Option<Attribute> {
        [Attribute::Service, Attribute::Characteristic, Attribute::Descriptor].into_iter().find(|a| *a as u8 == value)
    }
}

/// A characteristic's properties as the Bluetooth core has them, with BlueZ's names.
pub const PROPERTIES: [(&str, u16); 8] = [
    ("broadcast", 0x01),
    ("read", 0x02),
    ("write-without-response", 0x04),
    ("write", 0x08),
    ("notify", 0x10),
    ("indicate", 0x20),
    ("authenticated-signed-writes", 0x40),
    ("extended-properties", 0x80),
];

pub type Bytes = Vec<u8>;

#[derive(PartialEq, Eq, Debug)]
pub enum Request {
    /// A session begins; what an earlier one had is ended.
    Hello,
    Adapter,
    /// The session ends.
    Bye,
    PowerOn,
    DiscoveryStart {
        transport: &'static str,
        duplicates: bool,
    },
    DiscoveryStop,
    DeviceList,
    Pair(Address),
    PairCancel(Address),
    Remove(Address),
    Connect(Address),
    Disconnect(Address),
    GattDatabase(Address),
    GattRead {
        device: Address,
        handle: u16,
        kind: Attribute,
    },
    GattWrite {
        device: Address,
        handle: u16,
        kind: Attribute,
        response: bool,
        value: Bytes,
    },
    GattSubscribe {
        device: Address,
        handle: u16,
        enable: bool,
    },
    ProfileRegister {
        profile: u32,
        uuid: Uuid,
        server: bool,
        authentication: bool,
        name: String,
    },
    ProfileUnregister(u32),
    ProfileConnect {
        profile: u32,
        device: Address,
    },
    AdvertiseRegister(u32, Box<Advertisement>),
    AdvertiseUnregister(u32),
    ServerAdd(u32, Vec<ServerAttribute>),
    ServerRemove(u32),
    ServerRespond {
        request: u32,
        status: u8,
        value: Bytes,
    },
    ServerNotify {
        attribute: u16,
        device: Address,
        value: Bytes,
    },
}

#[derive(PartialEq, Eq, Debug)]
pub struct Advertisement {
    pub connectable: bool,
    pub discoverable: bool,
    pub name: bool,
    pub tx_power: bool,
    /// in s; the intervals in ms; 0: BlueZ's
    pub timeout: u16,
    pub shortest: u32,
    pub longest: u32,
    /// in dBm
    pub power: Option<i16>,
    pub channel: Option<&'static str>,
    pub services: Vec<Uuid>,
    pub solicited: Vec<Uuid>,
    pub manufacturer: Vec<(u16, Bytes)>,
    pub service_data: Vec<(Uuid, Bytes)>,
    /// AD structures by their type, each once
    pub data: Vec<(u8, Bytes)>,
    pub scan_response: Vec<(u8, Bytes)>,
}

#[derive(PartialEq, Eq, Debug)]
pub struct ServerAttribute {
    pub id: u16,
    pub kind: Attribute,
    pub uuid: Uuid,
    /// a characteristic's properties; a service: 1 primary
    pub flags: u16,
    pub permissions: u16,
}

/// What a message is and to which request it belongs.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct To {
    pub kind: u32,
    pub seq: u32,
}

/// A message's header and what is asked; none: too short to be answered.
pub fn read(message: &[u8]) -> Option<(To, Result<Request, Errno>)> {
    let (header, body) = message.split_at_checked(HEADER)?;
    let mut r = Reader::new(header);
    let mut word = || r.u32().unwrap_or(0);
    let (to, _status, length) = (To { kind: word(), seq: word() }, word(), word());
    let request = match Kind::of(to.kind) {
        _ if length as usize != body.len() => Err(Errno::INVAL),
        None => Err(Errno::OPNOTSUPP),
        Some(kind) => request(kind, body),
    };
    Some((to, request))
}

fn request(kind: Kind, body: &[u8]) -> Result<Request, Errno> {
    let mut r = Body(Reader::new(body));
    let request = match kind {
        Kind::Hello => {
            if r.0.u32().ok() != Some(VERSION) {
                return Err(Errno::PROTO);
            }
            Request::Hello
        }
        Kind::Adapter => Request::Adapter,
        Kind::Bye => Request::Bye,
        Kind::PowerOn => Request::PowerOn,
        Kind::DiscoveryStart => {
            Request::DiscoveryStart { transport: ["auto", "bredr", "le"].get(usize::from(r.u8()?)).ok_or(Errno::INVAL)?, duplicates: r.flag()? }
        }
        Kind::DiscoveryStop => Request::DiscoveryStop,
        Kind::DeviceList => Request::DeviceList,
        Kind::Pair => Request::Pair(r.device()?),
        Kind::PairCancel => Request::PairCancel(r.device()?),
        Kind::Remove => Request::Remove(r.device()?),
        Kind::Connect => Request::Connect(r.device()?),
        Kind::Disconnect => Request::Disconnect(r.device()?),
        Kind::GattDatabase => Request::GattDatabase(r.device()?),
        Kind::GattRead => Request::GattRead { device: r.device()?, handle: r.u16()?, kind: r.attribute()? },
        Kind::GattWrite => Request::GattWrite { device: r.device()?, handle: r.u16()?, kind: r.attribute()?, response: r.flag()?, value: r.bytes()? },
        Kind::GattSubscribe => Request::GattSubscribe { device: r.device()?, handle: r.u16()?, enable: r.flag()? },
        Kind::ProfileRegister => Request::ProfileRegister {
            profile: r.u32()?,
            uuid: r.uuid()?,
            server: match r.u8()? {
                0 => false,
                1 => true,
                _ => return Err(Errno::INVAL),
            },
            authentication: r.flag()?,
            name: r.string()?,
        },
        Kind::ProfileUnregister => Request::ProfileUnregister(r.u32()?),
        Kind::ProfileConnect => Request::ProfileConnect { profile: r.u32()?, device: r.device()? },
        Kind::AdvertiseRegister => Request::AdvertiseRegister(r.u32()?, Box::new(r.advertisement()?)),
        Kind::AdvertiseUnregister => Request::AdvertiseUnregister(r.u32()?),
        Kind::ServerAdd => Request::ServerAdd(
            r.u32()?,
            r.list(|r| Ok(ServerAttribute { id: r.u16()?, kind: r.attribute()?, uuid: r.uuid()?, flags: r.u16()?, permissions: r.u16()? }))?,
        ),
        Kind::ServerRemove => Request::ServerRemove(r.u32()?),
        Kind::ServerRespond => Request::ServerRespond { request: r.u32()?, status: r.u8()?, value: r.bytes()? },
        Kind::ServerNotify => Request::ServerNotify { attribute: r.u16()?, device: r.device()?, value: r.bytes()? },
        // the helper's own events
        Kind::Device
        | Kind::DeviceGone
        | Kind::GattValue
        | Kind::ProfileConnection
        | Kind::ProfileDisconnect
        | Kind::ProfileReleased
        | Kind::AdvertiseReleased
        | Kind::ServerRead
        | Kind::ServerWrite
        | Kind::ServerSubscribed => return Err(Errno::OPNOTSUPP),
    };
    r.0.end().map_err(|_| Errno::INVAL)?;
    Ok(request)
}

/// The fields of a body.
struct Body<'a>(Reader<'a>);

impl Body<'_> {
    fn u8(&mut self) -> Result<u8, Errno> {
        self.0.u8().map_err(|_| Errno::INVAL)
    }
    fn u16(&mut self) -> Result<u16, Errno> {
        self.0.u16().map_err(|_| Errno::INVAL)
    }
    fn u32(&mut self) -> Result<u32, Errno> {
        self.0.u32().map_err(|_| Errno::INVAL)
    }
    fn flag(&mut self) -> Result<bool, Errno> {
        Ok(self.u8()? != 0)
    }
    fn array<const N: usize>(&mut self) -> Result<[u8; N], Errno> {
        self.0.bytes(N).ok().and_then(|b| b.try_into().ok()).ok_or(Errno::INVAL)
    }
    fn bytes(&mut self) -> Result<Bytes, Errno> {
        let n = self.u16()?;
        self.0.bytes(n.into()).map(<[u8]>::to_vec).map_err(|_| Errno::INVAL)
    }
    /// (D-Bus has no string with a 0 in it)
    fn string(&mut self) -> Result<String, Errno> {
        String::from_utf8(self.bytes()?).ok().filter(|s| !s.contains('\0')).ok_or(Errno::INVAL)
    }
    fn uuid(&mut self) -> Result<Uuid, Errno> {
        self.array().map(Uuid)
    }
    fn attribute(&mut self) -> Result<Attribute, Errno> {
        Attribute::of(self.u8()?).ok_or(Errno::INVAL)
    }
    /// (BlueZ finds a device by its address alone)
    fn device(&mut self) -> Result<Address, Errno> {
        let address = Address(self.array()?);
        self.u8()?;
        Ok(address)
    }
    fn list<T>(&mut self, mut one: impl FnMut(&mut Self) -> Result<T, Errno>) -> Result<Vec<T>, Errno> {
        (0..self.u16()?).map(|_| one(self)).collect()
    }
    fn structures(&mut self) -> Result<Vec<(u8, Bytes)>, Errno> {
        let all = self.list(|r| Ok((r.u8()?, r.bytes()?)))?;
        let twice = all.iter().enumerate().any(|(i, a)| all[..i].iter().any(|b| a.0 == b.0));
        if twice {
            Err(Errno::INVAL)
        } else {
            Ok(all)
        }
    }
    fn advertisement(&mut self) -> Result<Advertisement, Errno> {
        let flags = self.u8()?;
        Ok(Advertisement {
            connectable: flags & 1 != 0,
            discoverable: flags & 2 != 0,
            name: flags & 4 != 0,
            tx_power: flags & 8 != 0,
            timeout: self.u16()?,
            shortest: self.u32()?,
            longest: self.u32()?,
            power: Some(self.0.i16().map_err(|_| Errno::INVAL)?).filter(|p| *p != NONE),
            channel: match self.u8()? {
                1 => Some("1M"),
                2 => Some("2M"),
                4 => Some("Coded"),
                _ => None,
            },
            services: self.list(Self::uuid)?,
            solicited: self.list(Self::uuid)?,
            manufacturer: self.list(|r| Ok((r.u16()?, r.bytes()?)))?,
            service_data: self.list(|r| Ok((r.uuid()?, r.bytes()?)))?,
            data: self.structures()?,
            scan_response: self.structures()?,
        })
    }
}

/// A message's body as it is written.
#[derive(Clone, PartialEq, Eq, Debug, Default)]
pub struct Writer {
    body: Vec<u8>,
    /// a field that has no room in its length
    over: bool,
}

impl Writer {
    pub fn new() -> Writer {
        Writer::default()
    }
    pub fn u8(&mut self, v: u8) -> &mut Self {
        self.raw(&[v])
    }
    pub fn flag(&mut self, v: bool) -> &mut Self {
        self.u8(v.into())
    }
    pub fn u16(&mut self, v: u16) -> &mut Self {
        self.raw(&v.to_le_bytes())
    }
    pub fn i16(&mut self, v: i16) -> &mut Self {
        self.raw(&v.to_le_bytes())
    }
    pub fn u32(&mut self, v: u32) -> &mut Self {
        self.raw(&v.to_le_bytes())
    }
    pub fn raw(&mut self, v: &[u8]) -> &mut Self {
        self.body.extend(v);
        self
    }
    pub fn bytes(&mut self, v: &[u8]) -> &mut Self {
        self.over |= v.len() > u16::MAX.into();
        self.u16(v.len() as u16).raw(v)
    }
    pub fn string(&mut self, v: &str) -> &mut Self {
        self.bytes(v.as_bytes())
    }
    pub fn address(&mut self, a: Address, t: AddressType) -> &mut Self {
        self.raw(&a.0).u8(t as u8)
    }
    pub fn list<T>(&mut self, all: impl IntoIterator<Item = T>, mut one: impl FnMut(&mut Self, T)) -> &mut Self {
        let (at, mut n) = (self.body.len(), 0usize);
        self.u16(0);
        for i in all {
            one(self, i);
            n += 1;
        }
        self.over |= n > u16::MAX.into();
        self.body[at..at + 2].copy_from_slice(&(n as u16).to_le_bytes());
        self
    }
    pub fn uuids(&mut self, all: impl IntoIterator<Item = Uuid>) -> &mut Self {
        self.list(all, |w, u| {
            w.raw(&u.0);
        })
    }

    /// The whole message; none: it is too long.
    pub fn message(&self, to: To, status: i32) -> Option<Vec<u8>> {
        let whole = !self.over && HEADER + self.body.len() <= MAX;
        whole.then(|| [&to.kind.to_le_bytes()[..], &to.seq.to_le_bytes(), &status.to_le_bytes(), &(self.body.len() as u32).to_le_bytes(), &self.body].concat())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(kind: u32, body: &Writer) -> Vec<u8> {
        body.message(To { kind, seq: 7 }, 0).unwrap()
    }
    fn asked(kind: Kind, body: &Writer) -> Result<Request, Errno> {
        let (to, r) = read(&message(kind as u32, body)).unwrap();
        assert_eq!(to, To { kind: kind as u32, seq: 7 });
        r
    }
    const A: Address = Address([1, 2, 3, 4, 5, 0xFF]);

    fn advertisement(data: &[u8]) -> Writer {
        let mut w = Writer::new();
        w.u32(9).u8(5).u16(30).u32(100).u32(0).i16(NONE).u8(2).uuids([Uuid([1; 16])]).uuids([]);
        w.list([(0x4Cu16, b"ab")], |w, (id, d)| {
            w.u16(id).bytes(d);
        });
        w.u16(0).list(data, |w, t| {
            w.u8(*t).bytes(b"x");
        });
        w.u16(0);
        w
    }

    #[test]
    fn addresses_and_uuids() {
        assert_eq!(Address::parse("01:02:03:04:05:fF", ':'), Some(A));
        assert_eq!(Address::parse(&A.text("_"), '_'), Some(A));
        assert_eq!(A.to_string(), "01:02:03:04:05:FF");
        for bad in ["", "01:02:03:04:05", "01:02:03:04:05:06:07", "1:2:3:4:5:6", "01:02:03:04:05:+6", "01:02:03:04:05:0G", "01:02:03:04:05:06 "] {
            assert_eq!(Address::parse(bad, ':'), None, "{bad}");
        }
        let text = "0000180d-0000-1000-8000-00805f9b34fb";
        assert_eq!(Uuid::parse(text).unwrap().to_string(), text);
        for bad in ["", "180d", "0000180d-0000-1000-8000-00805f9b34f", "0000180d-0000-1000-8000-00805f9b34fbb", "0000180d-0000-1000-8000-00805f9b34fö"] {
            assert_eq!(Uuid::parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn requests() {
        assert_eq!(asked(Kind::Hello, Writer::new().u32(1)), Ok(Request::Hello));
        assert_eq!(asked(Kind::Hello, Writer::new().u32(2)), Err(Errno::PROTO));
        assert_eq!(asked(Kind::Hello, &Writer::new()), Err(Errno::PROTO));
        assert_eq!(asked(Kind::DiscoveryStart, Writer::new().u8(2).u8(1)), Ok(Request::DiscoveryStart { transport: "le", duplicates: true }));
        assert_eq!(asked(Kind::DiscoveryStart, Writer::new().u8(3).u8(1)), Err(Errno::INVAL));
        assert_eq!(asked(Kind::Pair, Writer::new().address(A, AddressType::LeRandom)), Ok(Request::Pair(A)));
        let mut write = Writer::new();
        write.address(A, AddressType::BrEdr).u16(0x11).u8(2).u8(0).bytes(b"value");
        let is = Request::GattWrite { device: A, handle: 0x11, kind: Attribute::Characteristic, response: false, value: b"value".to_vec() };
        assert_eq!(asked(Kind::GattWrite, &write), Ok(is));
        let profile = |role: u8, name: &[u8]| asked(Kind::ProfileRegister, Writer::new().u32(3).raw(&[5; 16]).u8(role).u8(1).bytes(name));
        assert!(matches!(profile(1, "ö".as_bytes()), Ok(Request::ProfileRegister { profile: 3, server: true, authentication: true, .. })));
        for bad in [profile(2, b"a"), profile(1, b"a\0"), profile(1, b"\xFF")] {
            assert_eq!(bad, Err(Errno::INVAL));
        }
        assert_eq!(asked(Kind::GattValue, &Writer::new()), Err(Errno::OPNOTSUPP));
        assert_eq!(read(&message(99, &Writer::new())).unwrap().1, Err(Errno::OPNOTSUPP));
    }

    #[test]
    fn advertisements() {
        let Ok(Request::AdvertiseRegister(9, a)) = asked(Kind::AdvertiseRegister, &advertisement(&[1, 2])) else { panic!() };
        assert!(a.connectable && !a.discoverable && a.name && !a.tx_power);
        assert_eq!((a.timeout, a.shortest, a.longest, a.power, a.channel), (30, 100, 0, None, Some("2M")));
        assert_eq!((a.manufacturer, a.data), (vec![(0x4C, b"ab".to_vec())], vec![(1, b"x".to_vec()), (2, b"x".to_vec())]));
        assert_eq!(asked(Kind::AdvertiseRegister, &advertisement(&[1, 2, 1])), Err(Errno::INVAL));
        // a type twice
    }

    /// Every message that is cut, or has more than its fields, is refused.
    #[test]
    fn whole_or_refused() {
        let mut add = Writer::new();
        add.u32(1).list([1u16, 2], |w, id| {
            w.u16(id).u8(1).raw(&[0; 16]).u16(1).u16(0);
        });
        let mut respond = Writer::new();
        respond.u32(1).u8(0).bytes(b"abc");
        for (kind, w) in [(Kind::AdvertiseRegister, advertisement(&[1])), (Kind::ServerAdd, add), (Kind::ServerRespond, respond)] {
            assert!(asked(kind, &w).is_ok());
            for n in 0..w.body.len() {
                let cut = Writer { body: w.body[..n].to_vec(), over: false };
                assert_eq!(asked(kind, &cut), Err(Errno::INVAL), "{kind:?} {n}");
            }
            let mut more = w.clone();
            assert_eq!(asked(kind, more.u8(0)), Err(Errno::INVAL));
            let m = message(kind as u32, &w);
            assert_eq!(read(&m[..m.len() - 1]).unwrap().1, Err(Errno::INVAL)); // another length than it says
        }
        assert!(read(&[0; HEADER - 1]).is_none());
    }

    #[test]
    fn too_long() {
        let to = To { kind: 6, seq: 0 };
        assert_eq!(Writer::new().raw(&[0; MAX - HEADER]).message(to, 0).unwrap().len(), MAX);
        assert_eq!(Writer::new().raw(&[0; MAX - HEADER + 1]).message(to, 0), None);
        assert_eq!(Writer::new().bytes(&[0; 65536]).message(to, 0), None);
    }
}
