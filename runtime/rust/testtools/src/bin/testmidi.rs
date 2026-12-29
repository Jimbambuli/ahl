//! testmidi NAME INPUTS OUTPUTS [CLIENT]: a MIDI device of the tests on a private PipeWire (PIPEWIRE_REMOTE), with the properties WirePlumber's Midi-Bridge
//! gives a USB keyboard's ports. What comes in is printed ("in PORT HEX... at NS") and answered on the output of the same number, notes a
//! semitone higher. "PORT HEX..." on the standard input is played on an output. Ends with its input or the sound server.
#![forbid(unsafe_code)]

use base::{wait, About, Failed, Result};
use pw::pod::{midi, MidiWriter};
use pw::ring::Ring;
use pw::{Client, Clock, Direction, Event, FilterCycle, Port, Ports, State};
use rustix::io::write;
use rustix::time::{clock_gettime, ClockId};
use std::fmt::Write;
use std::os::fd::AsFd;
use std::sync::Arc;

const PORTS: usize = 16;

fn main() -> std::process::ExitCode {
    base::ended("testmidi", run())
}

fn now() -> i64 {
    let t = clock_gettime(ClockId::Monotonic);
    t.tv_sec * 1_000_000_000 + t.tv_nsec
}
fn say(line: &str) {
    let _ = write(rustix::stdio::stdout(), line.as_bytes());
}

struct Device {
    inputs: usize,
    /// what is played, and what answers in the same cycle
    outputs: Vec<(Arc<Ring>, Vec<Vec<u8>>)>,
}

// (a program of the tests: it prints and takes memory on the real-time thread)
impl FilterCycle for Device {
    fn cycle(&mut self, ports: &mut Ports, _: Option<Clock>) {
        for i in 0..self.inputs {
            ports.input(i, |from| {
                for (_, bytes) in midi(from) {
                    let mut line = format!("in {i}");
                    bytes.iter().for_each(|b| _ = write!(line, " {b:02x}"));
                    say(&format!("{line} at {}\n", now()));
                    let mut answer = bytes.to_vec();
                    if let [0x80..=0x9f, note, _] = &mut answer[..] {
                        *note = note.wrapping_add(1);
                    }
                    if let Some(o) = self.outputs.get_mut(i) {
                        o.1.push(answer);
                    }
                }
            });
        }
        for (i, (played, answers)) in self.outputs.iter_mut().enumerate() {
            ports.output(self.inputs + i, |to| {
                let Some(mut w) = MidiWriter::new(to) else { return 0 };
                while played.next(|n| w.message(n)).is_some() {}
                for a in answers.drain(..) {
                    if let Some(m) = w.message(a.len()) {
                        m.copy_from_slice(&a);
                    }
                }
                w.end()
            });
        }
    }
}

fn run() -> Result<()> {
    let usage = || Failed { status: 2, text: "usage: PIPEWIRE_REMOTE=... testmidi NAME INPUTS OUTPUTS [CLIENT]".into() };
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [name, inputs, outputs, client @ ..] = &args[..] else { return Err(usage()) };
    let count = |n: &String| n.parse().map(|n: usize| n.min(PORTS)).map_err(|_| usage());
    let (inputs, outputs, client) = (count(inputs)?, count(outputs)?, client.first().map_or("24", |c| c));
    base::env("PIPEWIRE_REMOTE").ok_or_else(usage)?;

    let all = (0..inputs).map(|i| (true, i)).chain((0..outputs).map(|i| (false, i)));
    let props: Vec<(bool, [(&str, String); 7])> = all
        .map(|(input, i)| {
            let way = if input { "playback" } else { "capture" };
            let p = [
                ("format.dsp", "8 bit raw midi".into()),
                ("port.physical", "true".into()),
                ("port.terminal", "true".into()),
                ("port.name", format!("{name}: Port-{i} ({way})")),
                ("port.alias", format!("{name}:{name} MIDI {}", i + 1)),
                ("object.path", format!("alsa:seq:default:client_{client}:{way}_{i}")),
                ("port.group", format!("client_{client}")),
            ];
            (input, p)
        })
        .collect();
    let props: Vec<(bool, Vec<(&str, &str)>)> = props.iter().map(|(i, p)| (*i, p.iter().map(|(k, v)| (*k, &**v)).collect())).collect();
    let ports: Vec<Port> = props.iter().map(|(i, p)| Port { direction: if *i { Direction::Input } else { Direction::Output }, props: p }).collect();
    let rings: Vec<Arc<Ring>> = (0..outputs).map(|_| Arc::default()).collect();
    let device = Device { inputs, outputs: rings.iter().map(|r| (r.clone(), vec![])).collect() };

    let none = |e: String| Failed { status: 3, text: e };
    let pipewire = Client::new(&[]).map_err(none)?;
    let core = pipewire.connect(0, &[]).map_err(|e| none(e.to_string()))?;
    let node = [("node.name", "Midi-Bridge"), ("media.class", "Midi/Bridge")];
    let _filter = core.filter(1, "testmidi", &node, &ports, Box::new(device)).map_err(|e| none(e.to_string()))?;
    let input = std::io::stdin();
    let mut text = String::new();
    loop {
        if wait::any(&[input.as_fd(), pipewire.as_fd()], None).about("waiting")?[0].input {
            let mut b = [0; 4096];
            match rustix::io::read(&input, &mut b).about("the input")? {
                0 => return Ok(()),
                n => text.push_str(&String::from_utf8_lossy(&b[..n])),
            }
            while let Some((line, rest)) = text.split_once('\n') {
                play(line, &rings);
                text = rest.to_owned();
            }
        }
        pipewire.turn().about("PipeWire")?;
        if pipewire.events().iter().any(|e| matches!(e, Event::Lost { .. } | Event::Filter { state: State::Ended, .. })) {
            return Ok(());
        }
    }
}

fn play(line: &str, rings: &[Arc<Ring>]) {
    let mut words = line.split_whitespace();
    let Some(port) = words.next().and_then(|p| p.parse::<usize>().ok()) else { return };
    let bytes: Vec<u8> = words.map_while(|w| u8::from_str_radix(w, 16).ok()).collect();
    say(&format!("played {port} {} bytes at {}\n", bytes.len(), now()));
    if let Some(r) = rings.get(port).filter(|_| !bytes.is_empty()) {
        r.put(&bytes);
    }
}
