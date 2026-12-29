//! BlueZ on the bus: its names, its values and its errors.

use crate::protocol::{Uuid, ATT_ERROR};
use base::bus::zvariant::{Signature, Type, Value};
use base::bus::CallError;
use rustix::io::Errno;
use std::collections::HashMap;

pub const SERVICE: &str = "org.bluez";
/// where its managers for all adapters are
pub const ROOT: &str = "/org/bluez";
pub const ADAPTER: &str = "org.bluez.Adapter1";
pub const DEVICE: &str = "org.bluez.Device1";
pub const ADVERTISING: &str = "org.bluez.LEAdvertisingManager1";
pub const ADVERTISEMENT: &str = "org.bluez.LEAdvertisement1";
pub const BATTERY: &str = "org.bluez.Battery1";
pub const BEARER_BREDR: &str = "org.bluez.Bearer.BREDR1";
pub const BEARER_LE: &str = "org.bluez.Bearer.LE1";
pub const TRANSPORT: &str = "org.bluez.MediaTransport1";
pub const GATT_MANAGER: &str = "org.bluez.GattManager1";
pub const GATT_SERVICE: &str = "org.bluez.GattService1";
pub const GATT_CHARACTERISTIC: &str = "org.bluez.GattCharacteristic1";
pub const GATT_DESCRIPTOR: &str = "org.bluez.GattDescriptor1";
pub const PROFILE: &str = "org.bluez.Profile1";
pub const PROFILE_MANAGER: &str = "org.bluez.ProfileManager1";

/// A dictionary in the order it was made in: the attributes of a GATT service get their handles in the order BlueZ reads them.
pub struct Ordered<K, V>(pub Vec<(K, V)>);

impl<K: serde::Serialize, V: serde::Serialize> serde::Serialize for Ordered<K, V> {
    fn serialize<S: serde::Serializer>(&self, to: S) -> Result<S::Ok, S::Error> {
        to.collect_map(self.0.iter().map(|(k, v)| (k, v)))
    }
}

impl<K: Type + Eq + std::hash::Hash, V: Type> Type for Ordered<K, V> {
    const SIGNATURE: &'static Signature = <HashMap<K, V> as Type>::SIGNATURE;
}

impl<V> Ordered<&str, V> {
    pub fn get(&self, name: &str) -> Option<&V> {
        self.0.iter().find(|(n, _)| *n == name).map(|(_, v)| v)
    }
}

const ERRORS: &str = "org.bluez.Error.";

/// A D-Bus error of BlueZ's by its last name.
pub fn error(name: &str) -> String {
    format!("{ERRORS}{name}")
}

fn error_name(e: &CallError) -> &str {
    e.name().strip_prefix(ERRORS).unwrap_or("")
}

/// It does already what it was asked for.
pub fn in_progress(e: &CallError) -> bool {
    error_name(e) == "InProgress"
}

/// The status of a request that BlueZ refused.
pub fn errno(e: &CallError) -> Errno {
    match error_name(e) {
        "NotReady" => Errno::NETDOWN,
        "InvalidArguments" => Errno::INVAL,
        "NotSupported" => Errno::OPNOTSUPP,
        "NotAuthorized" | "NotPermitted" => Errno::PERM,
        "AlreadyExists" => Errno::EXIST,
        "DoesNotExist" => Errno::NOENT,
        "InProgress" => Errno::INPROGRESS,
        "AuthenticationFailed" => Errno::KEYREJECTED,
        "AuthenticationRejected" => Errno::ACCESS,
        "AuthenticationCanceled" => Errno::CANCELED,
        "AuthenticationTimeout" => Errno::TIMEDOUT,
        "ConnectionAttemptFailed" => Errno::CONNREFUSED,
        "InvalidLength" => Errno::TOOBIG,
        _ => Errno::IO,
    }
}

/// The same as a status of the attribute protocol (BlueZ's gatt-client.c: create_gatt_dbus_error).
pub fn att_status(e: &CallError, write: bool) -> u8 {
    const CODE: &str = "ATT error: 0x";
    let text = if let CallError::Refused { text, .. } = e { text } else { "" };
    if let Some((_, code)) = text.split_once(CODE) {
        let digits = code.find(|c: char| !c.is_ascii_hexdigit()).unwrap_or(code.len());
        return u8::from_str_radix(&code[..digits], 16).unwrap_or(ATT_ERROR);
    }
    match error_name(e) {
        "NotPermitted" if text.contains("Not paired") => 0x05,
        "NotPermitted" if write => 0x03,
        "NotPermitted" => 0x02,
        "NotAuthorized" => 0x08,
        "NotSupported" => 0x06,
        "InvalidArguments" if text.contains("ffset") => 0x07,
        "InvalidOffset" => 0x07,
        "InvalidArguments" | "InvalidValueLength" => 0x0D,
        _ => ATT_ERROR,
    }
}

/// The error by which BlueZ understands a status of the attribute protocol (gatt-database.c: dbus_error_to_att_ecode): its name and text.
pub fn att_error(status: u8) -> (String, String) {
    let name = match status {
        0x02 | 0x03 => "NotPermitted",
        0x06 => "NotSupported",
        0x07 => "InvalidOffset",
        0x08 => "NotAuthorized",
        0x0D => "InvalidValueLength",
        0x80..=0x9F => return (error("Failed"), format!("0x{status:02x}")),
        _ => return (error("Rejected"), format!("0x{status:02x}")),
    };
    (error(name), name.into())
}

/// The handle in the path of an attribute: service0010, char0011, desc0013.
pub fn handle(path: &str) -> Option<u16> {
    let digits = path.len().checked_sub(4).and_then(|at| path.get(at..))?;
    digits.bytes().all(|b| b.is_ascii_hexdigit()).then(|| u16::from_str_radix(digits, 16).ok()).flatten()
}

fn inner<'a, 'v>(v: &'a Value<'v>) -> &'a Value<'v> {
    if let Value::Value(v) = v {
        inner(v)
    } else {
        v
    }
}

/// An array of bytes; none: it is something else.
pub fn bytes(v: &Value) -> Option<Vec<u8>> {
    let Value::Array(a) = inner(v) else { return None };
    a.iter().map(|b| if let Value::U8(b) = b { Some(*b) } else { None }).collect()
}

pub fn strings<'a>(v: &'a Value) -> Vec<&'a str> {
    let Value::Array(a) = inner(v) else { return vec![] };
    let text = |s: &'a Value| match s {
        Value::Str(s) => Some(s.as_str()),
        Value::ObjectPath(p) => Some(p.as_str()),
        _ => None,
    };
    a.iter().filter_map(text).collect()
}

pub fn uuids(v: &Value) -> Vec<Uuid> {
    strings(v).into_iter().filter_map(Uuid::parse).collect()
}

/// The entries of a dictionary whose key KEY takes and whose value is an array of bytes.
pub fn data<K>(v: &Value, key: impl Fn(&Value) -> Option<K>) -> Vec<(K, Vec<u8>)> {
    let Value::Dict(d) = inner(v) else { return vec![] };
    d.iter().filter_map(|(k, v)| Some((key(k)?, bytes(v)?))).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    fn refused(name: &str, text: &str) -> CallError {
        CallError::Refused { name: name.into(), text: text.into() }
    }

    #[test]
    fn errors() {
        assert_eq!(errno(&refused("org.bluez.Error.InvalidLength", "")), Errno::TOOBIG);
        assert_eq!(errno(&refused("org.freedesktop.DBus.Error.NoReply", "")), Errno::IO);
        assert_eq!(errno(&CallError::Late), Errno::IO);
        let att = |name: &str, text: &str, write| att_status(&refused(&error(name), text), write);
        assert_eq!(att("Failed", "Operation failed with ATT error: 0x0e (Unlikely)", false), 0x0E);
        assert_eq!(att("Failed", "Operation failed with ATT error: 0xfff", false), ATT_ERROR);
        assert_eq!(att("Failed", "Operation failed with ATT error: 0x", false), ATT_ERROR);
        assert_eq!((att("NotPermitted", "", true), att("NotPermitted", "", false), att("NotPermitted", "Not paired", true)), (3, 2, 5));
        assert_eq!((att("InvalidArguments", "Invalid offset", true), att("InvalidArguments", "", true), att("Other", "", true)), (7, 0x0D, ATT_ERROR));
        assert_eq!(att_error(0x81), ("org.bluez.Error.Failed".into(), "0x81".into()));
        assert_eq!(att_error(0x01), ("org.bluez.Error.Rejected".into(), "0x01".into()));
        assert_eq!(att_error(0x07).0, "org.bluez.Error.InvalidOffset");
    }

    #[test]
    fn handles() {
        assert_eq!(handle("/org/bluez/hci0/dev_X/service0010/char00aF"), Some(0xAF));
        for bad in ["", "abc", "/service00g0", "/service+123", "ö123"] {
            assert_eq!(handle(bad), None, "{bad}");
        }
    }

    #[test]
    fn values_of_another_form() {
        assert_eq!(bytes(&Value::from(vec![1u8, 2])), Some(vec![1, 2]));
        assert_eq!(bytes(&Value::from(Vec::<u8>::new())), Some(vec![]));
        assert_eq!((bytes(&Value::from(vec![1u16])), bytes(&Value::from("a"))), (None, None));
        assert_eq!((strings(&Value::from(vec!["a", "b"])), strings(&Value::from(1u8))), (vec!["a", "b"], vec![]));
        assert_eq!(uuids(&Value::from(vec!["nothing", "0000180d-0000-1000-8000-00805f9b34fb"])).len(), 1);
        let d = Value::from(HashMap::from([(7u16, Value::from(vec![1u8])), (8, Value::from("no bytes"))]));
        let id = |v: &Value| if let Value::U16(id) = v { Some(*id) } else { None };
        assert_eq!(data(&d, id), [(7, vec![1])]);
        assert!(data(&d, |v| if let Value::Str(s) = v { Some(s.to_string()) } else { None }).is_empty());
    }
}
