//! SensorFW's magnetometer (sensord: com.nokia.SensorService, as waydroid-sensors reads it); interface as of sailfishos/sensorfw
//! core/sensormanager_a.h, abstractsensor_a.h, sockethandler.cpp:
//!   /SensorManager: loadPlugin("magnetometersensor"), requestSensor(id, pid) -> session (-1: refused), releaseSensor
//!   /SensorManager/magnetometersensor: start, stop, setInterval (ms), getAvailableIntervals (ms), getAvailableDataRanges (nT)
//!   samples on the data socket /run/sensord.sock (or SENSORFW_SOCKET_PATH): the client writes its session, sensord a byte; then frames of a
//!   count and CalibratedMagneticFieldData (timestamp in us of CLOCK_MONOTONIC, calibrated and raw field in nT, level 0..3)
//! What can be done with it without its state: its calls, and the reading of what it answers and sends.

use crate::hal::Info;
use base::bus::{body, Bus, Call, CallError, Message};
use base::wire::Reader;
use base::{env, About, Failed, Result};
use rustix::net::{connect, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::os::fd::OwnedFd;
use std::path::PathBuf;
use std::time::Duration;

pub const SERVICE: &str = "com.nokia.SensorService";
const MANAGER: &str = "/SensorManager";
const MANAGER_ITF: &str = "local.SensorManager";
const PLUGIN: &str = "magnetometersensor";
const OBJECT: &str = "/SensorManager/magnetometersensor";
const ITF: &str = "local.MagnetometerSensor";
const SOCKET: &str = "/run/sensord.sock";

/// For each answer: two of them are within what the HAL waits for an activation (5 s).
pub const LIMIT: Duration = Duration::from_secs(2);

fn manager(method: &str) -> Call<'_> {
    Call::new(SERVICE, MANAGER, MANAGER_ITF, method).no_start().within(LIMIT)
}

fn sensor(method: &str) -> Call<'_> {
    Call::new(SERVICE, OBJECT, ITF, method).no_start().within(LIMIT)
}

fn pid() -> i64 {
    std::process::id().into()
}

pub fn load<K: Clone>(bus: &mut Bus<K>, key: K) {
    bus.call(key, manager("loadPlugin"), &(PLUGIN,));
}

pub fn request<K: Clone>(bus: &mut Bus<K>, key: K) {
    bus.call(key, manager("requestSensor"), &(PLUGIN, pid()));
}

/// The session request() was answered with.
pub fn session(answer: std::result::Result<Message, CallError>) -> std::result::Result<i32, CallError> {
    let session = body::<i32>(&answer?)?;
    if session < 0 {
        Err(CallError::Unfit("no session of its magnetometer".into()))
    } else {
        Ok(session)
    }
}

pub fn release<K: Clone>(bus: &mut Bus<K>, session: i32) {
    bus.tell(manager("releaseSensor"), &(PLUGIN, session, pid()));
}

pub fn intervals<K: Clone>(bus: &mut Bus<K>, key: K) {
    bus.call(key, sensor("getAvailableIntervals"), &());
}

pub fn ranges<K: Clone>(bus: &mut Bus<K>, key: K) {
    bus.call(key, sensor("getAvailableDataRanges"), &());
}

pub fn start<K: Clone>(bus: &mut Bus<K>, session: i32) {
    bus.tell(sensor("start"), &(session,));
}

pub fn stop<K: Clone>(bus: &mut Bus<K>, session: i32) {
    bus.tell(sensor("stop"), &(session,));
}

pub fn set_interval<K: Clone>(bus: &mut Bus<K>, session: i32, ms: i32) {
    bus.tell(sensor("setInterval"), &(session, ms));
}

/// The lowest, the highest and the finest (0: none is named) of a list of ranges.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Range(f64, f64, f64);

pub fn range(answer: std::result::Result<Message, CallError>) -> std::result::Result<Range, CallError> {
    let all: Vec<(f64, f64, f64)> = body(&answer?)?;
    widest(&all).ok_or_else(|| CallError::Unfit("no range is named".into()))
}

fn widest(all: &[(f64, f64, f64)]) -> Option<Range> {
    let least = |of: fn(&(f64, f64, f64)) -> f64| all.iter().map(of).filter(|v| v.is_finite()).reduce(f64::min);
    let fine = all.iter().map(|r| r.2).filter(|v| v.is_finite() && *v > 0.0).reduce(f64::min).unwrap_or(0.0);
    Some(Range(least(|r| r.0)?, -least(|r| -r.1)?, fine))
}

/// What the magnetometer can do, of its intervals (ms) and its ranges (nT); none: that is no magnetometer's.
pub fn info(intervals: Range, field: Range) -> Option<Info> {
    if intervals.0 <= 0.0 || intervals.1 < intervals.0 || (field.0 == 0.0 && field.1 == 0.0) {
        return None;
    }
    Some(Info {
        min_us: (intervals.0 * 1000.0) as i32,
        max_us: (intervals.1 * 1000.0) as i32,
        range: (f64::max(-field.0, field.1) / 1000.0) as f32,
        // (without one: the unit of its samples, 1 nT)
        resolution: (if field.2 > 0.0 { field.2 / 1000.0 } else { 0.001 }) as f32,
    })
}

/// The data socket, with SESSION said; sensord's byte is still to come.
pub fn data_socket(session: i32) -> Result<OwnedFd> {
    let path = env("SENSORFW_SOCKET_PATH").map_or(PathBuf::from(SOCKET), PathBuf::from);
    let about = || format!("SensorFW's data socket {}", path.display());
    let s = socket_with(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC | SocketFlags::NONBLOCK, None).about(about())?;
    connect(&s, &SocketAddrUnix::new(&path).about(about())?).about(about())?;
    let n = rustix::io::write(&s, &session.to_le_bytes()).about(about())?;
    if n == size_of::<i32>() {
        Ok(s)
    } else {
        Err(Failed::new(about()))
    }
}

/// CalibratedMagneticFieldData
#[derive(Debug, PartialEq)]
pub struct Sample {
    /// ns of CLOCK_MONOTONIC
    pub time: i64,
    /// calibrated and raw, nT
    pub field: [i32; 3],
    pub raw: [i32; 3],
    pub level: i32,
}

const SAMPLE: usize = 40;
const MOST: u32 = 1000;

/// What came of the data socket and is not a whole frame yet.
#[derive(Default)]
pub struct Frames(Vec<u8>);

impl Frames {
    /// The samples that are complete with BYTES; an error: this is not sensord's form.
    pub fn take(&mut self, bytes: &[u8]) -> Result<Vec<Sample>> {
        self.0.extend_from_slice(bytes);
        let (mut samples, mut done) = (vec![], 0);
        loop {
            let mut r = Reader::new(&self.0[done..]);
            let Ok(count) = r.u32() else { break };
            if count > MOST {
                return Err(Failed::new(format!("a frame of {count} samples")));
            }
            let Ok(frame) = r.bytes(count as usize * SAMPLE) else { break };
            for s in frame.chunks_exact(SAMPLE) {
                samples.push(sample(s)?);
            }
            done += 4 + frame.len();
        }
        self.0.drain(..done);
        Ok(samples)
    }
}

fn sample(bytes: &[u8]) -> Result<Sample> {
    let mut r = Reader::new(bytes);
    let time = i64::try_from(r.u64()?).ok().and_then(|us| us.checked_mul(1000)).ok_or_else(|| Failed::new("a sample's time"))?;
    let field = [r.i32()?, r.i32()?, r.i32()?];
    let raw = [r.i32()?, r.i32()?, r.i32()?];
    Ok(Sample { time, field, raw, level: r.i32()? })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(count: u32, us: u64) -> Vec<u8> {
        let mut f = count.to_le_bytes().to_vec();
        for _ in 0..count {
            f.extend(us.to_le_bytes());
            (1i32..8).for_each(|v| f.extend(v.to_le_bytes()));
            f.extend([0; 4]);
        }
        f
    }

    #[test]
    fn frames_in_any_pieces() {
        let whole = [frame(2, 5), frame(0, 0), frame(1, 6)].concat();
        for size in [1, 3, 40, 44, 1000] {
            let mut frames = Frames::default();
            let samples: Vec<Sample> = whole.chunks(size).flat_map(|c| frames.take(c).unwrap()).collect();
            assert_eq!(samples.iter().map(|s| s.time).collect::<Vec<_>>(), [5000, 5000, 6000]);
            assert_eq!(samples[0], Sample { time: 5000, field: [1, 2, 3], raw: [4, 5, 6], level: 7 });
            assert!(frames.0.is_empty());
        }
        assert!(Frames::default().take(&frame(MOST, 1)).is_ok());
        assert!(Frames::default().take(&(MOST + 1).to_le_bytes()).is_err());
        assert!(Frames::default().take(&frame(1, u64::MAX)).is_err());
    }

    #[test]
    fn what_a_magnetometer_names() {
        let all = [(-10.0, 5.0, 0.0), (-3000.0, 4000.0, 2.0), (0.0, 1.0, 1.0)];
        assert_eq!(widest(&all), Some(Range(-3000.0, 4000.0, 1.0)));
        assert_eq!((widest(&[]), widest(&[(f64::NAN, 1.0, 1.0)])), (None, None));
        let field = Range(-3000.0, 4000.0, 0.0);
        assert_eq!(info(Range(10.0, 1000.0, 0.0), field), Some(Info { min_us: 10_000, max_us: 1_000_000, range: 4.0, resolution: 0.001 }));
        for i in [Range(0.0, 1.0, 0.0), Range(5.0, 1.0, 0.0)] {
            assert_eq!(info(i, field), None);
        }
        assert_eq!(info(Range(1.0, 1.0, 0.0), Range(0.0, 0.0, 1.0)), None);
    }
}
