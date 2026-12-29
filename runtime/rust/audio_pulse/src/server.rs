//! The HAL's streams at PulseAudio. One thread has all of it: it moves a stream's ring to the server when that asks for more, or from it when it has
//! something, and wakes the HAL.
#![forbid(unsafe_code)]

use crate::nodes::node;
use crate::pulse::{self, Buffers, Context, Event, Info, Key, Loop, Piece, Spec, Wanted};
use audio::{App, Connection, Device, Format, Node, Open, Ring, Server, State};
use base::Result;
use rustix::io::Errno;
use rustix::time::{clock_gettime, ClockId};
use std::collections::{BTreeMap, HashMap};
use std::os::fd::BorrowedFd;
use std::rc::{Rc, Weak};
use std::sync::Arc;
use std::time::{Duration, Instant};

const APP_ID: &str = "io.github.Jimbambuli.AHL";
/// Capture streams that ended are connected anew, at most so often.
const RETRY: Duration = Duration::from_secs(1);

/// An app's own client of the sound server, named as the app: the mixers know a stream by its client's name. Made with the app's first stream, it ends
/// with its last.
struct AppClient {
    context: Context,
    key: Key,
}

/// What a stream is at the server.
enum At {
    /// its app's client is not connected yet
    Client,
    Stream(pulse::Stream),
    /// capture: the server has no source
    NoSource,
    /// the server ended it or refused it
    Ended,
}

struct Stream {
    key: Key,
    at: At, // (it goes before its client)
    client: Option<Rc<AppClient>>,
    ring: Arc<Ring>,
    open: Open,
    active: bool,
    /// the ring is looked into once more before the server asks again
    again: Option<Instant>,
}

/// The sinks and the sources, without the sinks' monitors.
#[derive(Default)]
struct Listing {
    nodes: Vec<(Node, u32)>, // and its rate
}

struct Connected {
    context: Context,
    key: Key,
    state: Connection,
    /// the default sink's name, the server's rate
    sink: String,
    rate: u32,
    there: Listing,
    /// under way: one that is complete replaces `there`
    fresh: Option<Listing>,
    /// something changed meanwhile
    again: bool,
}

pub struct PulseAudio {
    // (in the order they have to go)
    streams: BTreeMap<u32, Stream>,
    apps: HashMap<App, Weak<AppClient>>,
    connected: Option<Connected>,
    main: Option<Loop>,
    keys: Key,
    retry: Option<Instant>,
    told: Option<Vec<Device>>,
    changed: bool,
}

fn spec(o: &Open) -> Option<Spec> {
    let format = match o.format {
        Format::S16 => pulse::S16,
        Format::S24Packed => pulse::S24,
        Format::S32 => pulse::S32,
        Format::F32 => pulse::F32,
    };
    Some(Spec { format, rate: o.rate, channels: u8::try_from(o.channels).ok().filter(|c| *c <= 32)? })
}

/// The properties of an app's client and of its streams.
fn app_props(app: &App, id: &str) -> Vec<(&'static str, String)> {
    let (id, icon) = app.entry.as_ref().map_or((id, id), |e| (&e.id, &e.icon));
    let p = [
        ("application.name", app.title()),
        ("application.id", id),
        ("application.icon_name", icon),
        ("android.uid", &app.uid),
        ("android.package", &app.package),
    ];
    p.map(|(k, v)| (k, v.to_owned())).into()
}

fn borrowed<'a>(p: &'a [(&'static str, String)]) -> Vec<(&'a str, &'a str)> {
    p.iter().map(|(k, v)| (*k, &**v)).collect()
}

/// What the server's buffer needs so that it lasts until the server asks again: one block of its device and one request.
fn least_queued(sink_latency_us: u64, rate: u32, stride: u32, b: &Buffers) -> u32 {
    let device = sink_latency_us.saturating_mul(rate.into()) / 1_000_000 * u64::from(stride);
    match u32::try_from(device + u64::from(b.request)) {
        Ok(n) if device > 0 && n <= b.target => n,
        _ => b.target,
    }
}

impl Stream {
    fn ready(&self) -> Option<&pulse::Stream> {
        match &self.at {
            At::Stream(s) if s.is_ready() => Some(s),
            _ => None,
        }
    }

    fn publish(&self, s: &pulse::Stream) {
        if let Some(us) = s.latency() {
            let now = clock_gettime(ClockId::Monotonic);
            let delay = us.saturating_mul(self.open.rate.into()) / 1_000_000;
            self.ring.cycle(now.tv_sec * 1_000_000_000 + now.tv_nsec, delay as i64, 0);
        }
    }

    /// The ring to the server, as much as it asks for. Its request may be larger than the ring: the HAL writes on once it is woken, so the ring is
    /// looked into again shortly. Silence only where the server's buffer would run empty (an underrun): then it would not ask again.
    fn feed(&mut self) {
        self.again = None;
        let Some(s) = self.ready().filter(|_| self.active) else { return };
        let (Some(b), Some(mut room)) = (s.buffers(), s.room()) else { return };
        let stride = self.ring.stride() as usize;
        let mut taken = 0;
        while room >= stride {
            match s.write(room, |to| self.ring.take(to)) {
                0 => break,
                n => (room, taken) = (room - n.min(room), taken + n),
            }
        }
        let queued = (b.target as usize).saturating_sub(room);
        let mut missing = (least_queued(s.sink_latency(), self.open.rate, self.ring.stride(), &b) as usize).saturating_sub(queued);
        while missing >= stride {
            match s.write(missing, |to| to.len() - to.len() % stride) {
                0 => break,
                n => (room, missing) = (room.saturating_sub(n), missing - n.min(missing)),
            }
        }
        self.publish(s);
        self.ring.wake();
        if taken > 0 && room >= b.request as usize {
            let quarter = u64::from(self.open.frames) * 1_000_000 / u64::from(self.open.rate) / 4;
            self.again = Some(Instant::now() + Duration::from_micros(quarter + 1000));
        }
    }

    fn drain(&self) {
        let Some(s) = self.ready() else { return };
        s.read(|p| {
            match p {
                Piece::Data(d) => self.ring.put_data(d),
                Piece::Hole(n) => self.ring.put_silence(n),
            };
        });
        self.publish(s);
        self.ring.wake();
    }

    fn data(&mut self) {
        if self.open.input {
            self.drain();
        } else {
            self.feed();
        }
    }
}

impl PulseAudio {
    pub fn new() -> PulseAudio {
        let main = base::env("PULSE_SERVER").and_then(|_| Loop::new().inspect_err(|e| eprintln!("ahl_audio_pulse: {e}")).ok());
        PulseAudio { streams: BTreeMap::new(), apps: HashMap::new(), connected: None, main, keys: 0, retry: None, told: None, changed: false }
    }

    fn key(&mut self) -> Key {
        self.keys += 1;
        self.keys
    }

    fn is_lost(&self) -> bool {
        !self.connected.as_ref().is_some_and(|c| !matches!(c.state, Connection::Failed(_)))
    }

    fn has_source(&self) -> bool {
        self.connected.as_ref().is_some_and(|c| c.there.nodes.iter().any(|n| n.0.input))
    }

    fn retry_soon(&mut self) {
        self.retry.get_or_insert(Instant::now() + RETRY);
    }

    /// What the HAL's worker does with the streams now. A capture stream the server has nothing for records silence.
    fn tell_states(&self) {
        let lost = self.is_lost();
        for s in self.streams.values() {
            s.ring.tell(match s.at {
                At::Client | At::Stream(_) => State::Ok,
                At::NoSource | At::Ended if s.open.input && !lost => State::Quiet,
                At::NoSource | At::Ended => State::Broken,
            });
        }
    }

    /// A stream at the server for the HAL's N, if its client is there.
    fn begin(&mut self, n: u32) {
        let key = self.key();
        let source = self.has_source();
        let (Some(c), Some(s)) = (&self.connected, self.streams.get_mut(&n)) else { return };
        s.key = key;
        if s.open.input && !source {
            // (the server would give it the monitor of a sink, what the desktop plays)
            s.at = At::NoSource;
            return;
        }
        let Some(spec) = spec(&s.open) else { return };
        let app = s.open.app.as_ref();
        let id = app.map(|a| format!("{APP_ID}.{}", a.package)).unwrap_or_default();
        let mut props = app.map_or_else(|| vec![("application.name", "Android".into())], |a| app_props(a, &id));
        // the system's app bus: notification sounds, whose volume the desktop has apart. An app's stream has no role: the server would keep one volume
        // and one device for all apps with it, not each app's own
        if app.is_some_and(App::is_system) {
            props.push(("media.role", "event".into()));
        }
        let (buffer, half) = (s.open.frames * s.ring.stride(), s.open.frames.div_ceil(2) * s.ring.stride());
        // (the server gives its device (target - 2 requests) / 2 of latency: one HAL buffer)
        let buffers = Buffers { max: u32::MAX, target: 2 * half + 2 * buffer, before: half, request: half, fragment: buffer };
        let on = |n: &&(Node, u32)| !s.open.device.is_empty() && n.0.input == s.open.input && n.0.is(&s.open.device);
        let target = c.there.nodes.iter().find(on).map(|n| &*n.0.name);
        let name = if s.open.input { "Android input" } else { "Android output" };
        let wanted = Wanted { name, props: &borrowed(&props), input: s.open.input, spec, buffers, target };
        let context = s.client.as_ref().map_or(&c.context, |a| &a.context);
        s.at = match context.stream(key, &wanted) {
            Ok(stream) => At::Stream(stream),
            Err(e) => {
                eprintln!("ahl_audio_pulse: a stream: {e}");
                At::Ended
            }
        };
    }

    /// Capture streams without one at the server get one while there is a source.
    fn retry(&mut self) {
        if self.retry.is_none_or(|r| r > Instant::now()) {
            return;
        }
        self.retry = None;
        if self.is_lost() || !self.has_source() {
            return; // (a source that comes asks again)
        }
        for n in self.waiting_for_a_source() {
            self.renew_client(n);
            if self.streams.get(&n).is_some_and(|s| matches!(s.at, At::Ended)) {
                self.retry_soon();
            }
        }
        self.tell_states();
    }

    /// begin, for an app's stream once its client is there: another one if the last has ended.
    fn renew_client(&mut self, n: u32) {
        let app = self.streams.get(&n).filter(|s| s.client.is_some()).and_then(|s| s.open.app.clone());
        let client = app.map(|a| self.app_client(&a));
        let Some(s) = self.streams.get_mut(&n) else { return };
        match client {
            Some(Err(_)) => return,
            Some(Ok(c)) => {
                let ready = c.context.is_ready();
                s.at = if ready { At::Ended } else { At::Client }; // (a stream goes before its client)
                s.client = Some(c);
                if !ready {
                    return;
                }
            }
            None => {}
        }
        self.begin(n);
    }

    fn waiting_for_a_source(&self) -> Vec<u32> {
        self.streams.iter().filter(|(_, s)| s.open.input && matches!(s.at, At::NoSource | At::Ended)).map(|(n, _)| *n).collect()
    }

    fn listed(&mut self) {
        let Some(c) = &mut self.connected else { return };
        c.there = c.fresh.take().unwrap_or_default();
        if c.state == Connection::Waiting {
            c.state = Connection::Ready;
        }
        if std::mem::take(&mut c.again) {
            c.list();
        }
        self.changed = true;
        if !self.has_source() {
            for s in self.streams.values_mut().filter(|s| s.open.input && !matches!(s.at, At::Client)) {
                s.at = At::NoSource;
            }
        } else if !self.waiting_for_a_source().is_empty() {
            self.retry_soon();
        }
        self.tell_states();
    }

    /// The app's client; a new one if there is none or its connection has ended.
    fn app_client(&mut self, app: &App) -> std::result::Result<Rc<AppClient>, Errno> {
        if let Some(c) = self.apps.get(app).and_then(Weak::upgrade) {
            return Ok(c);
        }
        self.apps.retain(|_, c| c.strong_count() > 0);
        let key = self.key();
        let id = format!("{APP_ID}.{}", app.package);
        let main = self.main.as_ref().ok_or(Errno::CONNREFUSED)?;
        let context = main.connect(key, &borrowed(&app_props(app, &id))).map_err(|_| Errno::NOTCONN)?;
        let c = Rc::new(AppClient { context, key });
        self.apps.insert(app.clone(), Rc::downgrade(&c));
        Ok(c)
    }

    fn event(&mut self, e: Event) {
        match e {
            Event::Stream(key, state) => self.stream_event(key, state),
            Event::Data(key) => {
                if let Some(s) = self.streams.values_mut().find(|s| s.key == key) {
                    s.data();
                }
            }
            Event::Context(key, state) if self.connected.as_ref().is_none_or(|c| c.key != key) => self.app_event(key, state),
            _ => self.of_the_server(e),
        }
    }

    fn stream_event(&mut self, key: Key, state: pulse::State) {
        let Some(s) = self.streams.values_mut().find(|s| s.key == key) else { return };
        match (state, &s.at) {
            (pulse::State::Ready, At::Stream(p)) => {
                if !s.active {
                    p.cork(true); // paused before it was there
                }
            }
            (pulse::State::Ended, At::Stream(p)) => {
                eprintln!("ahl_audio_pulse: a stream ended: {}", p.error());
                s.at = At::Ended;
                s.again = None;
                if s.open.input {
                    self.retry_soon();
                }
            }
            _ => return,
        }
        self.tell_states();
    }

    fn app_event(&mut self, key: Key, state: pulse::State) {
        let of_it = |s: &&mut Stream| s.client.as_ref().is_some_and(|c| c.key == key);
        match state {
            pulse::State::Waiting => {}
            pulse::State::Ready => {
                let its: Vec<u32> = self
                    .streams
                    .iter()
                    .filter(|(_, s)| matches!(s.at, At::Client) && s.client.as_ref().is_some_and(|c| c.key == key))
                    .map(|(n, _)| *n)
                    .collect();
                its.into_iter().for_each(|n| self.begin(n));
            }
            pulse::State::Ended => {
                self.apps.retain(|_, c| c.upgrade().is_some_and(|c| c.key != key));
                self.streams.values_mut().filter(of_it).for_each(|s| s.at = At::Ended);
            }
        }
        self.tell_states();
    }

    /// The process's own connection.
    fn of_the_server(&mut self, e: Event) {
        let Some(c) = &mut self.connected else { return };
        let add = |c: &mut Connected, i: &Info, input| {
            if let Some(f) = &mut c.fresh {
                f.nodes.push((node(i, input), i.rate));
            }
        };
        match e {
            Event::Context(_, pulse::State::Ready) => {
                c.context.subscribe();
                c.list();
            }
            Event::Context(_, pulse::State::Ended) => {
                c.state = Connection::Failed(Errno::PIPE);
                self.tell_states();
            }
            Event::Changed(key) if key == c.key => c.list(),
            Event::Server(key, known) if key == c.key => {
                if let Some((_, sink, rate)) = known {
                    (c.sink, c.rate) = (sink, rate);
                }
                c.context.sinks();
            }
            Event::Sink(key, Some(i)) if key == c.key => add(c, &i, false),
            Event::Sink(key, None) if key == c.key => {
                c.context.sources();
            }
            Event::Source(key, Some(i)) if key == c.key && !i.monitor => add(c, &i, true),
            Event::Source(key, None) if key == c.key => self.listed(),
            _ => {}
        }
    }
}

impl Connected {
    /// The server's sinks and sources: at the connection and when one comes, goes or becomes the default.
    fn list(&mut self) {
        self.again = self.fresh.is_some();
        if !self.again && self.context.server() {
            self.fresh = Some(Listing::default());
        }
    }
}

impl Server for PulseAudio {
    fn turn(&mut self, hal: BorrowedFd, end: Option<Instant>) -> Result<bool> {
        let Some(main) = &self.main else { return Ok(base::wait::any(&[hal], end).map_err(|e| base::Failed::new(e.to_string()))?[0].input) };
        let again = self.streams.values().filter_map(|s| s.again).min();
        let end = [end, self.retry, again].into_iter().flatten().min();
        let ready = main.turn(hal, end.map(|e| e.saturating_duration_since(Instant::now())));
        for e in main.events() {
            self.event(e);
        }
        let now = Instant::now();
        self.streams.values_mut().filter(|s| s.again.is_some_and(|a| a <= now)).for_each(Stream::feed);
        self.retry();
        Ok(ready)
    }

    fn connect(&mut self) {
        if self.main.is_none() || !self.is_lost() {
            return;
        }
        if self.connected.take().is_some() {
            self.changed = true; // its devices are gone with the sound server
        }
        let key = self.key();
        let props = [("application.name", "Android"), ("application.id", APP_ID), ("application.icon_name", APP_ID)];
        self.connected = self.main.as_ref().and_then(|m| m.connect(key, &props).ok()).map(|context| Connected {
            context,
            key,
            state: Connection::Waiting,
            sink: String::new(),
            rate: 0,
            there: Listing::default(),
            fresh: None,
            again: false,
        });
    }

    fn connection(&self) -> Connection {
        self.connected.as_ref().map_or(Connection::Failed(Errno::CONNREFUSED), |c| c.state)
    }

    /// PulseAudio has no graph with one cycle: the default sink's rate, and 20 ms, the time it asks a client for when nothing else is said.
    fn clock(&self) -> (u32, u32) {
        let Some(c) = &self.connected else { return (0, 0) };
        let rate = c.there.nodes.iter().find(|(n, _)| !n.input && n.name == c.sink).map_or(c.rate, |n| n.1);
        (rate, rate / 50)
    }

    fn devices(&mut self) -> Option<Vec<Device>> {
        if !std::mem::take(&mut self.changed) {
            return None;
        }
        let now: Vec<Device> = match &self.connected {
            Some(c) => c.there.nodes.iter().filter_map(|n| n.0.device()).collect(),
            None => vec![],
        };
        (self.told.as_ref() != Some(&now)).then(|| self.told.insert(now).clone())
    }

    fn open(&mut self, stream: u32, open: &Open, ring: Arc<Ring>) -> std::result::Result<(), Errno> {
        spec(open).ok_or(Errno::INVAL)?;
        let client = match &open.app {
            Some(a) if a.entry.is_some() => Some(self.app_client(a)?),
            _ => None,
        };
        let there = client.as_ref().is_none_or(|c| c.context.is_ready());
        self.streams.insert(stream, Stream { key: 0, at: At::Client, client, ring, open: open.clone(), active: true, again: None });
        if there {
            self.begin(stream);
            if !open.input && matches!(self.streams[&stream].at, At::Ended) {
                self.streams.remove(&stream);
                return Err(Errno::NOTCONN);
            }
        }
        if !self.waiting_for_a_source().is_empty() && self.has_source() {
            self.retry_soon();
        }
        self.tell_states();
        Ok(())
    }

    fn close(&mut self, stream: u32) {
        self.streams.remove(&stream);
    }

    fn set_active(&mut self, stream: u32, active: bool) -> std::result::Result<(), Errno> {
        let s = self.streams.get_mut(&stream).ok_or(Errno::INVAL)?;
        s.active = active;
        let Some(p) = s.ready() else { return Ok(()) }; // (its Ready event has it then)
        if !p.cork(!active) {
            return Err(Errno::IO);
        }
        if !s.open.input {
            s.feed();
        }
        Ok(())
    }

    fn flush(&mut self, stream: u32) {
        if let Some(p) = self.streams.get(&stream).and_then(Stream::ready) {
            p.flush();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_has_to_be_queued() {
        let b = Buffers { max: 0, target: 11520, before: 0, request: 1920, fragment: 0 };
        assert_eq!(least_queued(0, 48000, 4, &b), 11520); // not known: all
        assert_eq!(least_queued(20_000, 48000, 4, &b), 3840 + 1920);
        assert_eq!(least_queued(2_000_000, 48000, 4, &b), 11520);
        assert_eq!(least_queued(u64::MAX, 48000, 4, &b), 11520);
    }
}
