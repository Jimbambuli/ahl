//! The parts of `ahl` that are crates of their own, called here alone (rust/README.md: «The command ahl and its parts»).

use base::{Failed, Result};
use host::need::Lack;
use host::world::Ended;
use host::Install;
use std::ffi::OsString;
use std::path::PathBuf;

fn none(part: &str) -> Failed {
    Failed::new(format!("this build of AHL has no part «{part}»"))
}

/// serve
pub fn update(_ahl: &Install, _args: &[OsString]) -> Result<()> {
    Err(none("update"))
}

/// The AppImage the last update replaced.
pub fn replaced(_ahl: &Install) -> Option<PathBuf> {
    None
}

/// [serve]
pub fn check(_ahl: &Install, _args: &[OsString]) -> Result<()> {
    Err(none("check"))
}

/// The driver finds the graphics card, but not in AHL's sandbox.
pub fn closed(_ahl: &Install) -> Option<Lack> {
    None
}

/// backup [--without-data] FILE | restore FILE | backup asked; end: ends the world, whose place is then held.
pub fn backup(_ahl: &Install, _args: &[OsString], _end: &dyn Fn() -> Result<Ended>) -> Result<()> {
    Err(none("backup"))
}

/// Goes on with an interrupted restore.
pub fn settle(_ahl: &Install) -> Result<()> {
    Err(none("backup"))
}
