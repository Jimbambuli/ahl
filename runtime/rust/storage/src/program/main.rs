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
const ASK: Duration = Duration::from_secs(5);
const CHECK: Duration = Duration::from_secs(1);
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

/// Starts the one that serves, asks it every 5 s, and ends it if it does not answer.
fn watch(sock: &OsString) -> Result<std::convert::Infallible> {
    let (ours, its) = socketpair(AddressFamily::UNIX, SocketType::STREAM, SocketFlags::CLOEXEC, None).about("a socket pair")?;
    // (the whole program anew: a copy of this process would need unsafe code)
    let mut me = Command::new(std::env::current_exe().about("this program")?);
    me.arg(SERVE).arg(std::process::id().to_string()).arg(sock).stdin(Stdio::from(its));
    let mut child = me.spawn().about("the program that serves")?;
    drop(me);
    let pid = child.id() as i32;
    let process = proc::pidfd(pid).about("the program that serves")?;
    let mut health = Health::new(Instant::now());
    loop {
        if health.should_ask(Instant::now()) {
            let _ = send(&ours, &[0], SendFlags::NOSIGNAL | SendFlags::DONTWAIT);
        }
        let ready = wait::any(&[process.as_fd(), ours.as_fd()], Some(health.ask)).about("waiting")?;
        if ready[0].input {
            let status = child.wait().about("the program that serves")?;
            return Err(Failed::new(match (status.signal(), status.code()) {
                (Some(s), _) => format!("ended (signal {s})"),
                (_, c) => format!("ended (exit {})", c.unwrap_or(-1)),
            }));
        }
        if ready[1].input && rustix::io::read(&ours, &mut [0u8; 64]).is_ok_and(|n| n > 0) {
            health.replied(Instant::now());
        }
        let quiet = Instant::now().saturating_duration_since(health.heard);
        let stopped = quiet > STOPPED && proc::is_stopped(pid);
        if quiet > DEAF || stopped {
            say(format!("{} for {} s: ended, so that no call waits for ever", if stopped { "stopped" } else { "no answer" }, quiet.as_secs()));
            let _ = child.kill();
        }
    }
}

struct Health {
    heard: Instant,
    ask: Instant,
    waiting: bool,
}

impl Health {
    fn new(now: Instant) -> Health {
        Health { heard: now, ask: now + ASK, waiting: false }
    }

    /// True when a new ping is due; once sent, polls at CHECK until a reply arrives.
    fn should_ask(&mut self, now: Instant) -> bool {
        if self.ask > now {
            return false;
        }
        let send_now = !self.waiting;
        self.waiting = true;
        self.ask = now + CHECK;
        send_now
    }

    fn replied(&mut self, now: Instant) {
        self.heard = now;
        self.waiting = false;
        self.ask = now + ASK;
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn health_backs_off_when_healthy_and_checks_when_waiting() {
        let t0 = Instant::now();
        let mut h = Health::new(t0);
        assert!(!h.should_ask(t0));
        assert_eq!(h.ask, t0 + ASK);
        // Due at ASK: sends one ping, then polls at CHECK without resending.
        assert!(h.should_ask(t0 + ASK));
        assert!(h.waiting);
        assert_eq!(h.ask, t0 + ASK + CHECK);
        assert!(!h.should_ask(t0 + ASK + CHECK));
        assert_eq!(h.ask, t0 + ASK + 2 * CHECK);
        // Reply resets the interval to ASK.
        let t_reply = t0 + ASK + CHECK + Duration::from_millis(50);
        h.replied(t_reply);
        assert!(!h.waiting);
        assert_eq!(h.ask, t_reply + ASK);
        assert!(!h.should_ask(t_reply + Duration::from_secs(1)));
    }
}
