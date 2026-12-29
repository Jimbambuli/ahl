//! ahl_audio_pulse serve: the audio helper of AHL's audio HAL where the desktop has PulseAudio and no PipeWire for the sound; as ahl_audio_pipewire, one
//! client of the sound server per process and one more per app whose stream is on an app bus. In a sandbox of its own (ahl sandbox helper), whose
//! one way out is the server's socket. Only the server PULSE_SERVER names is used (the launcher's, never guessed) and none is started.
//!
//! ahl_audio_pulse --server: what the sound server calls itself (host/src/sound.rs: PipeWire has PulseAudio's socket, too).

mod nodes;
mod pulse;
mod server;

use base::{helper, Failed, Result};
use std::time::{Duration, Instant};

pub fn main() -> std::process::ExitCode {
    let r = match std::env::args_os().nth(1) {
        Some(a) if a == "serve" => helper::socket().and_then(|hal| audio::serve(hal, server::PulseAudio::new())),
        Some(a) if a == "--server" => name().map(|n| println!("{n}")),
        _ => Err(Failed { status: 2, text: "usage: ahl_audio_pulse serve|--server".into() }),
    };
    base::ended("ahl_audio_pulse", r)
}

/// The server's name; one that does not answer is not waited for longer than a second, for each of the two answers.
fn name() -> Result<String> {
    use pulse::{Event, State};
    let quiet = || Failed::new("");
    base::env("PULSE_SERVER").ok_or_else(quiet)?;
    let main = pulse::Loop::new().map_err(Failed::new)?;
    let context = main.connect(1, &[("application.name", "Android")]).map_err(|_| quiet())?;
    let (_none, other) = rustix::pipe::pipe().map_err(|_| quiet())?;
    let mut end = Instant::now() + Duration::from_secs(1);
    while Instant::now() < end {
        main.turn(std::os::fd::AsFd::as_fd(&other), Some(end.saturating_duration_since(Instant::now())));
        for e in main.events() {
            match e {
                Event::Context(_, State::Ready) if context.server() => end = Instant::now() + Duration::from_secs(1),
                Event::Context(_, State::Ready | State::Ended) | Event::Server(_, None) => return Err(quiet()),
                Event::Server(_, Some((name, ..))) => return Ok(name),
                _ => {}
            }
        }
    }
    Err(quiet())
}
