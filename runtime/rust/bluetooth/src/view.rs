//! What BlueZ has (its objects as they were told last), as the stack app is told of it: the adapter, the devices, a device's GATT server.

use crate::bluez::*;
use crate::protocol::{Address, AddressType, Attribute, Uuid, Writer, NONE, PROPERTIES};
use base::bus::zvariant::{ObjectPath, Value};
use base::bus::{is_below, Objects};

/// The end of an A2DP stream that is here.
const A2DP_SOURCE: &str = "0000110a-0000-1000-8000-00805f9b34fb";

// a device's flags
const BONDED_AND_MORE: [(&str, u16); 5] = [("Paired", 1), ("Bonded", 2), ("Connected", 4), ("ServicesResolved", 8), ("LegacyPairing", 16)];
const BREDR: u16 = 32;
const LE: u16 = 64;
const A2DP: u16 = 128;
const A2DP_PLAYING: u16 = 256;

pub struct View<'a>(pub &'a Objects);

impl<'a> View<'a> {
    fn text(&self, path: &str, interface: &str, name: &str) -> Option<&'a str> {
        self.0.get(path, interface, name)
    }
    fn flag(&self, path: &str, interface: &str, name: &str) -> bool {
        self.0.get(path, interface, name).unwrap_or(false)
    }
    fn path(&self, path: &str, interface: &str, name: &str) -> Option<&'a str> {
        match self.0.value(path, interface, name)? {
            Value::ObjectPath(p) => Some(p.as_str()),
            _ => None,
        }
    }
    fn strings(&self, path: &str, interface: &str, name: &str) -> Vec<&'a str> {
        self.0.value(path, interface, name).map(strings).unwrap_or_default()
    }
    fn uuids(&self, path: &str, interface: &str) -> Vec<Uuid> {
        self.0.value(path, interface, "UUIDs").map(uuids).unwrap_or_default()
    }
    fn has(&self, path: &str, interface: &str) -> bool {
        self.0.has(path, interface)
    }

    // ---- the adapter

    /// BlueZ's first.
    pub fn adapter(&self) -> Option<&'a str> {
        self.0.with(ADAPTER).next()
    }

    /// Its roles: central, peripheral.
    pub fn roles(&self, adapter: &str) -> (bool, bool) {
        let names = self.strings(adapter, ADAPTER, "Roles");
        (names.contains(&"central"), names.contains(&"peripheral"))
    }

    pub fn powered(&self, adapter: &str) -> bool {
        self.flag(adapter, ADAPTER, "Powered")
    }

    /// The body of AHL_BT_ADAPTER.
    pub fn write_adapter(&self, w: &mut Writer, adapter: Option<&str>) {
        let Some(a) = adapter else {
            w.raw(&[0; 8]).u32(0).u32(0).address(Address::default(), AddressType::BrEdr).string("").uuids([]);
            return;
        };
        let powered = self.powered(a);
        let (central, peripheral) = self.roles(a);
        let channels = self.strings(a, ADVERTISING, "SupportedSecondaryChannels");
        let phy = |name: &str, bit: u8| if channels.contains(&name) { bit } else { 0 };
        let longest = match self.0.value(a, ADVERTISING, "SupportedCapabilities") {
            Some(Value::Dict(d)) => d.get::<_, u8>(&"MaxAdvLen").ok().flatten().unwrap_or(0),
            _ => 0,
        };
        w.flag(true).flag(powered).u8(u8::from(central) | (u8::from(peripheral) << 1)).flag(self.flag(a, ADAPTER, "Discoverable"));
        w.flag(self.0.get(a, ADAPTER, "Connectable").unwrap_or(powered)); // (a BlueZ without that property)
        w.u8(self.0.get(a, ADVERTISING, "SupportedInstances").unwrap_or(0)).u8(longest).u8(phy("1M", 1) | phy("2M", 2) | phy("Coded", 4));
        w.u32(self.0.get(a, ADAPTER, "Class").unwrap_or(0)).u32(self.0.get(a, ADAPTER, "DiscoverableTimeout").unwrap_or(0));
        let random = self.text(a, ADAPTER, "AddressType") == Some("random");
        let address = self.text(a, ADAPTER, "Address").and_then(|t| Address::parse(t, ':')).unwrap_or_default();
        w.address(address, if random { AddressType::LeRandom } else { AddressType::BrEdr });
        w.string(self.text(a, ADAPTER, "Alias").unwrap_or("")).uuids(self.uuids(a, ADAPTER));
    }

    // ---- the devices

    pub fn device(&self, adapter: &str, address: Address) -> Option<String> {
        Some(device_path(adapter, address)).filter(|p| self.has(p, DEVICE))
    }

    pub fn is_device(&self, adapter: Option<&str>, path: &str) -> bool {
        adapter.is_some_and(|a| is_below(path, a)) && self.has(path, DEVICE)
    }

    pub fn devices(&self, adapter: &str) -> Vec<&'a str> {
        self.0.with(DEVICE).filter(|p| is_below(p, adapter)).collect()
    }

    /// A property of a device's that is true or false.
    pub fn is(&self, device: &str, name: &str) -> bool {
        self.flag(device, DEVICE, name)
    }

    /// The address and its type, and the flags BREDR and LE: BlueZ's bearers; without those a device with a class is BR/EDR, one with a random
    /// address or without a class LE. By its path where BlueZ has it no more.
    pub fn device_address(&self, device: &str) -> (Address, AddressType, u16) {
        let by_path = || Address::parse(device.rsplit_once("/dev_")?.1, '_');
        if !self.has(device, DEVICE) {
            return (by_path().unwrap_or_default(), AddressType::BrEdr, 0);
        }
        let address = self.text(device, DEVICE, "Address").and_then(|t| Address::parse(t, ':')).or_else(by_path).unwrap_or_default();
        let random = self.text(device, DEVICE, "AddressType") == Some("random");
        let bredr = self.has(device, BEARER_BREDR) || self.0.get::<u32>(device, DEVICE, "Class").is_some();
        let le = self.has(device, BEARER_LE) || random || !bredr;
        let kind = match (random, bredr) {
            (true, _) => AddressType::LeRandom,
            (_, true) => AddressType::BrEdr,
            _ => AddressType::LePublic,
        };
        (address, kind, if bredr { BREDR } else { 0 } | if le { LE } else { 0 })
    }

    /// The device of a media transport.
    pub fn transport_device(&self, transport: &str) -> Option<&'a str> {
        self.path(transport, TRANSPORT, "Device")
    }

    /// The device's A2DP stream: a media transport whose end here is the source; BlueZ calls it active while the sound server plays.
    fn a2dp(&self, device: &str) -> u16 {
        let source =
            |t: &&str| self.transport_device(t) == Some(device) && self.text(t, TRANSPORT, "UUID").is_some_and(|u| u.eq_ignore_ascii_case(A2DP_SOURCE));
        let flags = |t: &str| A2DP | if self.text(t, TRANSPORT, "State") == Some("active") { A2DP_PLAYING } else { 0 };
        self.0.with(TRANSPORT).filter(source).fold(0, |f, t| f | flags(t))
    }

    /// The body of AHL_BT_DEVICE.
    pub fn write_device(&self, w: &mut Writer, device: &str) {
        let (address, kind, bearers) = self.device_address(device);
        let flags = BONDED_AND_MORE.iter().filter(|(name, _)| self.is(device, name)).fold(bearers | self.a2dp(device), |f, (_, bit)| f | bit);
        w.address(address, kind).u16(flags);
        w.u32(self.0.get(device, DEVICE, "Class").unwrap_or(0)).u16(self.0.get(device, DEVICE, "Appearance").unwrap_or(0));
        w.i16(self.0.get(device, DEVICE, "RSSI").unwrap_or(NONE)).i16(self.0.get(device, DEVICE, "TxPower").unwrap_or(NONE));
        w.u8(self.0.get(device, BATTERY, "Percentage").unwrap_or(255));
        w.string(self.text(device, DEVICE, "Name").unwrap_or("")).string(self.text(device, DEVICE, "Alias").unwrap_or(""));
        w.uuids(self.uuids(device, DEVICE));
        let value = |name: &str| self.0.value(device, DEVICE, name);
        let manufacturer = value("ManufacturerData").map(|v| data(v, |k| if let Value::U16(id) = k { Some(*id) } else { None }));
        w.list(manufacturer.unwrap_or_default(), |w, (id, d)| {
            w.u16(id).bytes(&d);
        });
        let service = value("ServiceData").map(|v| data(v, |k| if let Value::Str(u) = k { Uuid::parse(u) } else { None }));
        w.list(service.unwrap_or_default(), |w, (uuid, d)| {
            w.raw(&uuid.0).bytes(&d);
        });
        w.bytes(&value("AdvertisingFlags").and_then(bytes).unwrap_or_default());
        let other = value("AdvertisingData").map(|v| data(v, |k| if let Value::U8(t) = k { Some(*t) } else { None }));
        w.list(other.unwrap_or_default(), |w, (kind, d)| {
            w.u8(kind).bytes(&d);
        });
    }

    // ---- a device's GATT server

    /// The characteristic or descriptor with this handle.
    pub fn attribute(&self, device: &str, kind: Attribute, at: u16) -> Option<String> {
        if kind == Attribute::Service {
            return None;
        }
        self.0.with(interface(kind)).find(|p| is_below(p, device) && handle(p) == Some(at)).map(str::to_string)
    }

    /// The reply to AHL_BT_GATT_DATABASE.
    pub fn write_database(&self, w: &mut Writer, device: &str) {
        let below = |i: &'static str| self.0.with(i).filter(|p| is_below(p, device));
        let mut all: Vec<(&str, Attribute)> =
            [Attribute::Service, Attribute::Characteristic, Attribute::Descriptor].into_iter().flat_map(|k| below(interface(k)).map(move |p| (p, k))).collect();
        all.sort_by_key(|a| a.0);
        w.u16(below(GATT_CHARACTERISTIC).find_map(|p| self.0.get(p, GATT_CHARACTERISTIC, "MTU")).unwrap_or(0));
        let at = |path: Option<&str>| path.and_then(handle).unwrap_or(0);
        w.list(all, |w, (path, kind)| {
            let i = interface(kind);
            let (above, flags) = match kind {
                Attribute::Service => (0, u16::from(self.flag(path, i, "Primary"))),
                Attribute::Characteristic => {
                    let names = self.strings(path, i, "Flags");
                    let bits = PROPERTIES.iter().filter(|(name, _)| names.contains(name)).fold(0, |f, (_, bit)| f | bit);
                    (at(self.path(path, i, "Service")), bits)
                }
                Attribute::Descriptor => (at(self.path(path, i, "Characteristic")), 0),
            };
            let uuid = self.text(path, i, "UUID").and_then(Uuid::parse).unwrap_or(Uuid([0; 16]));
            w.u16(at(Some(path))).u16(above).u8(kind as u8).raw(&uuid.0).u16(flags);
        });
        let includes = below(GATT_SERVICE).flat_map(|s| self.strings(s, GATT_SERVICE, "Includes").into_iter().map(move |i| (s, i)));
        w.list(includes, |w, (service, included)| {
            w.u16(at(Some(service))).u16(at(Some(included)));
        });
    }
}

pub fn device_path(adapter: &str, address: Address) -> String {
    format!("{adapter}/dev_{}", address.text("_"))
}

pub fn interface(kind: Attribute) -> &'static str {
    match kind {
        Attribute::Service => GATT_SERVICE,
        Attribute::Characteristic => GATT_CHARACTERISTIC,
        Attribute::Descriptor => GATT_DESCRIPTOR,
    }
}

/// (for tests and bodies: a path as D-Bus has it)
pub fn object(path: &str) -> ObjectPath<'_> {
    ObjectPath::try_from(path).unwrap_or_default()
}
