//! ahl_midi serve: the MIDI helper of the broker (ahl.DesktopMidi): the desktop's MIDI devices as its PipeWire has them (PIPEWIRE_REMOTE), by messages on
//! its standard input and output (protocol). In a sandbox of its own (ahl sandbox helper), whose one way out is PipeWire's socket.
//!
//! An open device has a filter of its own, linked to its ports, which asks the graph for a short cycle. The helper ends with its input or the sound
//! server; the broker starts another then.
#![forbid(unsafe_code)]

mod devices;
mod open;
mod protocol;

use base::{wait, About, Failed, Result};
use devices::{Device, Graph};
use open::Open;
use protocol::{Request, Requests, Tell};
use pw::realtime::Realtime;
use pw::{Client, Core, Event, Key, State};
use rustix::fs::{fcntl_getfl, fcntl_setfl, OFlags};
use std::collections::BTreeMap;
use std::os::fd::AsFd;
use std::time::{Duration, Instant};

/// A device's ports come one by one.
const SETTLE: Duration = Duration::from_millis(100);
/// What was sent before a close still goes out.
const DRAIN: Duration = Duration::from_millis(100);

const CORE: Key = 0;

pub fn main() -> std::process::ExitCode {
    base::ended("ahl_midi", run())
}

struct Midi {
    graph: Graph,
    /// Android's numbers of the devices it knows
    devices: BTreeMap<u32, Device>,
    /// by the device's number
    open: BTreeMap<u32, Open>,
    closing: Vec<(Instant, Open)>,
    core: Core,
    next_device: u32,
    keys: Key,
    listed: bool,
    settle: Option<Instant>,
}

fn run() -> Result<()> {
    let wrong = |text: &str| Failed { status: 2, text: text.into() };
    if std::env::args_os().nth(1).is_none_or(|a| a != "serve") {
        return Err(wrong("usage: ahl_midi serve"));
    }
    base::env("PIPEWIRE_REMOTE").ok_or_else(|| wrong("no PIPEWIRE_REMOTE"))?;
    let (input, output) = (std::io::stdin(), rustix::stdio::stdout());
    // (the real-time thread never waits for the broker)
    fcntl_setfl(output, fcntl_getfl(output).about("the output")? | OFlags::NONBLOCK).about("the output")?;
    let none = |e: String| Failed { status: 3, text: format!("no PipeWire: {e}") };
    pw::alone();
    let client = Client::new(&[]).map_err(none)?;
    let core = client.connect(CORE, &[("application.name", "Android")]).map_err(|e| none(e.to_string()))?;
    core.list();
    let mut listed = core.sync();
    let (graph, devices, open) = (Graph::default(), BTreeMap::new(), BTreeMap::new());
    let mut m = Midi { graph, devices, open, closing: vec![], core, next_device: 1, keys: CORE, listed: false, settle: None };
    let (mut requests, mut realtime) = (Requests::default(), Realtime::new("ahl_midi"));
    loop {
        let mut fds = vec![input.as_fd(), client.as_fd()];
        fds.extend(realtime.fd());
        let end = [m.settle, realtime.end()].into_iter().flatten().chain(m.closing.iter().map(|c| c.0)).min();
        if wait::any(&fds, end).about("waiting")?[0].input {
            if !requests.read(input.as_fd()).about("the broker")? {
                return Ok(());
            }
            while let Some(r) = requests.next()? {
                m.request(r);
            }
        }
        client.turn().about("PipeWire")?;
        for e in client.events() {
            match e {
                Event::Lost { .. } => return Ok(()),
                Event::Done { seq, .. } if seq == listed => {
                    (m.listed, listed) = (true, -1);
                    m.rescan()?;
                    protocol::tell(&Tell::Listed)?;
                }
                Event::Filter { state: State::Streaming, .. } => realtime.starts(),
                e => m.event(e),
            }
        }
        m.link();
        let now = Instant::now();
        m.closing.retain(|c| c.0 > now);
        if m.settle.is_some_and(|s| s <= now) {
            m.settle = None;
            m.rescan()?;
        }
        realtime.turn(m.open.values().find_map(|o| o.thread()));
        m.open.iter().for_each(|(n, o)| o.report(*n));
    }
}

impl Midi {
    fn request(&mut self, r: Request) {
        match r {
            Request::Open(n) => {
                let Some(d) = self.devices.get(&n).filter(|_| !self.open.contains_key(&n)) else { return };
                match Open::new(&self.core, self.keys + 1, n, d) {
                    Ok(o) => {
                        self.keys = o.last_key();
                        self.open.insert(n, o);
                    }
                    Err(e) => eprintln!("ahl_midi: device {n}: {e}"),
                }
            }
            Request::Close(n) => self.closing.extend(self.open.remove(&n).map(|o| (Instant::now() + DRAIN, o))),
            Request::Data(n, port, data) => {
                if let Some(o) = self.open.get(&n) {
                    o.send(port, data);
                }
            }
            Request::Unknown => {}
        }
    }

    fn event(&mut self, e: Event) {
        match e {
            Event::Global { id, kind, props, .. } if self.graph.came(id, kind, &props) => self.changed(),
            Event::Removed { id, .. } if self.graph.went(id) => self.changed(),
            Event::Link { link, active, error } => {
                for o in self.open.values_mut().chain(self.closing.iter_mut().map(|c| &mut c.1)) {
                    o.linked(link, active);
                }
                if let Some(e) = error {
                    eprintln!("ahl_midi: a link: {e}");
                }
            }
            Event::Filter { error: Some(e), .. } => eprintln!("ahl_midi: a device: {e}"),
            Event::Refused { id, text, .. } => eprintln!("ahl_midi: object {id}: {text}"),
            _ => {}
        }
    }

    fn changed(&mut self) {
        if self.listed {
            self.settle = Some(Instant::now() + SETTLE);
        }
    }

    /// The ports of the open devices' filters that are known to the sound server by now, linked to the desktop's.
    fn link(&mut self) {
        let own = self.graph.own_ports();
        for o in self.open.values_mut() {
            o.link(&self.core, own);
        }
    }

    /// The devices there are now against those Android knows.
    fn rescan(&mut self) -> Result<()> {
        let mut now = self.graph.devices();
        let mut gone = vec![];
        self.devices.retain(|n, d| match now.iter().position(|e| e.is_same(d)) {
            Some(i) => {
                now.remove(i);
                true
            }
            None => {
                gone.push(*n);
                false
            }
        });
        for n in gone {
            self.open.remove(&n);
            protocol::tell(&Tell::Gone(n))?;
        }
        for d in now {
            let n = self.next_device;
            self.next_device += 1;
            protocol::tell(&Tell::Came(n, &d))?;
            self.devices.insert(n, d);
        }
        Ok(())
    }
}
