//! ahl_sensors: the sensors helper of AHL's sensors HAL, whose sub-HAL (aosp/vendor/ahl/hal/sensors/SubHal.cpp) is in a bionic sandbox without a
//! bus and gets the desktop's sensors from here over a socket (protocol ahl_sensors.h).
//!
//!   ahl_sensors                         prints the sensors the desktop has now, one name per line (hal.rs: Sensor::name)
//!   ahl_sensors serve BOOT  beside the HAL (ahl sandbox hal), in a sandbox of its own: serves its end of a socket pair, the standard input; BOOT: the
//!                                       names the world started with, separated by spaces
//!
//! iio-sensor-proxy (net.hadess.SensorProxy on the system bus): HasAmbientLight with unit "lux" (LightLevel; a "vendor" unit is no lux),
//! HasProximity (ProximityNear), HasAccelerometer (AccelerometerOrientation: normal, right-up, bottom-up, left-up). The service updates a
//! reading only while a client has claimed the sensor: claimed while the HAL has it active. A refused claim (polkit: no active session) fails
//! the activation like a device's sensor that cannot be enabled. Its compass is no Android sensor. The magnetometer is SensorFW's
//! (sensorfw.rs), a session of it while the HAL has it active. Without the system bus or a service's name its sensors are not there.

#![forbid(unsafe_code)]

mod hal;
mod sensorfw;

use base::bus::zvariant::{OwnedValue, Value};
use base::bus::{body, Bus, Call, CallError, Change, Event, Message, Objects, Which};
use base::helper::{role, Role};
use base::{message, wait, About, Result};
use hal::{FromHal, Info, Sensor, ToHal};
use rustix::time::{clock_gettime, ClockId};
use sensorfw::{Frames, Range};
use std::os::fd::{AsFd, OwnedFd};
use std::process::ExitCode;
use std::time::{Duration, Instant};

const SERVICE: &str = "net.hadess.SensorProxy";
const OBJECT: &str = "/net/hadess/SensorProxy";
const BUS_LIMIT: Duration = Duration::from_secs(5);
/// until a data socket that ended is asked for again
const AGAIN: Duration = Duration::from_secs(1);

pub fn main() -> ExitCode {
    base::ended("ahl_sensors", run())
}

fn run() -> Result<()> {
    match role(1)? {
        Role::Serving(hal, own) => Sensors::new(Some(hal))?.serve(&own[0].to_string_lossy()),
        Role::Asked => {
            let mut s = Sensors::new(None)?;
            s.settle(|s| s.proxy_known && !matches!(s.fw, Fw::Unknown | Fw::Probing { .. }))?;
            Sensor::ALL.into_iter().filter(|k| s.has(*k)).for_each(|k| println!("{}", k.name()));
            Ok(())
        }
    }
}

/// What iio-sensor-proxy calls a sensor: whether it has it, its reading, its claim and its release.
struct Names {
    has: &'static str,
    reading: &'static str,
    claim: &'static str,
    release: &'static str,
}

fn names(s: Sensor) -> Option<Names> {
    let n = |has, reading, claim, release| Some(Names { has, reading, claim, release });
    match s {
        Sensor::Light => n("HasAmbientLight", "LightLevel", "ClaimLight", "ReleaseLight"),
        Sensor::Proximity => n("HasProximity", "ProximityNear", "ClaimProximity", "ReleaseProximity"),
        Sensor::Orientation => n("HasAccelerometer", "AccelerometerOrientation", "ClaimAccelerometer", "ReleaseAccelerometer"),
        Sensor::MagneticField | Sensor::MagneticFieldUncalibrated => None,
    }
}

/// A reading as the protocol's value; none: it has none now (an orientation that is not known).
fn reading(s: Sensor, v: &Value) -> Option<f64> {
    match (s, v) {
        (Sensor::Light, Value::F64(lux)) => Some(*lux),
        (Sensor::Proximity, Value::Bool(near)) => Some(f64::from(u8::from(*near))),
        (Sensor::Orientation, Value::Str(side)) => match side.as_str() {
            "normal" => Some(0.0),
            "right-up" => Some(1.0),
            "bottom-up" => Some(2.0),
            "left-up" => Some(3.0),
            _ => None,
        },
        _ => None,
    }
}

/// What an event of the bus is about.
#[derive(Clone)]
enum On {
    Proxy,
    Object,
    All,
    Claimed(Sensor),
    Reading(Sensor),
    Fw,
    Probe(Step),
    Session,
}

/// What SensorFW is asked for before its magnetometer is known, in this order.
#[derive(Clone, Copy, PartialEq)]
enum Step {
    Load,
    Request,
    Intervals,
    Ranges,
}

enum Fw {
    /// whether it is there is not known yet
    Unknown,
    /// no SensorFW, or none with a magnetometer
    None,
    /// session: one of its own, without which its object is not there
    Probing {
        session: Option<i32>,
        intervals: Option<Range>,
    },
    There {
        info: Info,
        session: Session,
    },
}

/// SensorFW's session of the magnetometer.
enum Session {
    None,
    Asked,
    /// the data socket is there, sensord's byte not yet
    Connected {
        id: i32,
        socket: OwnedFd,
        end: Instant,
    },
    Running {
        id: i32,
        socket: OwnedFd,
        frames: Frames,
        interval_ms: i32,
    },
    /// it ended by itself
    Again(Instant),
    /// not asked for again before the next activation
    Refused,
}

#[derive(Clone, Copy, Default, PartialEq)]
enum Claim {
    #[default]
    None,
    Asked,
    Held,
}

#[derive(Clone, Copy, Default)]
struct State {
    /// as told to the HAL
    present: bool,
    /// the HAL has it active
    wanted: bool,
    /// the HAL waits for the answer to its activation
    answer: bool,
    /// iio-sensor-proxy's
    claim: Claim,
    /// the period the HAL wants, 0: none is named
    rate_us: i64,
}

struct Sensors {
    /// none: only asked what is there
    hal: Option<OwnedFd>,
    bus: Bus<On>,
    proxy: Objects,
    proxy_known: bool,
    fw: Fw,
    sensors: [State; Sensor::ALL.len()],
    /// the HAL's START has come
    started: bool,
}

impl Sensors {
    fn new(hal: Option<OwnedFd>) -> Result<Sensors> {
        let mut bus = Bus::open_or_none(Which::System, BUS_LIMIT)?;
        let proxy = Objects::new(SERVICE, OBJECT);
        proxy.listen(&mut bus, &On::Object)?;
        bus.watch(On::Proxy, SERVICE)?;
        bus.watch(On::Fw, sensorfw::SERVICE)?;
        Ok(Sensors { hal, bus, proxy, proxy_known: false, fw: Fw::Unknown, sensors: Default::default(), started: false })
    }

    /// Until DONE, or the services have had their time.
    fn settle(&mut self, done: fn(&Sensors) -> bool) -> Result<()> {
        let end = Instant::now() + BUS_LIMIT;
        while !done(self) && Instant::now() < end {
            wait::any(&[self.bus.as_fd()], self.bus.end().into_iter().chain([end]).min()).about("waiting")?;
            for event in self.bus.events() {
                self.event(event);
            }
        }
        Ok(())
    }

    fn serve(mut self, boot: &str) -> Result<()> {
        let boot: Vec<&str> = boot.split([' ', ',', '\n']).collect();
        let named = |s: Sensor| boot.contains(&s.name());
        // (a continuous sensor of the list names its info)
        if Sensor::ALL.into_iter().any(|s| s.magnetic() && named(s)) {
            self.settle(|s| !matches!(s.fw, Fw::Unknown | Fw::Probing { .. }))?;
        }
        for s in Sensor::ALL.into_iter().filter(|s| named(*s)) {
            match self.fw {
                Fw::There { info, .. } if s.magnetic() => self.to_hal(&ToHal::Boot(s, info)),
                _ if s.magnetic() => {}
                _ => self.to_hal(&ToHal::Boot(s, Info::default())),
            }
        }
        self.to_hal(&ToHal::Ready);
        let mut buffer = [0; hal::SIZE];
        loop {
            let (data, end) = match &self.fw {
                Fw::There { session: Session::Connected { socket, end, .. }, .. } => (Some(socket.as_fd()), Some(*end)),
                Fw::There { session: Session::Running { socket, .. }, .. } => (Some(socket.as_fd()), None),
                Fw::There { session: Session::Again(at), .. } => (None, Some(*at)),
                _ => (None, None),
            };
            let Some(hal) = &self.hal else { return Ok(()) };
            let fds: Vec<_> = [hal.as_fd(), self.bus.as_fd()].into_iter().chain(data).collect();
            let ready = wait::any(&fds, end.into_iter().chain(self.bus.end()).min()).about("waiting")?;
            if ready[0].input {
                match message::receive(hal, &mut buffer) {
                    Ok(Some((n, _))) => match FromHal::try_from(&buffer[..n]) {
                        Ok(m) => self.hal_says(&m),
                        Err(e) => eprintln!("ahl_sensors: {}", e.text),
                    },
                    Ok(None) => return Ok(()),
                    Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_sensors: {e}"),
                    Err(e) => return Err(e).about("the HAL"),
                }
            }
            for event in self.bus.events() {
                self.event(event);
            }
            if ready.get(2).is_some_and(|r| r.input) {
                self.data();
            }
            self.session_time();
        }
    }

    fn to_hal(&self, m: &ToHal) {
        if let Some(Err(e)) = self.hal.as_ref().map(|h| message::send(h, &m.bytes(), &[])) {
            eprintln!("ahl_sensors: the HAL: {e}");
        }
    }

    fn hal_says(&mut self, m: &FromHal) {
        match *m {
            FromHal::Start => {
                for s in Sensor::ALL {
                    self.release(s);
                    let claim = self.sensors[s as usize].claim;
                    self.sensors[s as usize] = State { claim, ..State::default() };
                }
                self.end_session(true);
                self.started = true;
            }
            FromHal::Activate(s, true) => {
                let state = &mut self.sensors[s as usize];
                (state.wanted, state.answer) = (true, true);
                if let (true, Fw::There { session: session @ (Session::Refused | Session::Again(_)), .. }) = (s.magnetic(), &mut self.fw) {
                    *session = Session::None;
                }
            }
            FromHal::Activate(s, false) => {
                let state = &mut self.sensors[s as usize];
                (state.wanted, state.answer) = (false, false);
                self.release(s);
            }
            FromHal::Rate(s, us) => {
                self.sensors[s as usize].rate_us = us;
                self.set_rate();
                return;
            }
        }
        self.update();
    }

    fn event(&mut self, event: Event<On>) {
        match event {
            Event::Owner(On::Proxy, owner) => {
                self.proxy.clear();
                for s in &mut self.sensors {
                    // (its claims went with it; one that is asked for gets its answer)
                    if s.claim == Claim::Held {
                        s.claim = Claim::None;
                    }
                }
                self.proxy_known = owner.is_none();
                if owner.is_some() {
                    self.proxy.ask_one(&mut self.bus, On::All, OBJECT, SERVICE);
                }
                self.update();
            }
            Event::Answer(On::All, answer) => {
                self.proxy_known = true;
                if let Err(e) = answer.and_then(|m| self.proxy.properties(OBJECT, SERVICE, &m)) {
                    eprintln!("ahl_sensors: {SERVICE}: {e}");
                }
                self.update();
            }
            Event::Signal(_, m) => {
                let Some(Change::Properties { names: changed, .. }) = self.proxy.signal(&m) else { return };
                self.update();
                for s in Sensor::ALL {
                    if let Some(n) = names(s).filter(|n| changed.iter().any(|c| c == n.reading)) {
                        self.read(s, self.proxy.value(OBJECT, SERVICE, n.reading));
                    }
                }
            }
            Event::Answer(On::Claimed(s), answer) => self.claimed(s, answer.err()),
            Event::Answer(On::Reading(s), answer) => match answer.and_then(|m| body::<OwnedValue>(&m)) {
                Ok(v) => self.read(s, Some(&v)),
                Err(e) => eprintln!("ahl_sensors: the {} now: {e}", s.name()),
            },
            Event::Owner(On::Fw, owner) => {
                self.end_session(false);
                self.fw = Fw::None;
                if owner.is_some() {
                    self.fw = Fw::Probing { session: None, intervals: None };
                    sensorfw::load(&mut self.bus, On::Probe(Step::Load));
                }
                self.update();
            }
            Event::Answer(On::Probe(step), answer) => self.probed(step, answer),
            Event::Answer(On::Session, answer) => self.session_answered(answer),
            Event::Answer(..) | Event::Owner(..) | Event::Call(_) | Event::Closed => {}
        }
    }

    /// What the desktop has now.
    fn has(&self, s: Sensor) -> bool {
        let Some(n) = names(s) else { return matches!(self.fw, Fw::There { .. }) };
        self.proxy.get::<bool>(OBJECT, SERVICE, n.has) == Some(true)
            && (s != Sensor::Light || self.proxy.get::<&str>(OBJECT, SERVICE, "LightLevelUnit") == Some("lux"))
    }

    /// Tells the HAL what came and went, and claims what it wants of it.
    fn update(&mut self) {
        if !self.started {
            return;
        }
        for s in Sensor::ALL {
            let (has, i) = (self.has(s), s as usize);
            if has != self.sensors[i].present {
                self.sensors[i].present = has;
                if !has && self.sensors[i].claim == Claim::Held {
                    self.sensors[i].claim = Claim::None;
                }
                eprintln!("ahl_sensors: {} {}", s.name(), if has { "there" } else { "gone" });
                let info = if let (true, Fw::There { info, .. }) = (s.magnetic(), &self.fw) { *info } else { Info::default() };
                self.to_hal(&ToHal::Present(s, has.then_some(info)));
            }
            if let (Some(n), State { present: true, wanted: true, claim: Claim::None, .. }) = (names(s), self.sensors[i]) {
                self.sensors[i].claim = Claim::Asked;
                self.bus.call(On::Claimed(s), Call::new(SERVICE, OBJECT, SERVICE, n.claim).no_start(), &());
            }
            // held already, or not there: silent until it is
            if !s.magnetic() && self.sensors[i].claim != Claim::Asked || !has {
                self.answer(s, true);
            }
        }
        self.session();
    }

    /// The answer to an activation the HAL waits for.
    fn answer(&mut self, s: Sensor, active: bool) {
        let state = &mut self.sensors[s as usize];
        if !std::mem::take(&mut state.answer) {
            return;
        }
        state.wanted &= active;
        self.to_hal(&ToHal::Activated(s, active));
    }

    // ---- iio-sensor-proxy

    fn read(&self, s: Sensor, value: Option<&Value>) {
        let state = self.sensors[s as usize];
        if let (Claim::Held, true, Some(v)) = (state.claim, state.wanted, value.and_then(|v| reading(s, v))) {
            self.to_hal(&ToHal::Value(s, v));
        }
    }

    fn release(&mut self, s: Sensor) {
        let Some(n) = names(s).filter(|_| self.sensors[s as usize].claim == Claim::Held) else { return };
        self.sensors[s as usize].claim = Claim::None;
        self.bus.tell(Call::new(SERVICE, OBJECT, SERVICE, n.release).no_start(), &());
        eprintln!("ahl_sensors: {} released", s.name());
    }

    fn claimed(&mut self, s: Sensor, error: Option<CallError>) {
        let Some(n) = names(s) else { return };
        let i = s as usize;
        self.sensors[i].claim = Claim::None;
        match error {
            None => {
                self.sensors[i].claim = Claim::Held;
                if !self.sensors[i].wanted || !self.sensors[i].present {
                    self.release(s);
                    self.answer(s, true);
                    return;
                }
                eprintln!("ahl_sensors: {} claimed", s.name());
                self.answer(s, true);
                // (the reading of now from the service itself: what is known here is as old as the last change it sent)
                let call = Call::new(SERVICE, OBJECT, "org.freedesktop.DBus.Properties", "Get").no_start();
                self.bus.call(On::Reading(s), call, &(SERVICE, n.reading));
            }
            // the service went meanwhile: silent until it is back
            Some(e) if ["NoReply", "ServiceUnknown", "NameHasNoOwner"].iter().any(|n| e.name().strip_prefix("org.freedesktop.DBus.Error.") == Some(n)) => {
                eprintln!("ahl_sensors: {}: {e}", n.claim);
                self.answer(s, true);
            }
            // refused: an activation that waits fails; one before stays silent until the next one
            Some(e) => {
                let waits = self.sensors[i].answer;
                eprintln!("ahl_sensors: {}: {e}{}", n.claim, if waits { ": the sensor is not activated" } else { "" });
                if e == CallError::Late {
                    self.bus.tell(Call::new(SERVICE, OBJECT, SERVICE, n.release).no_start(), &());
                    // (it may have it later)
                }
                self.answer(s, false);
            }
        }
    }

    // ---- SensorFW

    fn probed(&mut self, step: Step, answer: std::result::Result<Message, CallError>) {
        let Fw::Probing { session, intervals } = &mut self.fw else {
            // (SensorFW went meanwhile, and the session with it)
            return;
        };
        let next = match step {
            Step::Load => answer.and_then(|m| body::<bool>(&m)).and_then(|has| {
                if !has {
                    return Err(CallError::Unfit("no magnetometer".into()));
                }
                sensorfw::request(&mut self.bus, On::Probe(Step::Request));
                Ok(None)
            }),
            Step::Request => sensorfw::session(answer).map(|s| {
                *session = Some(s);
                sensorfw::intervals(&mut self.bus, On::Probe(Step::Intervals));
                None
            }),
            Step::Intervals => sensorfw::range(answer).map(|r| {
                *intervals = Some(r);
                sensorfw::ranges(&mut self.bus, On::Probe(Step::Ranges));
                None
            }),
            Step::Ranges => sensorfw::range(answer).and_then(|r| {
                let info = intervals.and_then(|i| sensorfw::info(i, r));
                info.map(Some).ok_or_else(|| CallError::Unfit("no intervals or range of its magnetometer".into()))
            }),
        };
        if matches!(next, Ok(None)) {
            return;
        }
        if let Some(s) = *session {
            sensorfw::release(&mut self.bus, s);
        }
        self.fw = match next {
            Ok(Some(info)) => Fw::There { info, session: Session::None },
            Ok(None) => return,
            Err(e) => {
                eprintln!("ahl_sensors: SensorFW: {e}");
                Fw::None
            }
        };
        self.update();
    }

    fn magnetic(&self, is: fn(&State) -> bool) -> bool {
        Sensor::ALL.iter().any(|s| s.magnetic() && is(&self.sensors[*s as usize]))
    }

    /// The session as it has to be for what the HAL wants.
    fn session(&mut self) {
        let wanted = self.magnetic(|s| s.wanted);
        let Fw::There { session, .. } = &mut self.fw else { return };
        match session {
            Session::None if wanted => {
                *session = Session::Asked;
                sensorfw::request(&mut self.bus, On::Session);
            }
            Session::Running { .. } if wanted => {
                self.set_rate();
                self.answer_magnetic(true);
            }
            // (one that is asked for ends with its answer)
            Session::None | Session::Asked => {}
            _ if !wanted => self.end_session(true),
            _ => {}
        }
    }

    fn answer_magnetic(&mut self, active: bool) {
        Sensor::ALL.into_iter().filter(|s| s.magnetic()).for_each(|s| self.answer(s, active));
    }

    fn session_answered(&mut self, answer: std::result::Result<Message, CallError>) {
        let wanted = self.magnetic(|s| s.wanted);
        let session = sensorfw::session(answer);
        let Fw::There { session: now @ Session::Asked, .. } = &mut self.fw else { return };
        *now = Session::None;
        match session {
            Ok(id) if !wanted => sensorfw::release(&mut self.bus, id),
            Ok(id) => match sensorfw::data_socket(id) {
                Ok(socket) => *now = Session::Connected { id, socket, end: Instant::now() + sensorfw::LIMIT },
                Err(e) => {
                    sensorfw::release(&mut self.bus, id);
                    self.refused(&e.text);
                }
            },
            Err(e) => self.refused(&e.to_string()),
        }
    }

    fn refused(&mut self, why: &str) {
        eprintln!("ahl_sensors: SensorFW refused a session of its magnetometer: {why}: the sensor is not activated");
        if let Fw::There { session, .. } = &mut self.fw {
            *session = Session::Refused;
        }
        self.answer_magnetic(false);
    }

    /// The data socket has something.
    fn data(&mut self) {
        let mut buffer = [0; 16384];
        let Fw::There { session, .. } = &mut self.fw else { return };
        match session {
            Session::Connected { socket, .. } => {
                let tag = rustix::io::read(&*socket, &mut buffer[..1]);
                let Session::Connected { id, socket, .. } = std::mem::replace(session, Session::None) else { return };
                if tag != Ok(1) {
                    sensorfw::release(&mut self.bus, id);
                    return self.refused("its data socket ended");
                }
                *session = Session::Running { id, socket, frames: Frames::default(), interval_ms: 0 };
                self.set_rate();
                sensorfw::start(&mut self.bus, id);
                eprintln!("ahl_sensors: SensorFW's magnetometer: session {id}");
                self.answer_magnetic(true);
            }
            Session::Running { socket, frames, .. } => {
                let samples = match rustix::io::read(&*socket, &mut buffer) {
                    Ok(n) if n > 0 => frames.take(&buffer[..n]),
                    Err(rustix::io::Errno::AGAIN) => return,
                    Ok(_) => Err(base::Failed::new("it is closed")),
                    Err(e) => Err(base::Failed::new(e.to_string())),
                };
                match samples {
                    Ok(samples) => self.fields(&samples),
                    Err(e) => {
                        eprintln!("ahl_sensors: SensorFW's data socket: {}", e.text);
                        self.end_session(true);
                        if let Fw::There { session, .. } = &mut self.fw {
                            *session = Session::Again(Instant::now() + AGAIN);
                        }
                    }
                }
            }
            _ => {}
        }
    }

    /// What waits for its time only.
    fn session_time(&mut self) {
        let Fw::There { session, .. } = &mut self.fw else { return };
        match session {
            Session::Connected { id, end, .. } if *end <= Instant::now() => {
                sensorfw::release(&mut self.bus, *id);
                self.refused("its data socket does not answer");
            }
            Session::Again(at) if *at <= Instant::now() => {
                *session = Session::None;
                self.session();
            }
            _ => {}
        }
    }

    fn fields(&self, samples: &[sensorfw::Sample]) {
        let ns = |c| {
            let t = clock_gettime(c);
            t.tv_sec * 1_000_000_000 + t.tv_nsec
        };
        let offset = ns(ClockId::Boottime) - ns(ClockId::Monotonic);
        let ut = |nt: i32| nt as f32 / 1000.0;
        for s in samples {
            let (time, accuracy) = (s.time.saturating_add(offset), s.level.clamp(0, 3));
            let bias = |i: usize| s.raw[i].saturating_sub(s.field[i]);
            for (sensor, field) in [
                (Sensor::MagneticField, [ut(s.field[0]), ut(s.field[1]), ut(s.field[2]), 0.0, 0.0, 0.0]),
                (Sensor::MagneticFieldUncalibrated, [ut(s.raw[0]), ut(s.raw[1]), ut(s.raw[2]), ut(bias(0)), ut(bias(1)), ut(bias(2))]),
            ] {
                if self.sensors[sensor as usize].wanted {
                    self.to_hal(&ToHal::Field { sensor, time, field, accuracy });
                }
            }
        }
    }

    /// The session's interval: the shortest that is wanted.
    fn set_rate(&mut self) {
        let wanted = Sensor::ALL.iter().filter(|s| s.magnetic()).map(|s| self.sensors[*s as usize]).filter(|s| s.wanted && s.rate_us > 0);
        let (Some(us), Fw::There { info, session: Session::Running { id, interval_ms, .. } }) = (wanted.map(|s| s.rate_us).min(), &mut self.fw) else { return };
        let ms = i32::try_from(us.max(info.min_us.into()).saturating_add(500) / 1000).unwrap_or(i32::MAX).max(1);
        if ms != *interval_ms {
            *interval_ms = ms;
            sensorfw::set_interval(&mut self.bus, *id, ms);
        }
    }

    /// The session ends; CALLS: SensorFW is still there to be told.
    fn end_session(&mut self, calls: bool) {
        let Fw::There { session, .. } = &mut self.fw else { return };
        if matches!(session, Session::Asked) && calls {
            return; // (its answer finds that it is not wanted)
        }
        let (Session::Connected { id, .. } | Session::Running { id, .. }) = std::mem::replace(session, Session::None) else { return };
        if calls {
            sensorfw::stop(&mut self.bus, id);
            sensorfw::release(&mut self.bus, id);
        }
        eprintln!("ahl_sensors: SensorFW's magnetometer released");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn readings_of_the_right_type_only() {
        let text = |s: &'static str| Value::from(s);
        assert_eq!((reading(Sensor::Light, &1.5.into()), reading(Sensor::Light, &1u32.into())), (Some(1.5), None));
        assert_eq!((reading(Sensor::Proximity, &true.into()), reading(Sensor::Proximity, &1.0.into())), (Some(1.0), None));
        assert_eq!((reading(Sensor::Orientation, &text("left-up")), reading(Sensor::Orientation, &text("undefined"))), (Some(3.0), None));
        assert_eq!(reading(Sensor::MagneticField, &1.5.into()), None);
    }
}
