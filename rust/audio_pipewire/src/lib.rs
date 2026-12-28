//! ahl_audio_pipewire serve: the audio helper of AHL's audio HAL (aosp/vendor/ahl/hal/audio: bionic, no way to the sound server), at the other end of its
//! standard input: the HAL's streams are streams of the desktop's PipeWire. In a sandbox of its own (ahl sandbox helper), whose one way out is
//! PipeWire's socket.
//!
//! One client of the sound server per process, one more per app whose stream is on an app bus. PipeWire's real-time thread drains or fills a stream's
//! ring in shared memory and wakes the HAL. Only the server PIPEWIRE_REMOTE names is used: without one, or without PipeWire's library, there is
//! none, as an audio HAL without its card.
#![forbid(unsafe_code)]

mod objects;
mod server;

use base::{helper, Failed};

pub fn main() -> std::process::ExitCode {
    let usage = || Failed { status: 2, text: "usage: ahl_audio_pipewire serve".into() };
    let serve = match std::env::args_os().nth(1) {
        Some(a) if a == "serve" => {
            pw::alone();
            helper::socket().and_then(|hal| audio::serve(hal, server::PipeWire::new()))
        }
        _ => Err(usage()),
    };
    base::ended("ahl_audio_pipewire", serve)
}
