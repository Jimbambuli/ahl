//! The messages of the camera HAL's socket (aosp/vendor/ahl/hal/camera/ahl_camera.h).

use base::wire::Reader;
use base::{Failed, Result};
use std::os::fd::OwnedFd;

/// sizeof(struct ahl_camera_msg)
pub const SIZE: usize = 80;
/// Devices, modes of a camera, buffers of a device.
pub const DEVICES: usize = 16;
pub const MODES: usize = 256;
pub const BUFFERS: u32 = 32;

const ADDED: u32 = 1;
const MODE: u32 = 2;
const READY: u32 = 3;
const REMOVED: u32 = 4;
const FRAME: u32 = 5;
const DONE: u32 = 6;
const START: u32 = 16;
const QUEUE: u32 = 17;
const STOP: u32 = 18;

/// Frames per second, two numbers that are not 0.
#[derive(Clone, Copy, Debug)]
pub struct Rate {
    pub num: u32,
    pub den: u32,
}

impl Rate {
    pub fn of(num: u32, den: u32) -> Option<Rate> {
        (num > 0 && den > 0).then_some(Rate { num, den })
    }
}

impl PartialEq for Rate {
    fn eq(&self, other: &Rate) -> bool {
        u64::from(self.num) * u64::from(other.den) == u64::from(other.num) * u64::from(self.den)
    }
}

/// BUFFERS of SIZE bytes behind each other in FILE, 1 to 32 of them.
#[derive(Debug)]
pub struct Room {
    pub file: OwnedFd,
    pub buffers: u32,
    pub size: u32,
}

#[derive(Debug)]
pub enum Request {
    /// none of it: what it says cannot be
    Start(Option<(Room, (u32, u32), Rate)>),
    /// no answer
    Queue(u32),
    Stop,
    Unknown,
}

impl Request {
    /// The device it is of, and the request. An error: not a message of the HAL.
    pub fn read(message: &[u8], fds: Vec<OwnedFd>) -> Result<(u32, Request)> {
        if message.len() != SIZE {
            return Err(Failed::new(format!("a message of {} bytes", message.len())));
        }
        let mut r = Reader::new(message);
        let (kind, _status, device, index) = (r.u32()?, r.i32()?, r.u32()?, r.u32()?);
        let (width, height, num, den, size) = (r.u32()?, r.u32()?, r.u32()?, r.u32()?, r.u32()?);
        let request = match kind {
            START => {
                let file = fds.into_iter().next().filter(|_| (1..=BUFFERS).contains(&index) && size > 0);
                let room = file.map(|file| Room { file, buffers: index, size });
                Request::Start(room.zip(Rate::of(num, den)).map(|(room, rate)| (room, (width, height), rate)))
            }
            QUEUE => Request::Queue(index),
            STOP => Request::Stop,
            _ => Request::Unknown,
        };
        Ok((device, request))
    }
}

/// Where a device is.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Location {
    External = 0,
    Back = 1,
    Front = 2,
}

#[derive(Clone, PartialEq, Debug)]
pub enum Tell {
    /// a device of CAMERA; its modes follow, then READY
    Added {
        device: u32,
        camera: u32,
        location: Location,
        name: String,
    },
    Mode {
        device: u32,
        size: (u32, u32),
        rate: Rate,
    },
    Ready {
        device: u32,
    },
    Removed {
        device: u32,
    },
    /// taken at TIME (ns, CLOCK_MONOTONIC)
    Frame {
        device: u32,
        buffer: u32,
        size: u32,
        time: u64,
    },
    Done {
        device: u32,
        status: i32,
    },
}

impl Tell {
    pub fn bytes(&self) -> Vec<u8> {
        // type, status, camera, index, width, height, fps_num, fps_den, size, location; timestamp; name
        let (words, time, name) = match self {
            Tell::Added { device, camera, location, name } => ([ADDED, 0, *device, *camera, 0, 0, 0, 0, 0, *location as u32], 0, &name[..]),
            Tell::Mode { device, size: (w, h), rate } => ([MODE, 0, *device, 0, *w, *h, rate.num, rate.den, 0, 0], 0, ""),
            Tell::Ready { device } => ([READY, 0, *device, 0, 0, 0, 0, 0, 0, 0], 0, ""),
            Tell::Removed { device } => ([REMOVED, 0, *device, 0, 0, 0, 0, 0, 0, 0], 0, ""),
            Tell::Frame { device, buffer, size, time } => ([FRAME, 0, *device, *buffer, 0, 0, 0, 0, *size, 0], *time, ""),
            Tell::Done { device, status } => ([DONE, *status as u32, *device, 0, 0, 0, 0, 0, 0, 0], 0, ""),
        };
        const NAME: usize = 31; // (and its end)
        let end = (0..=NAME).rev().find(|n| name.is_char_boundary(*n)).unwrap_or(0).min(name.len());
        let mut b: Vec<u8> = words.iter().flat_map(|w| w.to_le_bytes()).collect();
        b.extend(time.to_le_bytes());
        b.extend(&name.as_bytes()[..end]);
        b.resize(SIZE, 0);
        b
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(words: &[u32]) -> Vec<u8> {
        let mut m: Vec<u8> = words.iter().flat_map(|w| w.to_le_bytes()).collect();
        m.resize(SIZE, 0);
        m
    }

    fn file() -> Vec<OwnedFd> {
        vec![std::fs::File::open("/dev/null").unwrap().into()]
    }

    #[test]
    fn requests() {
        let start = [START, 0, 3, 4, 640, 480, 30, 1, 1000, 0];
        let (3, Request::Start(Some((room, (640, 480), rate)))) = Request::read(&message(&start), file()).unwrap() else { panic!() };
        assert_eq!((room.buffers, room.size, rate), (4, 1000, Rate { num: 60, den: 2 }));
        // no file; no, or too many buffers; none of no size; no rate
        assert!(matches!(Request::read(&message(&start), vec![]).unwrap().1, Request::Start(None)));
        for (at, n) in [(3, 0), (3, 33), (8, 0), (6, 0), (7, 0)] {
            let mut m = start;
            m[at] = n;
            assert!(matches!(Request::read(&message(&m), file()).unwrap().1, Request::Start(None)), "{at} {n}");
        }
        assert!(matches!(Request::read(&message(&[QUEUE, 0, 1, u32::MAX]), vec![]).unwrap(), (1, Request::Queue(u32::MAX))));
        assert!(matches!(Request::read(&message(&[STOP, 0, 99]), vec![]).unwrap(), (99, Request::Stop)));
        assert!(matches!(Request::read(&message(&[FRAME]), vec![]).unwrap().1, Request::Unknown));
        assert!(Request::read(&message(&[STOP])[1..], vec![]).is_err() && Request::read(b"", vec![]).is_err());
    }

    #[test]
    fn answers_where_the_structure_has_them() {
        let at = |b: &[u8], at: usize| u32::from_le_bytes(b[at..at + 4].try_into().unwrap());
        let added = Tell::Added { device: 1, camera: 2, location: Location::Front, name: "Kamera für das Büro und die Küche".into() }.bytes();
        assert_eq!((added.len(), [0, 8, 12, 36].map(|o| at(&added, o))), (SIZE, [ADDED, 1, 2, 2]));
        // (cut before a character that does not fit, with an end)
        assert_eq!(std::str::from_utf8(&added[48..]).unwrap().trim_end_matches('\0'), "Kamera für das Büro und die K");
        let short = Tell::Added { device: 1, camera: 2, location: Location::Back, name: "ü".into() }.bytes();
        assert_eq!(&short[48..51], "ü\0".as_bytes());
        let mode = Tell::Mode { device: 1, size: (2, 3), rate: Rate { num: 4, den: 5 } }.bytes();
        assert_eq!([16, 20, 24, 28].map(|o| at(&mode, o)), [2, 3, 4, 5]);
        let frame = Tell::Frame { device: 1, buffer: 2, size: 3, time: 1 << 32 }.bytes();
        assert_eq!([0, 8, 12, 32, 40, 44].map(|o| at(&frame, o)), [FRAME, 1, 2, 3, 0, 1]);
        assert_eq!(at(&Tell::Done { device: 0, status: -22 }.bytes(), 4) as i32, -22);
    }

    #[test]
    fn as_the_header() {
        let header = include_str!("../../../aosp/vendor/ahl/hal/camera/ahl_camera.h");
        let words: Vec<&str> = header.split(|c: char| !(c.is_ascii_alphanumeric() || c == '_')).filter(|w| !w.is_empty()).collect();
        let types = [("ADDED", ADDED), ("MODE", MODE), ("READY", READY), ("REMOVED", REMOVED), ("FRAME", FRAME), ("DONE", DONE)];
        let requests = [("START", START), ("QUEUE", QUEUE), ("STOP", STOP), ("MAX", DEVICES as u32), ("MODES", MODES as u32), ("BUFFERS", BUFFERS)];
        let locations = [("EXTERNAL", 0), ("BACK", Location::Back as u32), ("FRONT", Location::Front as u32)];
        for (name, value) in types.iter().chain(&requests).chain(&locations) {
            let name = format!("AHL_CAMERA_{name}");
            let said = words.windows(2).filter(|w| w[0] == name).find_map(|w| w[1].trim_end_matches('u').parse().ok());
            assert_eq!(said, Some(*value), "{name}");
        }
    }
}
