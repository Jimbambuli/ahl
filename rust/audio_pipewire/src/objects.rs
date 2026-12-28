//! What the sound server has: its settings, its sources, and the sinks, sources and audio devices with their properties.
#![forbid(unsafe_code)]

use audio::{Device, Node};
use pw::{Core, Key, Kind, Object, Props};
use std::collections::{BTreeMap, BTreeSet};

/// The clock of the graph (metadata "settings").
#[derive(Default, Clone, Copy, PartialEq, Eq, Debug)]
struct Settings {
    quantum: u32,
    force_quantum: u32,
    rate: u32,
    force_rate: u32,
}

/// A sink or a source, or the device one belongs to.
struct Known {
    is_node: bool,
    node: Node,
    /// a node's device
    device: Option<u32>,
    _bound: Object,
}

#[derive(Default)]
pub struct Objects {
    settings: Settings,
    metadata: Option<(u32, Object)>,
    /// every source's number, those of programs too
    sources: BTreeSet<u32>,
    known: BTreeMap<u32, Known>,
}

/// The key an object is bound with: the connection's, and its number at the server.
fn key(core: Key, id: u32) -> Key {
    (core << 32) | Key::from(id)
}

fn number(p: &Props, keys: [&str; 2]) -> Option<u32> {
    keys.iter().find_map(|k| p.get(k))?.parse().ok()
}

/// What Android is told of a node or a device, by its properties.
fn node_of(p: &Props, input: bool) -> Node {
    let has = |key: &str, what: &str| p.get(key).is_some_and(|v| v.contains(what));
    let any = |keys: &[&str]| keys.iter().find_map(|k| p.get(k)).unwrap_or("").to_owned();
    let form = any(&["device.form-factor", "device.form_factor"]);
    Node {
        name: any(&["node.name"]),
        description: any(&["node.description", "device.description", "node.nick", "node.name"]),
        bluetooth: any(&["api.bluez5.address"]),
        card: number(p, ["alsa.card", "api.alsa.card"]),
        pcm: number(p, ["alsa.device", "api.alsa.pcm.device"]),
        input,
        usb: p.get("device.bus") == Some("usb"),
        headset: form.contains("headset") || form.contains("headphone"),
        hdmi: has("device.profile.name", "hdmi") || has("node.name", "hdmi"),
    }
}

/// A node with what it lacks from its device.
fn with_device(node: &Node, device: Option<&Node>) -> Node {
    let mut n = node.clone();
    if let Some(d) = device {
        if n.bluetooth.is_empty() {
            n.bluetooth.clone_from(&d.bluetooth);
        }
        n.card = n.card.or(d.card);
        n.usb |= d.usb;
        n.headset |= d.headset;
        n.hdmi |= d.hdmi;
    }
    n
}

impl Settings {
    fn set(&mut self, key: Option<&str>, value: Option<&str>) {
        let v = value.and_then(|v| v.parse().ok()).unwrap_or(0);
        match key {
            None => *self = Settings::default(),
            Some("clock.quantum") => self.quantum = v,
            Some("clock.force-quantum") => self.force_quantum = v,
            Some("clock.rate") => self.rate = v,
            Some("clock.force-rate") => self.force_rate = v,
            _ => {}
        }
    }

    fn clock(self) -> (u32, u32) {
        let or = |forced, own| if forced != 0 { forced } else { own };
        (or(self.force_rate, self.rate), or(self.force_quantum, self.quantum))
    }
}

/// What a new object is to the helper.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Came {
    Nothing,
    /// a source: capture streams may have something now
    Source,
    /// the settings: they come before the next round trip ends
    Settings,
}

impl Objects {
    pub fn came(&mut self, core: &Core, of: Key, id: u32, kind: Kind, p: &Props) -> Came {
        let class = p.get("media.class").unwrap_or("");
        let input = class == "Audio/Source";
        let wanted = match kind {
            Kind::Node => input || class == "Audio/Sink",
            Kind::Device => class == "Audio/Device",
            Kind::Metadata if self.metadata.is_none() && p.get("metadata.name") == Some("settings") => {
                self.metadata = core.bind(key(of, id), id, kind).map(|m| (id, m));
                return Came::Settings;
            }
            _ => false,
        };
        if let Some(bound) = wanted.then(|| core.bind(key(of, id), id, kind)).flatten() {
            let node = Node { input, ..Node::default() };
            self.known.insert(id, Known { is_node: kind == Kind::Node, node, device: None, _bound: bound });
        }
        if kind == Kind::Node && class.starts_with("Audio/Source") {
            self.sources.insert(id);
            return Came::Source;
        }
        Came::Nothing
    }

    pub fn went(&mut self, id: u32) {
        self.sources.remove(&id);
        self.known.remove(&id);
        if self.metadata.as_ref().is_some_and(|m| m.0 == id) {
            self.metadata = None;
            self.settings = Settings::default();
        }
    }

    pub fn props(&mut self, of: Key, object: Key, p: &Props) {
        if object >> 32 != of {
            return; // (a connection's before)
        }
        if let Some(k) = self.known.get_mut(&(object as u32)) {
            k.device = number(p, ["device.id"; 2]).or(k.device);
            k.node = node_of(p, k.node.input);
        }
    }

    pub fn setting(&mut self, object: Key, of: Key, subject: u32, name: Option<&str>, value: Option<&str>) {
        if subject == 0 && object >> 32 == of {
            self.settings.set(name, value);
        }
    }

    /// Frames per second and per cycle.
    pub fn clock(&self) -> (u32, u32) {
        self.settings.clock()
    }

    pub fn has_source(&self) -> bool {
        !self.sources.is_empty()
    }

    fn nodes(&self) -> impl Iterator<Item = Node> + '_ {
        let device = |k: &Known| self.known.get(&k.device?).filter(|d| !d.is_node).map(|d| &d.node);
        self.known.values().filter(|k| k.is_node && !k.node.name.is_empty()).map(move |k| with_device(&k.node, device(k)))
    }

    pub fn devices(&self) -> Vec<Device> {
        self.nodes().filter_map(|n| n.device()).collect()
    }

    /// The name of the node Android's address names; None: the sound server has none, the stream goes where the desktop says.
    pub fn target(&self, address: &str, input: bool) -> Option<String> {
        self.nodes().find(|n| !address.is_empty() && n.input == input && n.is(address)).map(|n| n.name)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn props(p: &[(&str, &str)]) -> Props {
        Props(p.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect())
    }

    #[test]
    fn a_node_and_its_device() {
        let n = node_of(&props(&[("node.name", "alsa_input.usb"), ("node.nick", "Mic"), ("api.alsa.pcm.device", "1"), ("alsa.card", "x")]), true);
        assert_eq!((&*n.description, n.pcm, n.card, n.usb), ("Mic", Some(1), None, false));
        let d = node_of(&props(&[("device.bus", "usb"), ("device.form-factor", "headset"), ("api.alsa.card", "3"), ("api.bluez5.address", "a")]), false);
        let both = with_device(&n, Some(&d));
        assert_eq!((both.card, both.pcm, both.usb, both.headset, both.input, &*both.bluetooth), (Some(3), Some(1), true, true, true, "a"));
        assert_eq!(both.device().unwrap().address, "card=3;device=1");
        assert_eq!(with_device(&n, None).device(), None);
    }

    #[test]
    fn the_clock() {
        let mut s = Settings::default();
        for (k, v) in [("clock.rate", "48000"), ("clock.quantum", "1024"), ("clock.force-quantum", "256"), ("clock.force-rate", "0"), ("other", "7")] {
            s.set(Some(k), Some(v));
        }
        assert_eq!(s.clock(), (48000, 256));
        s.set(Some("clock.force-quantum"), None);
        assert_eq!(s.clock(), (48000, 1024));
        s.set(None, None);
        assert_eq!(s.clock(), (0, 0));
    }
}
