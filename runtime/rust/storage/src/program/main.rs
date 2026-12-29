//! storage SOCK: the shared storage's FUSE mounts, one per app sandbox, in front of MediaProvider's one FUSE session. A device's kernel names the
//! calling app by its uid; here every process has the desktop user's, so whose a request is comes from the mount it was made at, and at the
//! mount of the system's packages, which share a sandbox, from the calling process the kernel names. MediaProvider decides; this carries.
//!
//! SOCK (SEQPACKET; the world's processes outside the apps' sandboxes only) takes the messages of the library beside this: the session's
//! descriptor (the broker's vold stand-in), a mount's (storagemount), a process and its uid (the broker).
//!
//! One thread waits for the mounts, the session and the messages and owns all state (server, relay); threads that know a file and nothing else
//! read and write (data). Nothing may wait for ever: a process in a FUSE call does not even die before the call is answered. A killed one's calls
//! are answered at once, any other's after 30 s, whatever MediaProvider does. A second process ends this one if it does not answer (stopped,
//! deadlocked): the kernel then ends the mounts and every call at them.

#![forbid(unsafe_code)]

mod callers;
mod data;
mod fuse;
mod hold;
mod mount;
mod names;
mod proc;
mod relay;
mod server;
mod session;

use base::{wait, About, Failed, Result};
use rustix::net::{send, socketpair, AddressFamily, SendFlags, SocketFlags, SocketType};
use rustix::process::{getppid, set_parent_process_death_signal, setsid, Signal};
use std::ffi::OsString;
use std::io::Write;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::process::ExitStatusExt;
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};
use std::time::{Duration, Instant};

/// By this first argument the program knows that it is the one that serves; then: the number of the one that watches it, the socket.
const SERVE: &str = "--serve";
const ASK: Duration = Duration::from_secs(1);
const STOPPED: Duration = Duration::from_secs(5);
const DEAF: Duration = Duration::from_secs(60);

/// One line of the log (which may be full: no reason to end).
pub fn say(text: impl std::fmt::Display) {
    let _ = writeln!(std::io::stderr(), "storage: {text}");
}

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let result = match &args[..] {
        [serve, watcher, sock] if serve == SERVE => serve_for(watcher).and_then(|end| server::run(Path::new(sock), end)),
        [sock] => watch(sock),
        _ => {
            eprintln!("usage: storage SOCK");
            return ExitCode::from(2);
        }
    };
    let Err(e) = result;
    say(e.text);
    ExitCode::from(e.status)
}

/// Starts the one that serves, asks it every second, and ends it if it does not answer.
fn watch(sock: &OsString) -> Result<std::convert::Infallible> {
    let (ours, its) = socketpair(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).about("a socket pair")?;
    // (the whole program anew: a copy of this process would need unsafe code)
    let mut me = Command::new(std::env::current_exe().about("this program")?);
    me.arg(SERVE).arg(std::process::id().to_string()).arg(sock).stdin(Stdio::from(its));
    let mut child = me.spawn().about("the program that serves")?;
    drop(me);
    let pid = child.id() as i32;
    let process = proc::pidfd(pid).about("the program that serves")?;
    let (mut heard, mut ask) = (Instant::now(), Instant::now());
    loop {
        if ask <= Instant::now() {
            ask = Instant::now() + ASK;
            let _ = send(&ours, &[0], SendFlags::NOSIGNAL | SendFlags::DONTWAIT);
        }
        let ready = wait::any(&[process.as_fd(), ours.as_fd()], Some(ask)).about("waiting")?;
        if ready[0].input {
            let status = child.wait().about("the program that serves")?;
            return Err(Failed::new(match (status.signal(), status.code()) {
                (Some(s), _) => format!("ended (signal {s})"),
                (_, c) => format!("ended (exit {})", c.unwrap_or(-1)),
            }));
        }
        if ready[1].input && rustix::io::read(&ours, &mut [0u8; 64]).is_ok_and(|n| n > 0) {
            heard = Instant::now();
        }
        let (quiet, stopped) = (heard.elapsed(), proc::is_stopped(pid));
        if quiet > DEAF || (quiet > STOPPED && stopped) {
            say(format!("{} for {} s: ended, so that no call waits for ever", if stopped { "stopped" } else { "no answer" }, quiet.as_secs()));
            let _ = child.kill();
        }
    }
}

/// In the one that serves: its end of the socket pair.
fn serve_for(watcher: &OsString) -> Result<OwnedFd> {
    set_parent_process_death_signal(Some(Signal::KILL)).about("the end with the watcher")?;
    if getppid().map(|p| p.as_raw_nonzero().to_string()) != watcher.to_str().map(str::to_owned) {
        return Err(Failed::new("the watcher has ended")); // before the signal was set
    }
    setsid().about("a session")?; // no signal to a terminal's job stops both
    std::io::stdin().as_fd().try_clone_to_owned().about("the watcher's socket")
}
