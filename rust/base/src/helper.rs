//! How a helper of a HAL starts: ahl_NAME FD ARG... PROGRAM ARG... makes a socket pair and goes on as PROGRAM (the HAL in its sandbox), which
//! finds its end at FD, so that who started the helper has the HAL's process; beside it the helper itself serves the other end and ends
//! with the HAL.

use crate::{About, Failed, Result};
use rustix::io::{fcntl_dupfd_cloexec, fcntl_setfd, FdFlags};
use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
use rustix::process::{getppid, set_parent_process_death_signal, Signal};
use std::ffi::OsString;
use std::os::fd::{AsFd, AsRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::process::{Command, Stdio};

/// What a helper was started for.
pub enum Role {
    /// without arguments: to say what the desktop has
    Asked,
    /// beside the HAL: its end of the socket pair, and the arguments before PROGRAM
    Serving(OwnedFd, Vec<OsString>),
}

/// The Role of a helper that is started as NAME [FD OWN... PROGRAM ARG...], OWN: that many arguments. The start beside a HAL goes on as PROGRAM and
/// returns only if it cannot.
pub fn role(own: usize) -> Result<Role> {
    if let Some((hal, own)) = served()? {
        return Ok(Role::Serving(hal, own));
    }
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    if args.is_empty() {
        return Ok(Role::Asked);
    }
    let usage = || Failed { status: 2, text: "usage: [FD ... PROGRAM ARG...]".into() };
    let fd = args[0].to_str().and_then(|f| f.parse().ok()).ok_or_else(usage)?;
    let (own, program) = args[1..].split_at_checked(own).ok_or_else(usage)?;
    start(fd, own, program)?;
    Err(usage())
}

/// By this first argument the helper knows that it is the one that serves; then: the process of the HAL, and what start() was given.
const SERVE: &str = "--serve";

/// Goes on as PROGRAM (its name, its arguments); returns only if it cannot. OWN: arguments for the helper itself, which served() returns.
pub fn start(fd: i32, own: &[OsString], program: &[OsString]) -> Result<()> {
    let (Some((name, args)), true) = (program.split_first(), fd > 2) else { return Err(Failed::new("usage: FD PROGRAM ARG...")) };
    let (serve, hal) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket pair")?;
    // (the whole program anew, with its end as its standard input: a copy of this process would need unsafe code)
    let mut me = Command::new(std::env::current_exe().about("this program")?);
    me.arg(SERVE).arg(std::process::id().to_string()).args(own).stdin(Stdio::from(serve));
    me.spawn().about("the helper beside the HAL")?;
    let hal = fcntl_dupfd_cloexec(&hal, fd).about("the HAL's descriptor")?;
    if hal.as_raw_fd() != fd {
        return Err(Failed::new(format!("descriptor {fd} is not free")));
    }
    fcntl_setfd(&hal, FdFlags::empty()).about("the HAL's descriptor")?;
    let e = Command::new(name).args(args).exec();
    Err(Failed { status: 127, text: format!("{}: {e}", name.to_string_lossy()) })
}

/// In the helper that serves: its end of the socket pair and OWN of start(); none: this is the first start.
pub fn served() -> Result<Option<(OwnedFd, Vec<OsString>)>> {
    let mut args = std::env::args_os().skip(1);
    if args.next().is_none_or(|a| a != SERVE) {
        return Ok(None);
    }
    let hal = args.next().and_then(|p| p.to_str()?.parse::<i32>().ok());
    set_parent_process_death_signal(Some(Signal::KILL)).about("the end with the HAL")?;
    if hal.is_none() || getppid().map(|p| p.as_raw_nonzero().get()) != hal {
        return Err(Failed::new("the HAL has ended")); // before the signal was set
    }
    let end = std::io::stdin().as_fd().try_clone_to_owned().about("the socket")?;
    Ok(Some((end, args.collect())))
}
