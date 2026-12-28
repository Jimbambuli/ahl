//! The HAL's messages (struct ahl_audio_msg), read as what they ask for.
#![forbid(unsafe_code)]

use crate::device::Device;
use base::wire::Reader;
use base::{Failed, Result};

pub const STREAMS: usize = 128; // AHL_AUDIO_MAX_STREAMS
const DEVICES: usize = 32;
const APP: usize = 1024;
const DEVICE: usize = 64;
/// struct ahl_audio_msg
pub const LENGTH: usize = 11 * 4 + APP + DEVICE;

const REPLY: u32 = 16;
const TELL_DEVICES: u32 = 17;

/// The most frames of a HAL buffer, and channels, a stream is made for.
const FRAMES: u32 = 1 << 20;
const CHANNELS: u32 = 64;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Format {
    S16,
    S24Packed,
    S32,
    F32,
}

impl Format {
    pub fn bytes(self) -> u32 {
        match self {
            Format::S16 => 2,
            Format::S24Packed => 3,
            Format::S32 | Format::F32 => 4,
        }
    }
}

/// An app's desktop entry.
#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub struct Entry {
    pub id: String,
    pub name: String,
    pub icon: String,
}

/// The app of a stream on an app bus.
#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub struct App {
    pub uid: String,
    pub package: String,
    pub entry: Option<Entry>,
}

impl App {
    /// "UID:PACKAGE", with "\nAPPID\nNAME\nICON" behind it where the HAL knows the app's names on the desktop.
    fn read(t: &str) -> Option<App> {
        let mut parts = t.splitn(4, '\n');
        let (uid, package) = parts.next()?.split_once(':')?;
        let entry = match (parts.next(), parts.next(), parts.next()) {
            (Some(id), Some(name), Some(icon)) if !id.is_empty() && !name.is_empty() => Some(Entry { id: id.into(), name: name.into(), icon: icon.into() }),
            _ => None,
        };
        Some(App { uid: uid.into(), package: package.into(), entry })
    }

    /// The system's own app bus (ahl.AppAudio): notification sounds.
    pub fn is_system(&self) -> bool {
        self.uid == "1000"
    }

    /// What the desktop's mixer shows.
    pub fn title(&self) -> &str {
        match &self.entry {
            Some(e) => &e.name,
            None if !self.package.is_empty() => &self.package,
            None => "Android",
        }
    }
}

/// A stream the HAL asks for.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Open {
    pub input: bool,
    pub rate: u32,
    pub channels: u32,
    pub format: Format,
    /// of the HAL's buffer: what the sound server is asked to hold
    pub frames: u32,
    pub app: Option<App>,
    /// Android's address of the device it is on; empty: where the desktop says
    pub device: String,
}

impl Open {
    pub fn stride(&self) -> u32 {
        self.channels * self.format.bytes()
    }
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub enum Request {
    Open(Open),
    Close(u32),
    Active(u32, bool),
    Flush(u32),
    Clock,
    /// one this helper does not know or cannot do
    Wrong,
}

/// A request and what its answer is made of.
pub struct Message {
    raw: [u8; LENGTH],
    pub request: Request,
}

/// What an answer has beside its status.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Answer {
    Status(i32),
    /// the stream's number and the bytes of its ring
    Opened(u32, u32),
    /// frames per second and per cycle
    Clock(u32, u32),
}

/// A text of a fixed size: to its zero, else without its last byte.
fn text(b: &[u8]) -> String {
    let end = b.iter().position(|c| *c == 0).unwrap_or(b.len().saturating_sub(1));
    String::from_utf8_lossy(&b[..end]).into_owned()
}

impl Message {
    /// Refused if it has another length than a message has.
    pub fn read(b: &[u8]) -> Result<Message> {
        let raw = b.try_into().map_err(|_| Failed::new(format!("a message of {} bytes", b.len())))?;
        let mut r = Reader::new(b);
        let (kind, _id, _status, stream) = (r.u32()?, r.u32()?, r.i32()?, r.u32()?);
        let (value, input, rate, channels) = (r.u32()?, r.u32()?, r.u32()?, r.u32()?);
        let (format, frames, _size) = (r.u32()?, r.u32()?, r.u32()?);
        let (app, device) = (text(r.bytes(APP)?), text(r.bytes(DEVICE)?));
        let format = match format {
            1 => Some(Format::S16),
            2 => Some(Format::S24Packed),
            3 => Some(Format::S32),
            4 => Some(Format::F32),
            _ => None,
        };
        let request = match (kind, format) {
            (1, Some(format)) if rate > 0 && (1..=CHANNELS).contains(&channels) && (1..=FRAMES).contains(&frames) => {
                Request::Open(Open { input: input != 0, rate, channels, format, frames, app: App::read(&app), device })
            }
            (2, _) => Request::Close(stream),
            (3, _) => Request::Active(stream, value != 0),
            (4, _) => Request::Flush(stream),
            (5, _) => Request::Clock,
            _ => Request::Wrong,
        };
        Ok(Message { raw, request })
    }

    /// The request with what the answer says in it, as the HAL expects it.
    pub fn answer(&self, a: Answer) -> [u8; LENGTH] {
        let mut b = self.raw;
        let mut put = |field: usize, v: u32| b[4 * field..4 * field + 4].copy_from_slice(&v.to_le_bytes());
        put(0, REPLY);
        put(2, 0);
        match a {
            Answer::Status(s) => put(2, s as u32),
            Answer::Opened(stream, size) => {
                put(3, stream);
                put(10, size);
            }
            Answer::Clock(rate, quantum) => {
                put(6, rate);
                put(9, quantum);
            }
        }
        b
    }
}

/// struct ahl_audio_devices; more devices than it holds are left out.
pub fn devices(all: &[Device]) -> Vec<u8> {
    let all = &all[..all.len().min(DEVICES)];
    let mut b = [TELL_DEVICES, all.len() as u32].map(u32::to_le_bytes).concat();
    for d in all {
        b.extend([u8::from(d.input), d.kind as u8]);
        for (t, size) in [(&d.name, 128), (&d.description, 128), (&d.address, DEVICE)] {
            let end = b.len() + size;
            b.extend(&t.as_bytes()[..t.floor(size - 1)]);
            b.resize(end, 0);
        }
    }
    b.resize(8 + DEVICES * (2 + 128 + 128 + DEVICE), 0);
    b
}

trait Floor {
    /// The most bytes of the text up to MOST that end with a whole character.
    fn floor(&self, most: usize) -> usize;
}
impl Floor for String {
    fn floor(&self, most: usize) -> usize {
        (0..=most.min(self.len())).rev().find(|n| self.is_char_boundary(*n)).unwrap_or(0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::device::DeviceKind;

    fn message(kind: u32, fields: [u32; 8], app: &str, device: &str) -> Vec<u8> {
        let [stream, value, input, rate, channels, format, frames, size] = fields;
        let mut b = [kind, 7, 0, stream, value, input, rate, channels, format, frames, size].map(u32::to_le_bytes).concat();
        for (t, n) in [(app, APP), (device, DEVICE)] {
            let end = b.len() + n;
            b.extend(t.as_bytes());
            b.resize(end, 0);
        }
        b
    }
    fn open(fields: [u32; 8], app: &str) -> Request {
        Message::read(&message(1, fields, app, "card=1;device=0")).unwrap().request
    }

    #[test]
    fn requests() {
        let app = "10123:org.example\norg.example.App\nExample\nexample-icon";
        let Request::Open(o) = open([0, 0, 0, 48000, 2, 1, 960, 0], app) else { panic!() };
        assert_eq!((o.input, o.rate, o.stride(), o.frames, &*o.device), (false, 48000, 4, 960, "card=1;device=0"));
        let a = o.app.unwrap();
        assert_eq!((&*a.uid, &*a.package, a.title(), a.entry.as_ref().map(|e| &*e.icon)), ("10123", "org.example", "Example", Some("example-icon")));
        for (kind, request) in
            [(2, Request::Close(5)), (3, Request::Active(5, true)), (4, Request::Flush(5)), (5, Request::Clock), (6, Request::Wrong), (0, Request::Wrong)]
        {
            assert_eq!(Message::read(&message(kind, [5, 1, 0, 0, 0, 0, 0, 0], "", "")).unwrap().request, request);
        }
    }

    #[test]
    fn streams_that_cannot_be() {
        let good = [0, 0, 1, 48000, 2, 1, 960, 0];
        assert!(matches!(open(good, ""), Request::Open(Open { input: true, app: None, .. })));
        for (field, v) in [(3, 0), (4, 0), (4, 65), (4, u32::MAX), (5, 0), (5, 5), (6, 0), (6, (1 << 20) + 1)] {
            let mut f = good;
            f[field] = v;
            assert_eq!(open(f, ""), Request::Wrong, "field {field} = {v}");
        }
        for n in [0, 4, LENGTH - 1, LENGTH + 1] {
            assert!(Message::read(&vec![0xff; n]).is_err());
        }
        assert_eq!(Message::read(&[0xff; LENGTH]).unwrap().request, Request::Wrong);
    }

    #[test]
    fn apps() {
        assert_eq!(App::read(""), None);
        assert_eq!(App::read("1000"), None);
        let a = App::read("1000:").unwrap();
        assert_eq!((a.is_system(), a.title()), (true, "Android"));
        for t in ["1:p\nid\nname", "1:p\n\nname\nicon", "1:p\nid\n\nicon"] {
            assert_eq!(App::read(t), Some(App { uid: "1".into(), package: "p".into(), entry: None }), "{t:?}");
        }
        // without an end, and with what is no text
        let mut b = message(1, [0, 0, 0, 48000, 2, 1, 960, 0], &"9".repeat(APP), "");
        b[44 + 1] = b':';
        b[44 + 2] = 0xff;
        let Request::Open(o) = Message::read(&b).unwrap().request else { panic!() };
        assert_eq!(o.app.unwrap().package.chars().count(), APP - 1 - 2);
    }

    #[test]
    fn answers() {
        let m = Message::read(&message(1, [0, 0, 0, 48000, 2, 1, 960, 0], "a", "b")).unwrap();
        let field = |b: &[u8], n: usize| u32::from_le_bytes(b[4 * n..4 * n + 4].try_into().unwrap());
        let b = m.answer(Answer::Opened(3, 8192));
        assert_eq!([0, 1, 2, 3, 6, 9, 10].map(|n| field(&b, n)), [16, 7, 0, 3, 48000, 960, 8192]);
        assert_eq!(field(&m.answer(Answer::Status(-22)), 2) as i32, -22);
        let b = m.answer(Answer::Clock(44100, 1024));
        assert_eq!([2, 6, 9].map(|n| field(&b, n)), [0, 44100, 1024]);
    }

    #[test]
    fn devices_as_the_header_has_them() {
        let d = Device { input: true, kind: DeviceKind::UsbHeadset, name: "n".into(), description: "ü".repeat(100), address: "card=1;device=0".into() };
        let b = devices(&vec![d; 40]);
        assert_eq!((b.len(), b[0], b[4], b[8], b[9], b[10], b[11]), (10312, 17, 32, 1, 2, b'n', 0));
        let description = &b[8 + 2 + 128..][..128];
        assert_eq!((std::str::from_utf8(&description[..126]).unwrap().chars().count(), &description[126..]), (63, &[0, 0][..]));
        assert!(b[8 + 258..].starts_with(b"card=1;device=0\0"));
    }
}
