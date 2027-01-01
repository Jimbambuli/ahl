//! The border to FFmpeg and libva, and all unsafe code of this program: types that own what the libraries gave and end it.

#![allow(unsafe_code)]

mod av;
#[cfg_attr(not(all(quirk = "radeonsi-vp9-context", quirk = "ffmpeg-encoder-rates")), allow(dead_code))]
mod hooks;
mod mapped;
#[cfg_attr(not(all(quirk = "radeonsi-vp9-context", quirk = "ffmpeg-encoder-rates")), allow(dead_code))]
mod raw;
mod va;

// workarounds for faults of FFmpeg's and Mesa's, each with what is there without its file
#[cfg(quirk = "radeonsi-vp9-context")]
#[path = "../../../../quirks/radeonsi-vp9-context.rs"]
mod context;
#[cfg(not(quirk = "radeonsi-vp9-context"))]
mod context {
    pub struct Kept;
    impl Kept {
        pub fn of(_: vaapi::Kind, _: &str) -> Option<Kept> {
            None
        }
        pub fn destroy(self, _: super::raw::VADisplay) {}
    }
    pub fn keeping<T>(_: &mut Option<Kept>, f: impl FnOnce() -> T) -> T {
        f()
    }
}
#[cfg(quirk = "ffmpeg-encoder-rates")]
#[path = "../../../../quirks/ffmpeg-encoder-rates.rs"]
mod rates;
#[cfg(not(quirk = "ffmpeg-encoder-rates"))]
mod rates {
    pub fn changing<T>(_: Option<vaapi::Rates>, f: impl FnOnce() -> T) -> T {
        f()
    }
}

pub use av::{has_decoder, Decoder, Device, Encoder, Frame, Packet, Planes};
pub use mapped::Mapped;
pub use va::{Display, Processor, Surface};

/// A call to the GPU's driver that takes longer does not return.
pub const LIMIT: u32 = 10;

/// What F returns. If it takes longer than LIMIT seconds this process ends, by SIGALRM: the helper tells the HAL and starts another one.
/// For the process's main thread alone: there is one alarm.
pub fn within<T>(limit: u32, f: impl FnOnce() -> T) -> T {
    // SAFETY: no memory of ours; nobody handles the signal
    unsafe { raw::alarm(limit) };
    let r = f();
    // SAFETY: as above
    unsafe { raw::alarm(0) };
    r
}

/// Descriptors that a library left open for the programs this one starts are closed there.
pub fn keep_descriptors() {
    const CLOSE_RANGE: i64 = 436; // (on every architecture)
    const CLOEXEC: u32 = 4;
    // SAFETY: marks descriptors, closes none.
    unsafe { raw::syscall(CLOSE_RANGE, 3u32, u32::MAX, CLOEXEC) };
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::process::ExitStatusExt;
    use std::process::Command;
    use std::time::Duration;

    #[test]
    fn a_driver_that_hangs_ends_the_process() {
        const HANGS: &str = "AHL_TEST_HANGS";
        if std::env::var_os(HANGS).is_some() {
            assert_eq!(within(1, || 7), 7);
            std::thread::sleep(Duration::from_millis(1200)); // (it returned: no alarm any more)
            within(1, || std::thread::sleep(Duration::from_secs(20)));
            return;
        }
        let test = "ffi::tests::a_driver_that_hangs_ends_the_process";
        let s = Command::new(std::env::current_exe().unwrap()).args([test, "--exact"]).env(HANGS, "1").status().unwrap();
        assert_eq!(s.signal(), Some(14)); // SIGALRM
    }
}
