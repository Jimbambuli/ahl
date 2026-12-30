//! The desktop's cameras and the devices they are to the HAL, without PipeWire: what comes and goes there, and what the HAL is told of it.
//!
//! The first camera is both device 0 and 1 (back and front: apps ask by facing), every further one is external. The first is the desktop's default
//! camera, else the one that came first; when it goes, the default or the oldest takes its place; when the default changes, the cameras change
//! places once neither streams.

use crate::mode::Mode;
use crate::protocol::{Location, Tell, DEVICES, MODES};

/// The first camera has two devices.
const MOST: usize = DEVICES - 2;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum State {
    /// its modes are complete after this sync
    Asked(i32),
    Announced,
    /// nothing it has is read
    LeftOut,
}

/// A node of PipeWire's that is a camera.
#[derive(Debug)]
pub struct Camera {
    /// its number in the registry, and the name streams ask for it by
    pub id: u32,
    pub serial: String,
    pub node_name: String,
    /// for people
    pub name: String,
    pub modes: Vec<Mode>,
    arrival: u64,
    state: State,
}

#[derive(Default)]
pub struct Cameras {
    slots: [Option<Camera>; MOST],
    first: Option<usize>,
    /// the node name of the desktop's default camera
    default: Option<String>,
    arrivals: u64,
    tells: Vec<Tell>,
    gone: Vec<usize>,
}

impl Cameras {
    /// Its place; none: there are too many.
    pub fn add(&mut self, id: u32, serial: &str, node_name: &str, name: &str, seq: i32) -> Option<usize> {
        let slot = self.slots.iter().position(Option::is_none)?;
        self.arrivals += 1;
        let (serial, node_name, name) = (serial.into(), node_name.into(), name.into());
        self.slots[slot] = Some(Camera { id, serial, node_name, name, modes: vec![], arrival: self.arrivals, state: State::Asked(seq) });
        Some(slot)
    }

    pub fn get(&self, slot: usize) -> Option<&Camera> {
        self.slots.get(slot)?.as_ref()
    }

    pub fn get_mut(&mut self, slot: usize) -> Option<&mut Camera> {
        self.slots.get_mut(slot)?.as_mut()
    }

    /// The camera of a device the HAL knows.
    pub fn of_device(&self, device: u32) -> Option<usize> {
        let slot = match device {
            0 | 1 => self.first?,
            _ => usize::try_from(device).ok()? - 2,
        };
        ((device < 2 || self.first != Some(slot)) && self.announced(slot)).then_some(slot)
    }

    pub fn first(&self) -> Option<&Camera> {
        self.get(self.first?)
    }

    /// Whether one's modes are not known yet.
    pub fn asking(&self) -> bool {
        self.slots.iter().flatten().any(|c| matches!(c.state, State::Asked(_)))
    }

    fn announced(&self, slot: usize) -> bool {
        self.get(slot).is_some_and(|c| c.state == State::Announced)
    }

    /// Those that are not known yet wait for this sync too: what comes before it says which is the default one.
    pub fn wait_for(&mut self, seq: i32) {
        for c in self.slots.iter_mut().flatten().filter(|c| matches!(c.state, State::Asked(_))) {
            c.state = State::Asked(seq);
        }
    }

    /// All that was asked before SEQ has been told.
    pub fn done(&mut self, seq: i32) {
        let is_default = |c: &Camera| Some(&c.node_name) == self.default.as_ref();
        let mut ready: Vec<(bool, usize)> = vec![];
        for (i, c) in self.slots.iter().enumerate() {
            if let Some(c) = c.as_ref().filter(|c| c.state == State::Asked(seq)) {
                ready.push((!is_default(c), i));
            }
        }
        ready.sort(); // the default camera first: it is the first camera then
        for (_, slot) in ready {
            let Some(c) = self.get_mut(slot) else { continue };
            if c.modes.is_empty() {
                c.state = State::LeftOut;
                eprintln!("ahl_camera: {}: no format this helper reads, left out", c.name);
            } else {
                self.announce(slot);
            }
        }
    }

    pub fn set_default(&mut self, node_name: Option<String>) {
        if self.default != node_name {
            eprintln!("ahl_camera: the desktop's default camera: {}", node_name.as_deref().unwrap_or("none"));
            self.default = node_name;
        }
    }

    fn default_camera(&self) -> Option<usize> {
        let name = self.default.as_ref()?;
        (0..MOST).find(|i| self.announced(*i) && self.get(*i).is_some_and(|c| c.node_name == *name))
    }

    /// The default camera becomes the first where it is not, unless one of the two STREAMS: then again when that has ended.
    pub fn settle(&mut self, streams: impl Fn(usize) -> bool) {
        let Some(want) = self.default_camera().filter(|w| Some(*w) != self.first && !streams(*w)) else { return };
        let old = self.first;
        if old.is_some_and(streams) {
            return;
        }
        self.withdraw(want);
        old.into_iter().for_each(|o| self.withdraw(o));
        self.announce(want);
        old.into_iter().for_each(|o| self.announce(o));
        eprintln!("ahl_camera: the desktop's default camera {} is the first", self.slots[want].as_ref().map_or("", |c| &c.name));
    }

    /// The camera's stream has failed, the camera is still there: for the HAL it goes and comes, as one that is plugged in anew.
    pub fn anew(&mut self, slot: usize) {
        if self.announced(slot) {
            self.withdraw(slot);
            self.announce(slot);
        }
    }

    /// The node ID has gone.
    pub fn remove(&mut self, id: u32) {
        let Some(slot) = (0..MOST).find(|i| self.get(*i).is_some_and(|c| c.id == id)) else { return };
        let was_first = self.first == Some(slot);
        self.withdraw(slot);
        self.slots[slot] = None;
        if was_first {
            let oldest = || (0..MOST).filter(|i| self.announced(*i)).min_by_key(|i| self.get(*i).map(|c| c.arrival));
            if let Some(next) = self.default_camera().or_else(oldest) {
                self.withdraw(next);
                self.announce(next);
            }
        }
    }

    /// PipeWire has ended.
    pub fn clear(&mut self) {
        for slot in 0..MOST {
            self.withdraw(slot);
            self.slots[slot] = None;
        }
        self.default = None;
    }

    fn announce(&mut self, slot: usize) {
        let Some(c) = self.slots[slot].as_mut() else { return };
        c.state = State::Announced;
        let devices = if self.first.is_none() {
            self.first = Some(slot);
            vec![(0, Location::Back), (1, Location::Front)]
        } else {
            vec![(slot as u32 + 2, Location::External)]
        };
        // each size and rate once, whatever the formats
        let mut modes: Vec<&Mode> = vec![];
        for m in &c.modes {
            if modes.len() < MODES && !modes.iter().any(|o| o.size == m.size && o.rate == m.rate) {
                modes.push(m);
            }
        }
        for (device, location) in devices {
            self.tells.push(Tell::Added { device, camera: slot as u32, location, name: c.name.clone() });
            self.tells.extend(modes.iter().map(|m| Tell::Mode { device, size: m.size, rate: m.rate }));
            self.tells.push(Tell::Ready { device });
            let place = match location {
                Location::External => "",
                Location::Back => ", back",
                Location::Front => ", front",
            };
            eprintln!("ahl_camera: camera {device}: {} (node {}), {} modes{place}", c.name, c.id, modes.len());
        }
    }

    /// Its devices are gone, and with them its stream.
    fn withdraw(&mut self, slot: usize) {
        if !self.announced(slot) {
            return;
        }
        self.gone.push(slot);
        if self.first == Some(slot) {
            self.first = None;
            self.tells.extend([Tell::Removed { device: 0 }, Tell::Removed { device: 1 }]);
        } else {
            self.tells.push(Tell::Removed { device: slot as u32 + 2 });
        }
    }

    /// The cameras whose streams have to end, and what the HAL is told after that.
    pub fn news(&mut self) -> (Vec<usize>, Vec<Tell>) {
        (std::mem::take(&mut self.gone), std::mem::take(&mut self.tells))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::Rate;

    const MODE: Mode = Mode { format: None, size: (640, 480), rate: Rate { num: 30, den: 1 }, named: true };

    /// ID also is the name; its modes are there with SEQ.
    fn add(c: &mut Cameras, id: u32, seq: i32) -> usize {
        let slot = c.add(id, "1", &format!("n{id}"), &format!("Camera {id}"), seq).unwrap();
        c.get_mut(slot).unwrap().modes = vec![MODE, Mode { format: Some(crate::picture::Format::Yuy2), ..MODE }];
        slot
    }

    /// What the HAL was told: +DEVICE:CAMERA, -DEVICE; the modes have to be one each.
    fn told(c: &mut Cameras) -> String {
        let (_, tells) = c.news();
        assert_eq!(tells.iter().filter(|t| matches!(t, Tell::Mode { .. })).count(), tells.iter().filter(|t| matches!(t, Tell::Ready { .. })).count());
        let say = |t: &Tell| match t {
            Tell::Added { device, camera, .. } => Some(format!("+{device}:{camera}")),
            Tell::Removed { device } => Some(format!("-{device}")),
            _ => None,
        };
        tells.iter().filter_map(say).collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn they_come_and_go() {
        let mut c = Cameras::default();
        let (a, b, d) = (add(&mut c, 10, 1), add(&mut c, 11, 1), add(&mut c, 12, 2));
        assert!(c.asking() && c.first().is_none());
        c.done(1);
        assert_eq!(told(&mut c), "+0:0 +1:0 +3:1");
        assert_eq!([0, 1, 2, 3, 4, 99, u32::MAX].map(|n| c.of_device(n)), [Some(a), Some(a), None, Some(b), None, None, None]);
        c.done(2);
        assert_eq!((told(&mut c), c.asking()), ("+4:2".into(), false));
        c.remove(99);
        c.remove(10); // the oldest of the others is the first now
        assert_eq!((c.news().0, c.of_device(0), c.of_device(3)), (vec![a, b], Some(b), None));
        c.remove(12);
        assert_eq!((told(&mut c), c.get(d).is_none()), ("-4".into(), true));
        assert_eq!(add(&mut c, 13, 3), a);
        c.clear();
        assert_eq!((told(&mut c), c.first().is_none()), ("-0 -1".into(), true));
    }

    #[test]
    fn one_whose_stream_failed() {
        let mut c = Cameras::default();
        let (a, b) = (add(&mut c, 10, 1), add(&mut c, 11, 1));
        c.anew(a); // (the HAL does not know of it yet)
        c.done(1);
        assert_eq!(told(&mut c), "+0:0 +1:0 +3:1");
        c.anew(a);
        assert_eq!((c.gone.clone(), told(&mut c), c.of_device(0)), (vec![a], "-0 -1 +0:0 +1:0".into(), Some(a)));
        c.anew(b);
        assert_eq!((c.gone.clone(), told(&mut c), c.of_device(3)), (vec![b], "-3 +3:1".into(), Some(b)));
    }

    #[test]
    fn the_default_one_is_the_first() {
        let mut c = Cameras::default();
        let (a, b) = (add(&mut c, 10, 1), add(&mut c, 11, 1));
        c.set_default(Some("n11".into()));
        c.wait_for(2);
        c.done(1);
        assert_eq!(told(&mut c), "");
        c.done(2);
        assert_eq!(told(&mut c), "+0:1 +1:1 +2:0");
        c.set_default(Some("n10".into()));
        c.settle(|slot| slot == b);
        c.settle(|slot| slot == a);
        assert_eq!(told(&mut c), "");
        c.settle(|_| false);
        assert_eq!(told(&mut c), "-2 -0 -1 +0:0 +1:0 +3:1");
        c.settle(|_| false);
        c.set_default(None);
        c.settle(|_| false);
        assert_eq!(told(&mut c), "");
    }

    #[test]
    fn one_without_modes_and_too_many() {
        let mut c = Cameras::default();
        c.add(1, "1", "n", "None", 1);
        c.done(1);
        assert_eq!((told(&mut c), c.asking()), (String::new(), false));
        for i in 1..MOST as u32 {
            add(&mut c, 10 + i, 2);
        }
        assert!(c.add(50, "1", "n", "One more", 2).is_none());
        c.done(2);
        assert_eq!(c.of_device(15), Some(13));
    }
}
