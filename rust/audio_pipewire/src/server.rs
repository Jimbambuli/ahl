//! The HAL's streams at PipeWire. One thread has all of this state; the real-time thread has a Cycle per stream, which shares the ring alone.
#![forbid(unsafe_code)]

use crate::objects::{Came, Objects};
use audio::{App, Connection, Device, Format, Open, Ring, Server, State};
use base::{wait, About, Result};
use pw::pod::{audio_format, Sample};
use pw::realtime::Realtime;
use pw::{Client, Core, Direction, Event, Key, StreamCycle, StreamSpec, Time};
use rustix::io::Errno;
use std::collections::{BTreeMap, HashMap};
use std::os::fd::{AsFd, BorrowedFd};
use std::rc::{Rc, Weak};
use std::sync::Arc;
use std::time::{Duration, Instant};

const APP_ID: &str = "io.github.Jimbambuli.AHL";
/// Capture streams that ended are connected anew, at most so often.
const RETRY: Duration = Duration::from_secs(1);

/// A stream's part in a cycle of the graph.
struct Cycle {
    ring: Arc<Ring>,
    rate: i64,
}

impl StreamCycle for Cycle {
    /// The ring into the graph, silence where the HAL wrote nothing (an underrun).
    fn fill(&mut self, to: &mut [u8], wanted: u64) -> usize {
        let stride = self.ring.stride() as usize;
        let mut n = to.len() - to.len() % stride;
        if wanted > 0 {
            n = usize::try_from(wanted).unwrap_or(usize::MAX).saturating_mul(stride).min(n);
        }
        let there = self.ring.take(&mut to[..n]);
        to[there..n].fill(0);
        n
    }

    fn stride(&self) -> i32 {
        self.ring.stride() as i32
    }

    fn take(&mut self, from: &[u8], _: i32, _: i32) {
        self.ring.put_data(from);
    }

    fn done(&mut self, time: Option<Time>) {
        if let Some(t) = time {
            let delay = i128::from(t.delay) * i128::from(self.rate) * i128::from(t.rate.0) / i128::from(t.rate.1);
            let queued = t.queued / u64::from(self.ring.stride()) + t.buffered;
            self.ring.cycle(t.now, delay as i64, queued as i64);
        }
        self.ring.wake();
    }
}

/// An app's own client of the sound server: the desktop's mixer and Plasma's task manager know a stream by its client's name, the desktop entry's (a
/// portal's app id and the pid do not tell the world's apps apart). Made with the app's first stream, it ends with its last.
struct AppClient {
    core: Core,
    key: Key,
}

struct Stream {
    key: Key,
    /// (it goes before its client)
    stream: pw::Stream,
    _client: Option<Rc<AppClient>>,
    ring: Arc<Ring>,
    open: Open,
    state: pw::State,
}

struct Connected {
    core: Core,
    key: Key,
    /// the round trip after which the settings and the devices are known
    listed: i32,
    state: Connection,
    objects: Objects,
}

pub struct PipeWire {
    // (in the order they have to go)
    streams: BTreeMap<u32, Stream>,
    apps: HashMap<App, Weak<AppClient>>,
    connected: Option<Connected>,
    client: Option<Client>,
    failed: Errno,
    keys: Key,
    retry: Option<Instant>,
    realtime: Realtime,
    /// the devices as last told; none yet: the first list is told, an empty one too
    told: Option<Vec<Device>>,
    changed: bool,
}

impl PipeWire {
    pub fn new() -> PipeWire {
        // (the context loads the client modules once, which may take its time)
        let client = match base::env("PIPEWIRE_REMOTE") {
            None => None,
            Some(_) => Client::new(&[]).inspect_err(|e| eprintln!("ahl_audio_pipewire: {e}")).ok(),
        };
        PipeWire {
            streams: BTreeMap::new(),
            apps: HashMap::new(),
            connected: None,
            client,
            failed: Errno::CONNREFUSED,
            keys: 0,
            retry: None,
            realtime: Realtime::new("ahl_audio_pipewire"),
            told: None,
            changed: false,
        }
    }

    fn key(&mut self) -> Key {
        self.keys += 1;
        self.keys
    }

    fn has_source(&self) -> bool {
        self.connected.as_ref().is_some_and(|c| c.objects.has_source())
    }

    fn is_lost(&self) -> bool {
        !self.connected.as_ref().is_some_and(|c| !matches!(c.state, Connection::Failed(_)))
    }

    /// What the HAL's worker does with the streams now. A capture stream that the graph does not run, unlinked or ended by the session manager with
    /// the sound server still there, records silence.
    fn tell_states(&self) {
        let (lost, source) = (self.is_lost(), self.has_source());
        for s in self.streams.values() {
            let ended = s.state == pw::State::Ended;
            let quiet = s.open.input && !lost && (ended || (s.state != pw::State::Streaming && !source));
            s.ring.tell(if quiet {
                State::Quiet
            } else if ended {
                State::Broken
            } else {
                State::Ok
            });
        }
    }

    fn retry_soon(&mut self) {
        self.retry.get_or_insert(Instant::now() + RETRY);
    }

    /// Capture streams that ended (no target) are connected anew while there is a source.
    fn retry(&mut self) {
        if self.retry.is_none_or(|r| r > Instant::now()) {
            return;
        }
        self.retry = None;
        if self.is_lost() || !self.has_source() {
            return; // (a source that comes asks again)
        }
        let ended: Vec<u32> = self.streams.iter().filter(|(_, s)| s.open.input && s.state == pw::State::Ended).map(|(n, _)| *n).collect();
        for n in ended {
            let Some(old) = self.streams.remove(&n) else { continue };
            let (open, ring) = (old.open.clone(), old.ring.clone());
            match self.client_of(&open).and_then(|client| self.begin(&open, &ring, client)) {
                Ok(s) => self.streams.insert(n, s),
                Err(_) => self.streams.insert(n, old),
            };
            self.retry_soon();
        }
        self.tell_states();
    }

    /// The client of its own a stream is for: an app's whose names the HAL knows.
    fn client_of(&mut self, open: &Open) -> std::result::Result<Option<Rc<AppClient>>, Errno> {
        open.app.as_ref().filter(|a| a.entry.is_some()).map(|a| self.app_client(a)).transpose()
    }

    /// The app's client; a new one if there is none or its connection was lost.
    fn app_client(&mut self, app: &App) -> std::result::Result<Rc<AppClient>, Errno> {
        if let Some(c) = self.apps.get(app).and_then(Weak::upgrade) {
            return Ok(c);
        }
        self.apps.retain(|_, c| c.strong_count() > 0);
        let key = self.key();
        let client = self.client.as_ref().ok_or(Errno::CONNREFUSED)?;
        let mut props = vec![("android.uid", &*app.uid), ("android.package", &app.package)];
        if let Some(e) = &app.entry {
            // (icon_name: PulseAudio's key, which the mixers read)
            props.extend([("application.name", &*e.name), ("application.id", &e.id), ("application.icon-name", &e.icon), ("application.icon_name", &e.icon)]);
        }
        let core = client.connect(key, &props).map_err(errno)?;
        let c = Rc::new(AppClient { core, key });
        self.apps.insert(app.clone(), Rc::downgrade(&c));
        Ok(c)
    }

    /// A stream at the server. An app's has its own node and client, named as the app where the HAL knows its names, else after the package.
    fn begin(&mut self, open: &Open, ring: &Arc<Ring>, client: Option<Rc<AppClient>>) -> std::result::Result<Stream, Errno> {
        let key = self.key();
        let c = self.connected.as_ref().ok_or(Errno::NOTCONN)?;
        let name = if open.input { "Android input" } else { "Android output" };
        let latency = format!("{}/{}", open.frames, open.rate);
        let app = open.app.as_ref();
        let node = match app {
            Some(a) => format!("android.app.{}", a.uid),
            None => if open.input { "android.input" } else { "android.output" }.into(),
        };
        let mut props = vec![
            ("media.type", "Audio"),
            ("media.category", if open.input { "Capture" } else { "Playback" }),
            // the system's app bus: notification sounds, whose volume the desktop has apart and KDE mutes in Do Not Disturb
            ("media.role", if app.is_some_and(App::is_system) { "Notification" } else { "Music" }),
            ("application.name", app.map_or("Android", App::title)),
            ("node.name", &node),
            ("media.name", name),
            ("node.latency", &latency),
        ];
        // the app's desktop entry (ahl.DesktopEntries), under PipeWire's key and PulseAudio's, which the mixers read by pipewire-pulse
        let by_package = app.map(|a| format!("{APP_ID}.{}", a.package)).unwrap_or_default();
        if let Some(a) = app {
            let (id, icon) = a.entry.as_ref().map_or((&*by_package, &*by_package), |e| (&*e.id, &*e.icon));
            props.extend([("android.uid", &*a.uid), ("application.id", id), ("application.icon-name", icon), ("application.icon_name", icon)]);
        }
        // a device Android routes the stream to: its node, as the desktop's mixer moves a stream there (the session manager keeps the target while the node is there)
        let target = c.objects.target(&open.device, open.input);
        props.extend(target.as_ref().map(|t| ("target.object", &**t)));
        let sample = match open.format {
            Format::S16 => Sample::S16,
            Format::S24Packed => Sample::S24,
            Format::S32 => Sample::S32,
            Format::F32 => Sample::F32,
        };
        let spec = StreamSpec {
            name,
            props: &props,
            direction: if open.input { Direction::Input } else { Direction::Output },
            formats: &[audio_format(sample, open.rate, open.channels)],
            real_time: true,
        };
        let core = client.as_ref().map_or(&c.core, |a| &a.core);
        let stream = core.stream(key, spec, Box::new(Cycle { ring: ring.clone(), rate: open.rate.into() })).map_err(errno)?;
        Ok(Stream { key, stream, _client: client, ring: ring.clone(), open: open.clone(), state: pw::State::Waiting })
    }

    fn event(&mut self, e: Event) {
        let main = self.connected.as_ref().map(|c| c.key);
        match e {
            Event::Stream { stream, state, error } => {
                let Some(s) = self.streams.values_mut().find(|s| s.key == stream) else { return };
                s.state = state;
                let input = s.open.input;
                if let Some(e) = error {
                    eprintln!("ahl_audio_pipewire: a stream: {e}");
                }
                match state {
                    pw::State::Ended if input => self.retry_soon(),
                    pw::State::Streaming => self.realtime.starts(),
                    _ => {}
                }
                self.tell_states();
            }
            Event::Lost { core } if Some(core) != main => {
                // (its streams end by themselves; the app's next one gets another)
                self.apps.retain(|_, c| c.upgrade().is_some_and(|c| c.key != core));
            }
            _ => self.of_the_server(e),
        }
    }

    /// The process's own connection.
    fn of_the_server(&mut self, e: Event) {
        let Some(c) = &mut self.connected else { return };
        match e {
            Event::Global { core, id, kind, props } if core == c.key => match c.objects.came(&c.core, core, id, kind, &props) {
                Came::Settings => c.listed = c.core.sync(),
                Came::Source => {
                    self.retry_soon();
                    self.tell_states();
                }
                Came::Nothing => {}
            },
            Event::Removed { core, id } if core == c.key => {
                c.objects.went(id);
                self.changed = true;
                self.tell_states();
            }
            Event::Props { object, props } => {
                c.objects.props(c.key, object, &props);
                self.changed = true;
            }
            Event::Setting { object, subject, key, value } => c.objects.setting(object, c.key, subject, key.as_deref(), value.as_deref()),
            Event::Done { core, seq } if core == c.key && seq == c.listed && c.state == Connection::Waiting => {
                c.state = Connection::Ready;
                self.changed = true;
            }
            Event::Lost { core } if core == c.key => {
                c.state = Connection::Failed(Errno::PIPE);
                self.tell_states();
            }
            _ => {}
        }
    }
}

fn errno(e: std::io::Error) -> Errno {
    e.raw_os_error().filter(|e| *e != 0).map_or(Errno::NOTCONN, Errno::from_raw_os_error)
}

impl Server for PipeWire {
    fn turn(&mut self, hal: BorrowedFd, end: Option<Instant>) -> Result<bool> {
        let mut fds = vec![hal];
        fds.extend(self.client.as_ref().map(|c| c.as_fd()));
        fds.extend(self.realtime.fd());
        let end = [end, self.retry, self.realtime.end()].into_iter().flatten().min();
        let ready = wait::any(&fds, end).about("waiting")?[0].input;
        let Some(client) = &self.client else { return Ok(ready) };
        client.turn().about("PipeWire")?;
        for e in client.events() {
            self.event(e);
        }
        self.retry();
        let thread = self.streams.values().filter(|s| s.state == pw::State::Streaming).find_map(|s| s.stream.thread());
        self.realtime.turn(thread);
        Ok(ready)
    }

    fn connect(&mut self) {
        if self.client.is_none() || !self.is_lost() {
            return;
        }
        if self.connected.take().is_some() {
            self.changed = true; // its devices are gone with the sound server
        }
        let key = self.key();
        match self.client.as_ref().map(|c| c.connect(key, &[])) {
            Some(Ok(core)) => {
                core.list();
                let listed = core.sync();
                self.connected = Some(Connected { core, key, listed, state: Connection::Waiting, objects: Objects::default() });
            }
            Some(Err(e)) => self.failed = errno(e),
            None => {}
        }
    }

    fn connection(&self) -> Connection {
        self.connected.as_ref().map_or(Connection::Failed(self.failed), |c| c.state)
    }

    fn clock(&self) -> (u32, u32) {
        self.connected.as_ref().map_or((0, 0), |c| c.objects.clock())
    }

    fn devices(&mut self) -> Option<Vec<Device>> {
        if !std::mem::take(&mut self.changed) {
            return None;
        }
        let now = match &self.connected {
            Some(c) if c.state == Connection::Waiting => {
                // (the ones of the connection before are gone; the new list is told once it is complete)
                if self.told.as_ref().is_none_or(Vec::is_empty) {
                    return None;
                }
                vec![]
            }
            Some(c) => c.objects.devices(),
            None => vec![],
        };
        (self.told.as_ref() != Some(&now)).then(|| self.told.insert(now).clone())
    }

    fn open(&mut self, stream: u32, open: &Open, ring: Arc<Ring>) -> std::result::Result<(), Errno> {
        let client = self.client_of(open)?;
        let s = self.begin(open, &ring, client)?;
        self.streams.insert(stream, s);
        self.tell_states();
        Ok(())
    }

    fn close(&mut self, stream: u32) {
        self.streams.remove(&stream);
    }

    fn set_active(&mut self, stream: u32, active: bool) -> std::result::Result<(), Errno> {
        self.streams.get(&stream).ok_or(Errno::INVAL)?.stream.set_active(active).map_err(errno)
    }

    fn flush(&mut self, stream: u32) {
        if let Some(s) = self.streams.get(&stream) {
            s.stream.flush();
        }
    }
}
