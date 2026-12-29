//! What a session of the stack app has at BlueZ, to be ended with it.

use crate::offers::Offers;
use std::collections::{BTreeMap, BTreeSet};

/// A link this session made (one the desktop had is none).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Link {
    /// Device1.Connect is under way, for the request of this number
    Connecting(u32),
    There,
}

/// Notifications of a characteristic.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Notify {
    /// StartNotify is under way
    Asked,
    On,
}

/// Reads of a characteristic under way. BlueZ tells a value it has read as a change like a notification, then answers: the last change before the
/// answer is the read's own.
#[derive(Default, Debug)]
pub struct Reading {
    reads: u32,
    held: Option<Vec<u8>>,
}

/// (Devices and characteristics by their object paths.)
#[derive(Default)]
pub struct Session {
    pub links: BTreeMap<String, Link>,
    /// the device a Device1.Pair is under way for
    pub pairing: Option<String>,
    pub notify: BTreeMap<String, Notify>,
    reading: BTreeMap<String, Reading>,
    pub offers: Offers,
}

impl Session {
    pub fn read_begins(&mut self, characteristic: &str) {
        self.reading.entry(characteristic.into()).or_default().reads += 1;
    }

    /// A read was answered with VALUE; a notification that came meanwhile and was held for it.
    pub fn read_ends(&mut self, characteristic: &str, value: Option<&[u8]>) -> Option<Vec<u8>> {
        let r = self.reading.get_mut(characteristic)?;
        let held = r.held.take();
        r.reads -= 1;
        if r.reads == 0 {
            self.reading.remove(characteristic);
        }
        held.filter(|h| Some(&h[..]) != value)
    }

    /// The characteristic's value changed: the notification to pass on now.
    pub fn changed(&mut self, characteristic: &str, value: Vec<u8>) -> Option<Vec<u8>> {
        match self.reading.get_mut(characteristic) {
            Some(r) => r.held.replace(value),
            None => Some(value),
        }
    }

    /// The adapter is gone, and with it all but the offers.
    pub fn lose(&mut self) {
        *self = Session { offers: std::mem::take(&mut self.offers), ..Session::default() };
    }

    /// BlueZ has the object no more.
    pub fn removed(&mut self, path: &str) {
        self.links.remove(path);
        self.notify.remove(path);
        self.reading.remove(path);
        self.pairing.take_if(|p| p == path);
    }
}

/// The discovery of this program, which BlueZ counts by its connection: one session's goes on in the next, if that wants it in time.
#[derive(Default, Debug)]
pub struct Discovery {
    /// a session wants it
    wanted: bool,
    state: Run,
    /// the requests to be answered when it runs
    waiting: BTreeSet<u32>,
    /// counts the starts: the answer to one of an adapter that is gone is not this one's
    start: u32,
}

#[derive(Default, Clone, Copy, PartialEq, Eq, Debug)]
enum Run {
    #[default]
    Off,
    /// StartDiscovery is under way: until then BlueZ takes no StopDiscovery
    Starting,
    On,
}

/// What is to be done now.
#[derive(PartialEq, Eq, Debug)]
pub enum Do {
    /// StartDiscovery; its answer goes to started() with this number
    Start(u32),
    Stop,
    /// the request is answered: it runs
    Done,
    /// ... it was stopped meanwhile
    Stopped,
    /// the answer comes later
    Wait,
    Nothing,
}

impl Discovery {
    pub fn want(&mut self) {
        self.wanted = true;
    }

    /// The filter of request SEQ is set.
    pub fn filtered(&mut self, seq: u32) -> Do {
        match self.state {
            _ if !self.wanted => Do::Stopped,
            Run::On => Do::Done,
            Run::Starting => {
                self.waiting.insert(seq);
                Do::Wait
            }
            Run::Off => {
                self.state = Run::Starting;
                self.waiting.insert(seq);
                self.start = self.start.wrapping_add(1);
                Do::Start(self.start)
            }
        }
    }

    /// StartDiscovery was answered; the requests that waited for it.
    pub fn started(&mut self, start: u32, well: bool) -> (Do, BTreeSet<u32>) {
        if self.state != Run::Starting || start != self.start {
            return (Do::Nothing, BTreeSet::new());
        }
        self.state = if well && self.wanted { Run::On } else { Run::Off };
        (if well && !self.wanted { Do::Stop } else { Do::Nothing }, std::mem::take(&mut self.waiting))
    }

    /// Nobody wants it any more: Stop or Nothing.
    pub fn end(&mut self) -> Do {
        self.wanted = false;
        self.off() // (one that starts is stopped when it has started)
    }

    /// The session ends, and with it those who wait.
    pub fn end_session(&mut self) -> Do {
        self.waiting.clear();
        self.end()
    }

    /// The adapter is off: Stop or Nothing. (One that starts gets its answer.)
    pub fn off(&mut self) -> Do {
        if self.state != Run::On {
            return Do::Nothing;
        }
        self.state = Run::Off;
        Do::Stop
    }

    /// The adapter is gone: what ran there ended; the requests that waited.
    pub fn gone(&mut self) -> BTreeSet<u32> {
        self.state = Run::Off;
        std::mem::take(&mut self.waiting)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_read_and_notifications() {
        let mut s = Session::default();
        assert_eq!(s.changed("c", vec![1]), Some(vec![1]));
        s.read_begins("c");
        assert_eq!(s.changed("c", vec![2]), None);
        assert_eq!(s.changed("c", vec![3]), Some(vec![2])); // the first was none of the read's
        assert_eq!(s.read_ends("c", Some(&[3])), None);
        s.read_begins("c");
        s.read_begins("c");
        assert_eq!(s.changed("c", vec![4]), None);
        assert_eq!(s.read_ends("c", None), Some(vec![4])); // the read failed: it was a notification
        assert_eq!(s.read_ends("c", Some(&[5])), None);
        assert_eq!(s.read_ends("c", None), None);
        assert_eq!(s.changed("c", vec![6]), Some(vec![6]));
    }

    #[test]
    fn a_discovery() {
        let mut d = Discovery::default();
        d.want();
        assert_eq!((d.filtered(1), d.filtered(2)), (Do::Start(1), Do::Wait));
        assert_eq!(d.started(1, true), (Do::Nothing, BTreeSet::from([1, 2])));
        assert_eq!((d.filtered(3), d.end(), d.end(), d.filtered(4)), (Do::Done, Do::Stop, Do::Nothing, Do::Stopped));
        // stopped while it starts
        d.want();
        assert_eq!((d.filtered(5), d.end()), (Do::Start(2), Do::Nothing));
        assert_eq!(d.started(2, true), (Do::Stop, BTreeSet::from([5])));
        // the session ends while it starts, the next one wants it
        d.want();
        assert_eq!((d.filtered(6), d.end_session()), (Do::Start(3), Do::Nothing));
        d.want();
        assert_eq!((d.filtered(7), d.started(3, true)), (Do::Wait, (Do::Nothing, BTreeSet::from([7]))));
        assert_eq!(d.end(), Do::Stop);
        // refused; then the adapter goes
        d.want();
        assert_eq!((d.filtered(8), d.started(4, false)), (Do::Start(4), (Do::Nothing, BTreeSet::from([8]))));
        assert_eq!((d.filtered(9), d.gone(), d.started(5, true)), (Do::Start(5), BTreeSet::from([9]), (Do::Nothing, BTreeSet::new())));
    }
}
