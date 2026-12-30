//! ahl_camera: the camera helper of AHL's camera HAL, AOSP's external camera HAL in a bionic sandbox without PipeWire: it gets the desktop's cameras
//! from here over a socket (ahl_camera.h). In a sandbox of its own (ahl sandbox helper camera), whose one way out are connections to PipeWire that are
//! made outside.
//!
//!   ahl_camera         prints "camera" if the desktop has one, then its sizes with 30 frames per second ("size WxH")
//!   ahl_camera serve   serves the HAL at the other end of its standard input, until that is closed
//!
//! A camera is a node of PipeWire's (media.class Video/Source, media.role Camera, as xdg-desktop-portal defines one); its modes are the sizes and rates
//! of its formats, Motion-JPEG and the raw ones of picture.rs. A stream takes Motion-JPEG frames as they are where the mode has them, else raw ones,
//! encoded here: the HAL reads Motion-JPEG. When the desktop's PipeWire ends its cameras go, and a new connection is tried every second.
//!
//! One thread owns all: the HAL's socket and PipeWire's loop are descriptors it waits for, and the frames are taken and encoded in that loop.

mod cameras;
mod mode;
mod picture;
mod protocol;
mod stream;
mod text;
mod turbo;

use base::{helper, message, wait, About, Failed, Result};
use cameras::Cameras;
use protocol::{Request, Tell, SIZE};
use pw::{pod, Client, Connector, Core, Event, Key, Kind, Object, Props};
use rustix::io::Errno;
use std::io::ErrorKind;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::time::{Duration, Instant};
use stream::{State, Stream};

/// PipeWire is not there: the next try.
const AGAIN: Duration = Duration::from_secs(1);
/// How long the cameras may take to say what they have.
const ASKED: Duration = Duration::from_secs(10);

pub fn main() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => ask(),
        ["serve"] => helper::socket().and_then(|hal| Helper::new(Some(hal)).serve()),
        _ => Err(Failed { status: 2, text: "usage: ahl_camera [serve]".into() }),
    };
    base::ended("ahl_camera", result)
}

/// Without PipeWire or a camera it prints nothing; that is no failure.
fn ask() -> Result<()> {
    let end = Instant::now() + ASKED;
    let mut h = Helper::new(None);
    while (h.cameras.asking() || !h.known) && Instant::now() < end {
        h.turn(Some(end))?;
    }
    if let Some(c) = h.cameras.first() {
        println!("camera");
        const ENOUGH: u32 = 29; // (30000/1001 of some cameras)
        c.modes.iter().filter(|m| m.rate.num / m.rate.den >= ENOUGH).for_each(|m| println!("size {}x{}", m.size.0, m.size.1));
    }
    Ok(())
}

/// The desktop's PipeWire.
enum Desktop {
    /// none was named, or its library is not there
    None,
    /// it is not there, or not any more
    Away {
        again: Instant,
    },
    There(Connection),
}

/// What it has of PipeWire's objects ends before the core.
struct Connection {
    nodes: Vec<Node>,
    /// "default": which camera is the desktop's
    metadata: Option<(u32, Key, Object)>,
    /// the first sync: after it the cameras are known
    first: i32,
    key: Key,
    core: Core,
}

struct Node {
    slot: usize,
    key: Key,
    _node: Object,
}

struct Helper {
    hal: Option<OwnedFd>,
    streams: Vec<(usize, Stream)>,
    desktop: Desktop,
    cameras: Cameras,
    /// the desktop's cameras are known, or there is no PipeWire to ask
    known: bool,
    keys: Key,
    client: Option<(Client, Connector)>,
}

impl Helper {
    fn new(hal: Option<OwnedFd>) -> Helper {
        let client = Connector::of_environment().ok_or_else(|| "no PipeWire named: no cameras".to_string());
        let client = client.and_then(|c| Ok((Client::new(&[])?, c))).map_err(|e| eprintln!("ahl_camera: {e}")).ok();
        let desktop = if client.is_some() { Desktop::Away { again: Instant::now() } } else { Desktop::None };
        let known = client.is_none();
        let mut h = Helper { hal, streams: vec![], desktop, cameras: Cameras::default(), known, keys: 0, client };
        if h.client.is_some() && !h.connect() {
            eprintln!("ahl_camera: no PipeWire there: no cameras until it is");
        }
        h
    }

    fn serve(mut self) -> Result<()> {
        while self.turn(None)? {}
        Ok(())
    }

    fn key(&mut self) -> Key {
        self.keys += 1;
        self.keys
    }

    /// Waits and does what there is to do, until END at the latest. False: the HAL has closed its end.
    fn turn(&mut self, end: Option<Instant>) -> Result<bool> {
        let starts = self.streams.iter().filter_map(|(_, s)| if let State::Starting { until } = s.state { Some(until) } else { None });
        let again = if let Desktop::Away { again } = self.desktop { Some(again) } else { None };
        let end = starts.chain(again).chain(end).min();
        let client = self.client.as_ref().map(|c| c.0.as_fd());
        let fds: Vec<BorrowedFd> = client.into_iter().chain(self.hal.as_ref().map(|h| h.as_fd())).collect();
        let ready = wait::any(&fds, end).about("waiting")?;
        if let Some((client, _)) = &self.client {
            client.turn().about("PipeWire's loop")?;
            for e in client.events() {
                self.event(e);
            }
        }
        let now = Instant::now();
        while let Some(i) = self.streams.iter().position(|(_, s)| matches!(s.state, State::Starting { until } if until <= now)) {
            self.stop(i, Errno::IO);
        }
        if matches!(self.desktop, Desktop::Away { again } if again <= now) && self.connect() {
            eprintln!("ahl_camera: PipeWire connected anew");
        }
        self.news();
        if self.hal.is_some() && ready.last().is_some_and(|r| r.input) {
            return self.request();
        }
        Ok(true)
    }

    fn connect(&mut self) -> bool {
        let key = self.key();
        let Some((client, connector)) = &self.client else { return false };
        match connector.connection().and_then(|c| client.connect_over(key, c, &[("application.name", "AHL")])) {
            Ok(core) => {
                core.list();
                self.desktop = Desktop::There(Connection { nodes: vec![], metadata: None, first: core.sync(), key, core });
                true
            }
            Err(_) => {
                self.known = true;
                self.desktop = Desktop::Away { again: Instant::now() + AGAIN };
                false
            }
        }
    }

    fn tell(&self, tell: &Tell) {
        // (an error: the HAL has ended, which its socket says too)
        let _ = self.hal.as_ref().map(|hal| message::send(hal, &tell.bytes(), &[]));
    }

    /// What has changed among the cameras: streams end before the HAL hears of it.
    fn news(&mut self) {
        let (gone, tells) = self.cameras.news();
        for slot in gone {
            if let Some(i) = self.streams.iter().position(|(s, _)| *s == slot) {
                self.stop(i, Errno::NODEV);
            }
        }
        tells.iter().for_each(|t| self.tell(t));
    }

    /// The default camera's place, if it waited for a stream.
    fn settle(&mut self) {
        self.cameras.settle(|slot| self.streams.iter().any(|(s, _)| *s == slot));
        self.news();
    }

    // ---- PipeWire

    fn event(&mut self, e: Event) {
        let Desktop::There(c) = &mut self.desktop else { return };
        match e {
            Event::Global { core, id, kind: Kind::Node, props } if core == c.key => self.node(id, &props),
            Event::Global { core, id, kind: Kind::Metadata, props }
                if core == c.key && c.metadata.is_none() && props.get("metadata.name") == Some("default") =>
            {
                self.keys += 1;
                c.metadata = c.core.bind(self.keys, id, Kind::Metadata).map(|o| (id, self.keys, o));
                // cameras that are not named yet wait for the default one: its name comes before this
                self.cameras.wait_for(c.core.sync());
            }
            Event::Removed { core, id } if core == c.key => {
                if c.metadata.as_ref().is_some_and(|m| m.0 == id) {
                    c.metadata = None;
                }
                self.cameras.remove(id);
                c.nodes.retain(|n| self.cameras.get(n.slot).is_some());
                self.news();
            }
            Event::Param { object, id: pod::PARAM_ENUM_FORMAT, value } => {
                let slot = c.nodes.iter().find(|n| n.key == object).map(|n| n.slot);
                if let Some(camera) = slot.and_then(|s| self.cameras.get_mut(s)) {
                    mode::add(&value, &mut camera.modes);
                }
            }
            Event::Setting { object, subject: 0, key, value } if c.metadata.as_ref().is_some_and(|m| m.1 == object) => {
                if key.as_deref().is_none_or(|k| k == "default.video.source") {
                    self.cameras.set_default(value.filter(|_| key.is_some()).and_then(|v| text::name(&v)));
                    self.settle();
                }
            }
            Event::Done { core, seq } if core == c.key => {
                self.known |= seq == c.first;
                self.cameras.done(seq);
                // (the HAL waits for a frame without an end)
                for (slot, _) in self.streams.iter().filter(|(_, s)| s.state == State::Failed(seq)) {
                    self.cameras.anew(*slot);
                }
                self.news();
                self.settle();
            }
            Event::Refused { id, text, .. } => eprintln!("ahl_camera: PipeWire: {text} (object {id})"),
            Event::Lost { core } if core == c.key => {
                eprintln!("ahl_camera: PipeWire ended: connecting anew");
                self.known = true;
                self.cameras.clear();
                self.news();
                self.desktop = Desktop::Away { again: Instant::now() };
            }
            Event::StreamParam { stream, id: pod::PARAM_FORMAT, value: Some(format) } => {
                if let Some((_, s)) = self.streams.iter().find(|(_, s)| s.key == stream) {
                    s.agreed(&format);
                }
            }
            Event::Stream { stream, state, error } => self.stream(stream, state, error),
            _ => {}
        }
    }

    fn node(&mut self, id: u32, props: &Props) {
        let Desktop::There(c) = &mut self.desktop else { return };
        if props.get("media.class") != Some("Video/Source") || props.get("media.role") != Some("Camera") {
            return;
        }
        let Some(serial) = props.get("object.serial") else { return };
        let node_name = props.get("node.name").unwrap_or("");
        let name = ["node.description", "node.nick", "node.name"].iter().find_map(|k| props.get(k)).unwrap_or("Camera");
        self.keys += 1;
        let Some(node) = c.core.bind(self.keys, id, Kind::Node) else { return };
        node.params(pod::PARAM_ENUM_FORMAT);
        match self.cameras.add(id, serial, node_name, name, c.core.sync()) {
            Some(slot) => c.nodes.push(Node { slot, key: self.keys, _node: node }),
            None => eprintln!("ahl_camera: too many cameras: {name} (node {id}) left out"),
        }
    }

    fn stream(&mut self, key: Key, state: pw::State, error: Option<String>) {
        let Some(i) = self.streams.iter().position(|(_, s)| s.key == key) else { return };
        let (slot, s) = &mut self.streams[i];
        let name = self.cameras.get(*slot).map_or("", |c| &c.name);
        match (state, s.state) {
            (pw::State::Streaming, State::Starting { .. }) => {
                s.state = State::Running;
                let (mode, device) = (s.mode, s.device);
                let how = mode.format.map_or("Motion-JPEG", |_| "raw frames, encoded here");
                eprintln!("ahl_camera: {name}: streams {}x{} at {}/{} as {how}", mode.size.0, mode.size.1, mode.rate.num, mode.rate.den);
                self.tell(&Tell::Done { device, status: 0 });
            }
            (pw::State::Ended, _) => {
                eprintln!("ahl_camera: {name}: stream: {}", error.as_deref().unwrap_or("ended"));
                match (s.state, &self.desktop) {
                    (State::Starting { .. }, _) => self.stop(i, Errno::IO),
                    (State::Running, Desktop::There(c)) => s.state = State::Failed(c.core.sync()),
                    _ => {}
                }
            }
            _ => {}
        }
    }

    // ---- the HAL

    /// The stream I ends. Its device, if it still waits for the start, gets WHY.
    fn stop(&mut self, i: usize, why: Errno) {
        let (_, s) = self.streams.remove(i);
        if let State::Starting { .. } = s.state {
            self.done(s.device, Err(why));
        }
    }

    fn done(&self, device: u32, result: std::result::Result<(), Errno>) {
        self.tell(&Tell::Done { device, status: result.map_or_else(|e| -e.raw_os_error(), |()| 0) });
    }

    fn request(&mut self) -> Result<bool> {
        let Some(hal) = &self.hal else { return Ok(false) };
        let mut b = [0; SIZE];
        let (device, request) = match message::receive(hal, &mut b) {
            Ok(None) => return Ok(false),
            Ok(Some((n, fds))) => match Request::read(&b[..n], fds) {
                Ok(r) => r,
                Err(e) => {
                    eprintln!("ahl_camera: {}", e.text);
                    return Ok(true);
                }
            },
            Err(e) if e.kind() == ErrorKind::InvalidData => {
                eprintln!("ahl_camera: {e}");
                return Ok(true);
            }
            Err(e) => return Err(e).about("the HAL"),
        };
        let own = self.streams.iter().position(|(slot, s)| s.device == device && self.cameras.of_device(device) == Some(*slot));
        match request {
            Request::Queue(buffer) => {
                if let Some(i) = own {
                    self.streams[i].1.queue(buffer);
                }
            }
            // (answered when it runs)
            Request::Start(asked) => {
                if let Err(e) = self.start(device, asked) {
                    self.done(device, Err(e));
                }
            }
            Request::Stop => {
                if let Some(i) = own {
                    self.stop(i, Errno::NODEV);
                }
                self.done(device, Ok(()));
                self.settle();
            }
            Request::Unknown => self.done(device, Err(Errno::INVAL)),
        }
        Ok(true)
    }

    fn start(&mut self, device: u32, asked: Option<(protocol::Room, (u32, u32), protocol::Rate)>) -> std::result::Result<(), Errno> {
        let key = self.key();
        let (Desktop::There(c), Some(hal)) = (&self.desktop, &self.hal) else { return Err(Errno::NODEV) };
        let slot = self.cameras.of_device(device).ok_or(Errno::NODEV)?;
        let camera = self.cameras.get(slot).ok_or(Errno::NODEV)?;
        if self.streams.iter().any(|(s, _)| *s == slot) {
            return Err(Errno::BUSY);
        }
        let (room, size, rate) = asked.ok_or(Errno::INVAL)?;
        let mode = mode::choose(&camera.modes, size, rate).ok_or(Errno::INVAL)?;
        self.streams.push((slot, Stream::start(&c.core, key, &camera.serial, device, mode, room, hal)?));
        Ok(())
    }
}
