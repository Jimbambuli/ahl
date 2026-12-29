//! What the parts of AHL's program share.

#![forbid(unsafe_code)]

#[cfg(feature = "bus")]
pub mod bus;
pub mod child;
pub mod dir;
pub mod helper;
pub mod inbox;
pub mod layout;
pub mod message;
#[cfg(feature = "signals")]
pub mod settled;
pub mod signals;
pub mod version;
pub mod wait;
#[cfg(feature = "wayland")]
pub mod wayland;
pub mod wire;

use std::ffi::OsString;
use std::fmt::Display;

/// Why a part ends: the program's exit status and what it says.
#[derive(Debug)]
pub struct Failed {
    pub status: u8,
    pub text: String,
}

impl Failed {
    pub fn new(text: impl Into<String>) -> Failed {
        Failed { status: 1, text: text.into() }
    }
}

impl Display for Failed {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(&self.text)
    }
}

pub type Result<T> = std::result::Result<T, Failed>;

/// An error with what it is about: `open(p).about(p.display())?`
pub trait About<T> {
    fn about(self, what: impl Display) -> Result<T>;
}

impl<T, E: Display> About<T> for std::result::Result<T, E> {
    fn about(self, what: impl Display) -> Result<T> {
        self.map_err(|e| Failed::new(format!("{what}: {e}")))
    }
}

/// The end of the program NAME: what it says and its exit status.
pub fn ended(name: &str, result: Result<()>) -> std::process::ExitCode {
    let Err(failed) = result else { return std::process::ExitCode::SUCCESS };
    if !failed.text.is_empty() {
        eprintln!("{name}: {}", failed.text);
    }
    failed.status.into()
}

/// A variable of the environment; an empty one counts as none.
pub fn env(name: &str) -> Option<OsString> {
    std::env::var_os(name).filter(|v| !v.is_empty())
}
