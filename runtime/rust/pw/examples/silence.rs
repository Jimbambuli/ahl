//! The shape of a program with PipeWire: the server's objects (PIPEWIRE_REMOTE), then a second of silence played and captured, and the cycles there were.

use pw::{pod, Client, Direction, Event, StreamCycle, StreamSpec, Time};
use rustix::event::{poll, PollFd, PollFlags, Timespec};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

struct Silence(Arc<AtomicU32>);

impl StreamCycle for Silence {
    fn fill(&mut self, to: &mut [u8], wanted: u64) -> usize {
        let n = to.len().min(wanted as usize * 4);
        to[..n].fill(0);
        n
    }
    fn stride(&self) -> i32 {
        4
    }
    fn done(&mut self, time: Option<Time>) {
        if time.is_some() {
            self.0.fetch_add(1, Ordering::Relaxed);
        }
    }
}

const CORE: u64 = 1;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let client = Client::new(&[])?;
    let core = client.connect(CORE, &[("application.name", "silence")])?;
    core.list();
    let listed = core.sync();
    let (mut streams, mut objects, mut end) = (vec![], vec![], Instant::now() + Duration::from_secs(5));
    while Instant::now() < end {
        poll(&mut [PollFd::new(&client, PollFlags::IN)], Some(&Timespec { tv_sec: 0, tv_nsec: 50_000_000 }))?;
        client.turn()?;
        for e in client.events() {
            match e {
                Event::Global { id, kind: kind @ (pw::Kind::Node | pw::Kind::Metadata), .. } => objects.extend(core.bind(100 + u64::from(id), id, kind)),
                Event::Done { seq, .. } if seq == listed => {
                    for (key, direction) in [(2, Direction::Output), (3, Direction::Input)] {
                        let cycles = Arc::new(AtomicU32::new(0));
                        let formats = [pod::audio_format(pod::Sample::S16, 48000, 2)];
                        let spec = StreamSpec { name: "silence", props: &[("media.type", "Audio")], direction, formats: &formats, real_time: true };
                        streams.push((core.stream(key, spec, Box::new(Silence(cycles.clone())))?, cycles));
                    }
                    end = Instant::now() + Duration::from_secs(1);
                }
                Event::Stream { stream, state, error } => println!("stream {stream}: {state:?} {}", error.unwrap_or_default()),
                Event::StreamParam { id: pod::PARAM_FORMAT, value: Some(v), .. } => println!("format {:?}", pod::read(&v).is_some()),
                Event::Lost { .. } => return Err("the server has ended".into()),
                Event::Props { object, props } => println!("{object}: {}", props.get("node.name").unwrap_or("?")),
                Event::Setting { key: Some(key), value, .. } if key.starts_with("clock.") => println!("{key} = {}", value.unwrap_or_default()),
                _ => {}
            }
        }
    }
    for (s, cycles) in &streams {
        println!("{} cycles, thread {:?}", cycles.load(Ordering::Relaxed), s.thread());
        s.set_active(false)?;
        s.flush();
    }
    drop(streams);
    Ok(())
}
