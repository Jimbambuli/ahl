//! Signals as something to read (wait::any): what they ended by themselves the program now ends in its own order.

use crate::{About, Result};
use rustix::process::Signal;
use std::os::unix::net::UnixStream;

/// Has something to read once one of SIGNALS came; the programs started here have the default again.
pub fn arrive(signals: &[Signal]) -> Result<UnixStream> {
    let (come, write) = UnixStream::pair().about("a socket pair")?;
    come.set_nonblocking(true).about("a socket pair")?;
    for s in signals {
        signal_hook::low_level::pipe::register(s.as_raw(), write.try_clone().about("a socket pair")?).about("a signal")?;
    }
    Ok(come)
}
