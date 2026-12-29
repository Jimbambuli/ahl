//! The border to FFmpeg and libva, and all unsafe code of this program: types that own what the libraries gave and end it.

#![allow(unsafe_code)]

mod av;
mod hooks;
mod raw;
mod va;

pub use av::{Decoder, Device, Encoder, Frame, Packet};
pub use va::{Display, Processor, Surface};

/// Descriptors that a library left open for the programs this one starts are closed there.
pub fn keep_descriptors() {
    const CLOSE_RANGE: i64 = 436; // (on every architecture)
    const CLOEXEC: u32 = 4;
    // SAFETY: marks descriptors, closes none.
    unsafe { raw::syscall(CLOSE_RANGE, 3u32, u32::MAX, CLOEXEC) };
}
