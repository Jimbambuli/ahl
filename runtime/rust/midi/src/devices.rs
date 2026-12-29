//! The desktop's MIDI devices, of the sound server's nodes and ports: a device is the MIDI ports of one ALSA sequencer client (WirePlumber's Midi-Bridge: USB
//! keyboards, software synthesizers) or of one PipeWire node (Bluetooth MIDI, programs of PipeWire and JACK). The kernel's loopback client
//! (Midi Through) is none, and neither are AHL's own filters, another world's too.
#![forbid(unsafe_code)]

use pw::{Kind, Props};
use std::collections::BTreeMap;
use std::fmt::Write;

/// The node of an open device (open.rs).
pub const OWN: &str = "android.midi";
/// Ports of a device in one direction.
const PORTS: usize = 16;

struct Node {
    own: bool,
    name: String,
}

struct Port {
    node: u32,
    /// its device brings something to the desktop: Android's output
    out: bool,
    /// a client of the kernel's, not of a program
    hardware: bool,
    group: String,
    name: String,
    /// "CLIENT:PORT" of an ALSA port
    alias: Option<(String, String)>,
}

/// A port of an open device's filter.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct OwnPort {
    pub node: u32,
    pub index: u32,
    pub out: bool,
}

#[derive(Default)]
pub struct Graph {
    nodes: BTreeMap<u32, Node>,
    ports: BTreeMap<u32, Port>,
    own: BTreeMap<u32, OwnPort>,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct DevicePort {
    pub id: u32,
    pub name: String,
}

#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Device {
    pub node: u32,
    group: String,
    name: String,
    usb: bool,
    /// what Android sends to, and what it hears; each in the order of the ports' numbers
    pub inputs: Vec<DevicePort>,
    pub outputs: Vec<DevicePort>,
}

/// One line of at most MOST bytes.
fn line(t: &str, most: usize) -> String {
    let end = (0..=most.min(t.len())).rev().find(|n| t.is_char_boundary(*n)).unwrap_or(0);
    t[..end].replace('\n', " ")
}

impl Graph {
    /// true: a port of the desktop's, the devices may be others now.
    pub fn came(&mut self, id: u32, kind: Kind, p: &Props) -> bool {
        let get = |key| p.get(key).unwrap_or("");
        let number = |key| get(key).parse::<u32>().unwrap_or(u32::MAX);
        match kind {
            Kind::Node => {
                let name = ["node.description", "node.nick", "node.name"].map(get).into_iter().find(|n| !n.is_empty()).unwrap_or("MIDI");
                self.nodes.insert(id, Node { own: get("node.name") == OWN, name: line(name, 127) });
                false
            }
            Kind::Port if get("format.dsp").contains("midi") || get("format.dsp").contains("UMP") => {
                let (node, out, path) = (number("node.id"), get("port.direction") == "out", get("object.path"));
                if self.nodes.get(&node).is_some_and(|n| n.own) {
                    self.own.insert(id, OwnPort { node, index: number("port.id"), out });
                    return false;
                }
                if path.contains(":client_14:") {
                    return false; // (SNDRV_SEQ_CLIENT_DUMMY)
                }
                let alsa = path.starts_with("alsa:seq:");
                let client = path.rsplit_once(':').filter(|_| alsa).map_or("", |c| c.0);
                self.ports.insert(
                    id,
                    Port {
                        node,
                        out,
                        hardware: alsa && get("port.physical") == "true",
                        group: Some(get("port.group")).filter(|g| !g.is_empty()).unwrap_or(client).into(),
                        name: line(get("port.name"), 95),
                        alias: get("port.alias").split_once(':').filter(|_| alsa).map(|(c, p)| (line(c, 127), line(p, 95))),
                    },
                );
                true
            }
            _ => false,
        }
    }

    pub fn went(&mut self, id: u32) -> bool {
        self.nodes.remove(&id);
        self.own.remove(&id);
        self.ports.remove(&id).is_some()
    }

    pub fn own_ports(&self) -> &BTreeMap<u32, OwnPort> {
        &self.own
    }

    pub fn devices(&self) -> Vec<Device> {
        let mut all: Vec<Device> = vec![];
        for (id, p) in &self.ports {
            let Some(node) = self.nodes.get(&p.node).filter(|n| !n.own) else { continue };
            let i = all.iter().position(|d| d.node == p.node && d.group == p.group).unwrap_or_else(|| {
                let name = p.alias.as_ref().map(|a| &a.0).filter(|n| !n.is_empty()).unwrap_or(&node.name);
                all.push(Device { node: p.node, group: p.group.clone(), name: name.clone(), usb: p.hardware, inputs: vec![], outputs: vec![] });
                all.len() - 1
            });
            let ports = if p.out { &mut all[i].outputs } else { &mut all[i].inputs };
            if ports.len() < PORTS {
                ports.push(DevicePort { id: *id, name: p.alias.as_ref().map_or(&p.name, |a| &a.1).clone() });
            }
        }
        all
    }
}

impl Device {
    /// The one Android knows already? (A port's name alone makes no other device.)
    pub fn is_same(&self, other: &Device) -> bool {
        let ids = |p: &[DevicePort]| p.iter().map(|p| p.id).collect::<Vec<_>>();
        (self.node, &self.group, &self.name) == (other.node, &other.group, &other.name)
            && ids(&self.inputs) == ids(&other.inputs)
            && ids(&self.outputs) == ids(&other.outputs)
    }

    pub fn describe(&self) -> String {
        let mut t = format!("{}\n{}\n{}\n", if self.usb { "USB" } else { "VIRTUAL" }, self.name, self.inputs.len());
        for p in self.inputs.iter().chain(&self.outputs) {
            let _ = writeln!(t, "{}", p.name);
        }
        t
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn props(p: &[(&str, &str)]) -> Props {
        Props(p.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect())
    }
    fn port(g: &mut Graph, id: u32, node: &str, out: bool, more: &[(&str, &str)]) -> bool {
        let mut p = vec![("format.dsp", "8 bit raw midi"), ("node.id", node), ("port.direction", if out { "out" } else { "in" })];
        p.extend(more);
        g.came(id, Kind::Port, &props(&p))
    }

    #[test]
    fn a_keyboard_and_a_program() {
        let mut g = Graph::default();
        assert!(!g.came(10, Kind::Node, &props(&[("node.name", "Midi-Bridge")])));
        g.came(20, Kind::Node, &props(&[("node.name", "synth"), ("node.description", "A\nSynth")]));
        let alsa = |n: &'static str, alias: &'static str| [("object.path", n), ("port.alias", alias), ("port.physical", "true")];
        assert!(port(&mut g, 13, "10", true, &alsa("alsa:seq:default:client_24:capture_1", "Keys:Keys MIDI 2")));
        assert!(port(&mut g, 11, "10", true, &alsa("alsa:seq:default:client_24:capture_0", "Keys:Keys MIDI 1")));
        assert!(port(&mut g, 12, "10", false, &alsa("alsa:seq:default:client_24:playback_0", "Keys:Keys MIDI 1")));
        assert!(!port(&mut g, 14, "10", false, &alsa("alsa:seq:default:client_14:playback_0", "Midi Through:Port-0")));
        assert!(port(&mut g, 21, "20", false, &[("port.name", "in")]));
        assert!(!g.came(22, Kind::Port, &props(&[("format.dsp", "32 bit float mono audio"), ("node.id", "20")])));
        let d = g.devices();
        assert_eq!(d.iter().map(Device::describe).collect::<Vec<_>>(), ["USB\nKeys\n1\nKeys MIDI 1\nKeys MIDI 1\nKeys MIDI 2\n", "VIRTUAL\nA Synth\n1\nin\n"]);
        assert_eq!(d[0].outputs.iter().map(|p| p.id).collect::<Vec<_>>(), [11, 13]);
        assert!(g.went(13) && !g.went(13));
        assert!(!g.devices()[0].is_same(&d[0]) && g.devices()[1].is_same(&d[1]));
    }

    #[test]
    fn own_filters_are_no_devices() {
        let mut g = Graph::default();
        g.came(5, Kind::Node, &props(&[("node.name", OWN)]));
        assert!(!port(&mut g, 6, "5", true, &[("port.id", "3")]));
        assert_eq!((g.own_ports().get(&6), g.devices().len()), (Some(&OwnPort { node: 5, index: 3, out: true }), 0));
        assert!(port(&mut g, 7, "99", true, &[]) && g.devices().is_empty()); // a node nobody has told of
    }

    #[test]
    fn many_ports_fit_a_message() {
        let mut g = Graph::default();
        g.came(1, Kind::Node, &props(&[("node.description", &"ü".repeat(200))]));
        for i in 0..100 {
            port(&mut g, 2 + i, "1", i % 2 == 0, &[("port.name", &"é".repeat(100))]);
        }
        let d = &g.devices()[0];
        assert_eq!((d.inputs.len(), d.outputs.len(), d.inputs[0].name.len()), (PORTS, PORTS, 94));
        assert!(d.describe().len() <= crate::protocol::MOST);
    }
}
