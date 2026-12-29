//! An open device: a filter with a port for each of the device's, and their links.
#![forbid(unsafe_code)]

use crate::devices::{Device, OwnPort, OWN};
use crate::protocol;
use pw::pod::{midi, MidiWriter};
use pw::ring::Ring;
use pw::{Clock, Core, Direction, Filter, FilterCycle, Key, Link, Port, Ports};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::*};
use std::sync::Arc;

const LATENCY: &str = "256/48000";
/// At most, of MIDI for a port in a cycle (a control buffer has 32 KB; as UMP the data takes four times its size).
const CYCLE_BYTES: usize = 1024;

/// What a port shares with the real-time thread.
struct Shared {
    /// what the app sends
    ring: Ring,
    linked: AtomicBool,
}

struct OpenPort {
    /// from the app to the desktop
    out: bool,
    index: u32,
    target: u32,
    link: Option<(Key, Link)>,
    shared: Arc<Shared>,
}

pub struct Open {
    // (the links go before the filter)
    ports: Vec<OpenPort>,
    filter: Filter,
    node: u32,
    key: Key,
    lost: Arc<AtomicU32>,
    told_lost: std::cell::Cell<u32>,
}

/// A cycle of the graph: the app's messages into it, its messages to the app.
struct Cycle {
    device: u32,
    outputs: Vec<Arc<Shared>>,
    inputs: usize,
    lost: Arc<AtomicU32>,
}

impl FilterCycle for Cycle {
    fn cycle(&mut self, ports: &mut Ports, clock: Option<Clock>) {
        for (i, o) in self.outputs.iter().enumerate() {
            ports.output(i, |to| {
                let Some(mut w) = MidiWriter::new(to) else { return 0 };
                let mut sent = 0;
                while o.linked.load(Acquire) {
                    let fits = |n| sent == 0 || sent + n <= CYCLE_BYTES;
                    match o.ring.next(|n| if fits(n) { w.message(n) } else { None }) {
                        Some(n) => sent += n,
                        None => break,
                    }
                }
                w.end()
            });
        }
        for i in 0..self.inputs {
            ports.input(self.outputs.len() + i, |from| {
                for (offset, bytes) in midi(from) {
                    if !protocol::data(self.device, i as u8, clock.map_or(0, |c| time(c, offset)), bytes) {
                        self.lost.fetch_add(1, Relaxed);
                    }
                }
            });
        }
    }
}

/// When what is at OFFSET of a cycle was played: a cycle carries what came during the one before it.
fn time(c: Clock, offset: u32) -> i64 {
    let before = i128::from(offset) - i128::from(c.duration);
    (i128::from(c.nsec) + before * 1_000_000_000 * i128::from(c.rate.0) / i128::from(c.rate.1)) as i64
}

impl Open {
    /// KEY and those after it are the filter's and its links'.
    pub fn new(core: &Core, key: Key, number: u32, d: &Device) -> std::io::Result<Open> {
        let all = d.inputs.iter().enumerate().map(|p| (true, p)).chain(d.outputs.iter().enumerate().map(|p| (false, p)));
        let ports: Vec<(&str, OpenPort)> = all
            .map(|(out, (i, p))| {
                let shared = Arc::new(Shared { ring: Ring::new(), linked: AtomicBool::new(false) });
                (&*p.name, OpenPort { out, index: i as u32, target: p.id, link: None, shared })
            })
            .collect();
        let props: Vec<[(&str, &str); 2]> = ports.iter().map(|(name, _)| [("format.dsp", "8 bit raw midi"), ("port.name", *name)]).collect();
        let direction = |out| if out { Direction::Output } else { Direction::Input };
        let made: Vec<Port> = ports.iter().zip(&props).map(|((_, p), props)| Port { direction: direction(p.out), props }).collect();
        let lost = Arc::new(AtomicU32::new(0));
        let outputs = ports.iter().filter(|p| p.1.out).map(|p| p.1.shared.clone()).collect();
        let cycle = Cycle { device: number, outputs, inputs: d.outputs.len(), lost: lost.clone() };
        let props = [
            ("media.type", "Midi"),
            ("media.category", "Filter"),
            ("media.role", "DSP"),
            ("node.name", OWN),
            ("node.description", "Android"),
            ("node.latency", LATENCY),
        ];
        let filter = core.filter(key, "Android", &props, &made, Box::new(cycle))?;
        Ok(Open { ports: ports.into_iter().map(|p| p.1).collect(), filter, node: d.node, key, lost, told_lost: 0.into() })
    }

    pub fn last_key(&self) -> Key {
        self.key + self.ports.len() as Key
    }

    /// The filter's ports among OWN, by their numbers at the server, linked to the desktop's.
    pub fn link(&mut self, core: &Core, own: &BTreeMap<u32, OwnPort>) {
        if self.ports.iter().all(|p| p.link.is_some()) {
            return;
        }
        let Some(node) = self.filter.node() else { return };
        for (id, o) in own.iter().filter(|(_, o)| o.node == node) {
            let Some((i, p)) = self.ports.iter_mut().enumerate().find(|(_, p)| p.link.is_none() && (p.out, p.index) == (o.out, o.index)) else { continue };
            let (ours, theirs) = ((node, *id), (self.node, p.target));
            let key = self.key + 1 + i as Key;
            let link = if p.out { core.link(key, ours, theirs) } else { core.link(key, theirs, ours) };
            p.link = link.map(|l| (key, l));
        }
    }

    pub fn linked(&mut self, link: Key, active: bool) {
        if let Some(p) = self.ports.iter().find(|p| p.link.as_ref().is_some_and(|l| l.0 == link)) {
            p.shared.linked.store(active, Release);
        }
    }

    /// A message of the app's to the device's input PORT.
    pub fn send(&self, port: u8, message: &[u8]) {
        let Some(p) = self.ports.iter().find(|p| p.out && p.index == u32::from(port)) else { return };
        if message.is_empty() || message.len() > CYCLE_BYTES + 1 || !p.shared.ring.put(message) {
            self.lost.fetch_add(1, Relaxed);
        }
    }

    /// Says how many messages were lost, on either way, since the last time.
    pub fn report(&self, device: u32) {
        let lost = self.lost.load(Relaxed);
        if self.told_lost.replace(lost) != lost {
            eprintln!("ahl_midi: device {device}: {lost} messages lost");
        }
    }

    pub fn thread(&self) -> Option<i32> {
        self.filter.thread()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn when_it_was_played() {
        let c = Clock { nsec: 1_000_000_000, rate: (1, 48000), duration: 480 };
        assert_eq!((time(c, 480), time(c, 0), time(c, 240)), (1_000_000_000, 990_000_000, 995_000_000));
        let _ = time(Clock { nsec: u64::MAX, rate: (u32::MAX, 1), duration: u64::MAX }, 0);
        // (no overflow)
    }
}
