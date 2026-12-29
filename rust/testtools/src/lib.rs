//! What the tests' programs share: tests/smoke start them as other programs of the desktop. They are built with --workspace, never delivered.
//!   fakein      an input device (KWin)
//!   testim      an input method (KWin)
//!   testlaunch  a launcher that hands out activation tokens
//!   testmidi    a USB keyboard's MIDI ports, at PipeWire
//!   testconfined  what a program can do to another process
//!   testdnd     a program with drag and drop, and the clipboard

#![forbid(unsafe_code)]

pub mod window;

use base::{About, Result};
use rustix::time::{clock_gettime, ClockId};
use std::os::fd::AsFd;
use std::time::Instant;
use wayland_client::EventQueue;

/// KWin's protocol for fake input.
#[allow(non_camel_case_types, non_upper_case_globals, clippy::all)]
pub mod fake_input {
    use wayland_client;

    pub mod __interfaces {
        use wayland_client::backend as wayland_backend;
        wayland_scanner::generate_interfaces!("./fake-input.xml");
    }
    use self::__interfaces::*;
    wayland_scanner::generate_client_code!("./fake-input.xml");
}

/// Milliseconds of the clock the tests compare (CLOCK_MONOTONIC, as the broker's log).
pub fn now() -> f64 {
    let t = clock_gettime(ClockId::Monotonic);
    t.tv_sec as f64 * 1e3 + t.tv_nsec as f64 / 1e6
}

/// A line of the program NAME: `NAME MILLISECONDS TEXT`.
pub fn line(name: &str, text: impl std::fmt::Display) -> String {
    format!("{name} {:.1} {text}\n", now())
}

/// Until the compositor says something, which goes to STATE, or END comes.
pub fn dispatch<S: 'static>(queue: &mut EventQueue<S>, state: &mut S, end: Option<Instant>) -> Result<()> {
    if queue.dispatch_pending(state).about("the compositor")? > 0 {
        return Ok(());
    }
    queue.flush().about("the compositor")?;
    // (none: events are there already)
    if let Some(reading) = queue.prepare_read() {
        if base::wait::any(&[reading.connection_fd().as_fd()], end).about("waiting")?[0].input {
            reading.read().about("the compositor")?;
        }
    }
    queue.dispatch_pending(state).about("the compositor")?;
    Ok(())
}
