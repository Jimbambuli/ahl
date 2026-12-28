//! ahl_location: the location helper of AHL's GNSS HAL (aosp/vendor/ahl/hal/gnss/Gnss.cpp, bionic, no bus), which gets locations from here over a
//! socket (protocol ahl_location.h).
//!
//!   ahl_location FD PROGRAM ARG...  starts PROGRAM (ahl sandbox hal) with one end of a socket pair at FD and serves the other end
//!
//! The world has the GNSS HAL only when it is its GPS (device-world.sh, ahl.Hals): AHL Settings' "place set by hand, also as GPS", or "desktop
//! location" with a satellite receiver. What it reports says the broker's file (source.rs), read again while the HAL wants locations:
//!  - the place set by hand at the HAL's interval: the network provider's place, never the desktop's;
//!  - GeoClue's locations through xdg-desktop-portal's location portal (a session while the HAL wants locations, exact accuracy asked), only those
//!    GeoClue made of a receiver's sentences (Description "GPS GGA", "GPS RMC", "GPS GGA+RMC"); its Wi-Fi, IP or static places are the network
//!    provider's.
//!
//! Never the place in a log.

#![forbid(unsafe_code)]

mod hal;
mod source;

use base::bus::zvariant::{OwnedObjectPath, OwnedValue, Value};
use base::bus::{body, Bus, Call, CallError, Event, Message, Rule, Which};
use base::helper::{role, Role};
use base::{message, wait, About, Failed, Result};
use hal::{Fix, FromHal, State};
use source::Source;
use std::collections::HashMap;
use std::os::fd::{AsFd, OwnedFd};
use std::process::ExitCode;
use std::time::{Duration, Instant, SystemTime};

const PORTAL: &str = "org.freedesktop.portal.Desktop";
const OBJECT: &str = "/org/freedesktop/portal/desktop";
const LOCATION: &str = "org.freedesktop.portal.Location";
const REQUEST: &str = "org.freedesktop.portal.Request";
const SESSION: &str = "org.freedesktop.portal.Session";
/// the location portal's accuracy "exact"
const EXACT: u32 = 5;

const BUS_LIMIT: Duration = Duration::from_secs(5);
/// how often the broker's file is read while locations are wanted
const CHECK: Duration = Duration::from_secs(2);
const SHORTEST: Duration = Duration::from_secs(1);

pub fn main() -> ExitCode {
    base::ended("ahl_location", run())
}

fn run() -> Result<()> {
    match role(0)? {
        Role::Serving(hal, _) => Location::new(hal)?.serve(),
        Role::Asked => Err(Failed { status: 2, text: "usage: FD PROGRAM ARG...".into() }),
    }
}

#[derive(Clone)]
enum On {
    Portal,
    /// a signal of the portal's: a location, an answer to a request, the end of a session
    Said,
    Created,
    Started,
}

/// The portal's session, with the HAL's interval it was asked for.
enum Session {
    None,
    /// asked for; what is wanted when it comes counts
    Creating {
        interval: u32,
    },
    /// waits for the user's or the desktop's answer to the request
    Starting {
        path: OwnedObjectPath,
        interval: u32,
        request: String,
    },
    Running {
        path: OwnedObjectPath,
        interval: u32,
    },
}

/// What the HAL wants.
struct Wanted {
    interval: u32,
    source: Source,
    /// the place's next time
    place: Option<Instant>,
    check: Instant,
}

struct Location {
    hal: OwnedFd,
    bus: Bus<On>,
    wanted: Option<Wanted>,
    session: Session,
    /// for the tokens
    serial: u32,
}

impl Location {
    fn new(hal: OwnedFd) -> Result<Location> {
        let mut bus = Bus::open_or_none(Which::Session, BUS_LIMIT)?;
        for (interface, signal) in [(LOCATION, "LocationUpdated"), (REQUEST, "Response"), (SESSION, "Closed")] {
            bus.listen(On::Said, &Rule { sender: Some(PORTAL), path: Some(OBJECT), below: true, interface: Some(interface), signal: Some(signal) })?;
        }
        bus.watch(On::Portal, PORTAL)?;
        Ok(Location { hal, bus, wanted: None, session: Session::None, serial: 0 })
    }

    fn serve(mut self) -> Result<()> {
        let mut buffer = [0; hal::SIZE];
        loop {
            let times = self.wanted.iter().flat_map(|w| [w.place, Some(w.check)]);
            let end = times.chain([self.bus.end()]).flatten().min();
            if wait::any(&[self.hal.as_fd(), self.bus.as_fd()], end).about("waiting")?[0].input {
                match message::receive(&self.hal, &mut buffer) {
                    Ok(Some((n, _))) => match FromHal::try_from(&buffer[..n]) {
                        Ok(FromHal::Start(interval)) => self.start(interval),
                        Ok(FromHal::Stop) => {
                            self.wanted = None;
                            self.close();
                        }
                        Err(e) => eprintln!("ahl_location: {}", e.text),
                    },
                    Ok(None) => return Ok(()),
                    Err(e) if e.kind() == std::io::ErrorKind::InvalidData => eprintln!("ahl_location: {e}"),
                    Err(e) => return Err(e).about("the HAL"),
                }
            }
            for event in self.bus.events() {
                self.event(event);
            }
            self.times();
        }
    }

    fn to_hal(&self, m: &[u8]) {
        if let Err(e) = message::send(&self.hal, m, &[]) {
            eprintln!("ahl_location: the HAL: {e}");
        }
    }

    fn state(&self, s: State) {
        self.to_hal(&s.bytes());
    }

    // ---- what is wanted

    /// The HAL wants locations; one that has them already may want them at another interval.
    fn start(&mut self, interval: u32) {
        let source = Source::now();
        let same = self.wanted.as_ref().is_some_and(|w| w.interval == interval && w.source == source);
        let new = self.wanted.as_ref().is_none_or(|w| w.source != source);
        let place = self.wanted.as_ref().and_then(|w| w.place).filter(|_| same);
        self.wanted = Some(Wanted { interval, source, place, check: Instant::now() + CHECK });
        match source {
            Source::Desktop => self.open(),
            Source::Nothing if new => self.nothing(),
            Source::Place(_) if place.is_none() => self.place(),
            _ => {}
        }
    }

    /// The broker's file names another source or another place.
    fn changed(&mut self, source: Source) {
        let Some(w) = &mut self.wanted else { return };
        (w.source, w.place) = (source, None);
        match source {
            Source::Desktop => self.open(),
            Source::Nothing => self.nothing(),
            Source::Place(_) => self.place(),
        }
    }

    fn nothing(&mut self) {
        self.close();
        eprintln!("ahl_location: the place set by hand is the network provider's alone: no GPS location");
    }

    fn place(&mut self) {
        self.close();
        self.state(State::Started);
        if let Some(w) = &mut self.wanted {
            w.place = Some(Instant::now());
        }
    }

    fn times(&mut self) {
        let now = Instant::now();
        let Some(w) = &mut self.wanted else { return };
        if w.check <= now {
            w.check = now + CHECK;
            let source = Source::now();
            if source != w.source {
                self.changed(source);
            }
        }
        let Some(w) = &mut self.wanted else { return };
        if let (Source::Place(fix), Some(at)) = (w.source, w.place.filter(|at| *at <= now)) {
            // (from the time it was due, so that the interval stays; after a sleep not all that were missed)
            let next = at + SHORTEST.max(Duration::from_millis(w.interval.into()));
            w.place = Some(if next > now { next } else { now + SHORTEST });
            eprintln!("ahl_location: the place set by hand (accuracy {:.0} m)", fix.accuracy);
            self.to_hal(&Fix { time_ms: now_ms(), ..fix }.bytes());
        }
    }

    // ---- the desktop's

    /// The interval a session of the portal is wanted with; none: none is.
    fn portal_wanted(&self) -> Option<u32> {
        self.wanted.as_ref().filter(|w| w.source == Source::Desktop).map(|w| w.interval)
    }

    /// A session as it is wanted, unless it is there.
    fn open(&mut self) {
        let Some(wanted) = self.portal_wanted() else { return };
        match self.session {
            // (created() goes on with what is wanted then)
            Session::Creating { .. } => return,
            Session::Starting { interval, .. } | Session::Running { interval, .. } if interval == wanted => return,
            _ => self.close(),
        }
        let options = HashMap::from([
            ("session_handle_token", Value::from(self.token())),
            ("distance-threshold", 0u32.into()),
            // (GeoClue's: seconds)
            ("time-threshold", (wanted / 1000).into()),
            ("accuracy", EXACT.into()),
        ]);
        self.session = Session::Creating { interval: wanted };
        self.bus.call(On::Created, Call::new(PORTAL, OBJECT, LOCATION, "CreateSession"), &(options,));
        eprintln!("ahl_location: session asked (interval {wanted} ms)");
    }

    fn token(&mut self) -> String {
        self.serial += 1;
        format!("ahl{}", self.serial)
    }

    fn close(&mut self) {
        // (one that is being created is closed when it is there)
        if matches!(self.session, Session::Creating { .. }) {
            return;
        }
        if let Session::Starting { path, .. } | Session::Running { path, .. } = std::mem::replace(&mut self.session, Session::None) {
            self.bus.tell(Call::new(PORTAL, &path, SESSION, "Close").no_start(), &());
            eprintln!("ahl_location: session closed");
        }
    }

    fn event(&mut self, event: Event<On>) {
        match event {
            Event::Owner(On::Portal, owner) => {
                // (the session went with the one before; one that is asked for gets its answer)
                if matches!(self.session, Session::Starting { .. } | Session::Running { .. }) {
                    eprintln!("ahl_location: the portal went");
                    self.session = Session::None;
                }
                if owner.is_some() {
                    self.open();
                }
            }
            Event::Answer(On::Created, answer) => self.created(answer.and_then(|m| body::<OwnedObjectPath>(&m))),
            Event::Answer(On::Started, Err(e)) => {
                if matches!(self.session, Session::Starting { .. }) {
                    eprintln!("ahl_location: Start: {e}");
                    self.close();
                    self.state(State::Failed);
                }
            }
            Event::Signal(_, m) => self.said(&m),
            _ => {}
        }
    }

    fn created(&mut self, answer: std::result::Result<OwnedObjectPath, CallError>) {
        let Session::Creating { interval } = std::mem::replace(&mut self.session, Session::None) else { return };
        let wanted = self.portal_wanted();
        let path = match answer {
            Ok(path) => path,
            Err(_) if wanted.is_none() => return,
            // no portal, or the desktop's location services are off (the portal's lockdown: not allowed)
            Err(e) => {
                eprintln!("ahl_location: CreateSession: {e}");
                return self.state(if e.name() == "org.freedesktop.portal.Error.NotAllowed" { State::Refused } else { State::Failed });
            }
        };
        let token = self.token();
        let me = self.bus.me().trim_start_matches(':').replace('.', "_");
        let request = format!("{OBJECT}/request/{me}/{token}");
        let arguments = (path.clone(), "", HashMap::from([("handle_token", Value::from(token))]));
        self.session = Session::Starting { path, interval, request };
        if wanted != Some(interval) {
            // changed meanwhile
            self.close();
            return self.open();
        }
        // (the user may take any time)
        self.bus.call(On::Started, Call { limit: None, ..Call::new(PORTAL, OBJECT, LOCATION, "Start") }, &arguments);
    }

    fn said(&mut self, m: &Message) {
        let header = m.header();
        let (Some(member), Some(at)) = (header.member(), header.path()) else { return };
        match (member.as_str(), &self.session) {
            ("Response", Session::Starting { request, .. }) if request == at.as_str() => {
                let answer = body::<(u32, HashMap<String, OwnedValue>)>(m).map_or(2, |(r, _)| r);
                let (word, state) = match answer {
                    0 => ("allowed", State::Started),
                    1 => ("refused", State::Refused),
                    _ => ("failed", State::Failed),
                };
                eprintln!("ahl_location: start {word}");
                match std::mem::replace(&mut self.session, Session::None) {
                    Session::Starting { path, interval, .. } => self.session = Session::Running { path, interval },
                    other => self.session = other,
                }
                if answer != 0 {
                    self.close();
                }
                self.state(state);
            }
            ("Closed", Session::Starting { path, .. } | Session::Running { path, .. }) if path.as_str() == at.as_str() => {
                eprintln!("ahl_location: the desktop closed the session");
                self.session = Session::None;
                self.state(State::Failed);
            }
            // (the first may come before the request's answer)
            ("LocationUpdated", Session::Starting { path, .. } | Session::Running { path, .. }) => {
                let Ok((of, location)) = body::<(OwnedObjectPath, HashMap<String, OwnedValue>)>(m) else { return };
                if of == *path && Source::now() == Source::Desktop {
                    self.located(&location);
                }
            }
            _ => {}
        }
    }

    fn located(&self, location: &HashMap<String, OwnedValue>) {
        match receivers(location) {
            Ok(fix) => {
                // (never the place itself)
                eprintln!("ahl_location: fix (accuracy {:.0} m)", fix.accuracy);
                self.to_hal(&fix.bytes());
            }
            Err(e) => eprintln!("ahl_location: {e}"),
        }
    }
}

fn now_ms() -> i64 {
    let ms = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default().as_millis();
    i64::try_from(ms).unwrap_or_default()
}

/// A location of the portal's as the GPS's, if a satellite receiver made it.
fn receivers(location: &HashMap<String, OwnedValue>) -> std::result::Result<Fix, &'static str> {
    let number = |name: &str| match location.get(name).map(|v| &**v) {
        Some(Value::F64(v)) if v.is_finite() => Some(*v),
        _ => None,
    };
    let (Some(latitude), Some(longitude)) = (number("Latitude"), number("Longitude")) else { return Err("a location of the desktop without a place") };
    if !matches!(location.get("Description").map(|v| &**v), Some(Value::Str(d)) if d.starts_with("GPS ")) {
        return Err("a location of the desktop not of a satellite receiver: not the GPS's");
    }
    let time = match location.get("Timestamp").map(|v| &**v) {
        Some(Value::Structure(t)) => match t.fields() {
            [Value::U64(s), Value::U64(us)] => s.checked_mul(1000).and_then(|ms| i64::try_from(ms.checked_add(us / 1000)?).ok()),
            _ => None,
        },
        _ => None,
    };
    let fix = Fix {
        latitude,
        longitude,
        accuracy: number("Accuracy").unwrap_or_default(),
        // (what GeoClue does not know: the lowest double, -1)
        altitude: number("Altitude").filter(|a| *a != f64::MIN),
        speed: number("Speed").filter(|s| *s >= 0.0),
        bearing: number("Heading").filter(|b| *b >= 0.0),
        time_ms: time.unwrap_or_else(now_ms),
    };
    if fix.valid() {
        Ok(fix)
    } else {
        Err("a location of the desktop that is none")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn location(changes: &[(&str, Value)]) -> HashMap<String, OwnedValue> {
        let time = Value::from((100u64, 5000u64));
        let all = [("Latitude", 47.5.into()), ("Longitude", 8.5.into()), ("Accuracy", 4.0.into()), ("Altitude", f64::MIN.into())];
        let more = [("Speed", (-1.0).into()), ("Heading", 90.0.into()), ("Description", "GPS GGA".into()), ("Timestamp", time)];
        all.iter().chain(&more).chain(changes).map(|(n, v)| (n.to_string(), v.try_to_owned().unwrap())).collect()
    }

    #[test]
    fn a_receivers_location() {
        let fix = Fix { latitude: 47.5, longitude: 8.5, accuracy: 4.0, altitude: None, speed: None, bearing: Some(90.0), time_ms: 100_005 };
        assert_eq!(receivers(&location(&[])), Ok(fix));
        let known = receivers(&location(&[("Altitude", (-3.0).into()), ("Speed", 0.0.into()), ("Heading", f64::NAN.into())])).unwrap();
        assert_eq!((known.altitude, known.speed, known.bearing), (Some(-3.0), Some(0.0), None));
        let bad: [(&str, Value); 6] = [
            ("Description", "WiFi".into()),
            ("Description", 1u32.into()),
            ("Latitude", 91.0.into()),
            ("Latitude", "47".into()),
            ("Longitude", f64::INFINITY.into()),
            ("Accuracy", (-1.0).into()),
        ];
        for b in bad {
            assert!(receivers(&location(&[b.clone()])).is_err(), "{b:?}");
        }
        let time = receivers(&location(&[("Timestamp", (u64::MAX, 1u64).into())])).unwrap().time_ms;
        assert!(time > 1_700_000_000_000);
    }
}
