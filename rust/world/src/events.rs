//! What the world's init waits for: files that appear, programs that end, SIGTERM.

use base::{wait, About, Result};
use rustix::fs::inotify;
use rustix::process::{pidfd_open, Pid, PidfdFlags};
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::os::unix::process::ExitStatusExt;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

pub struct Child {
    pub process: std::process::Child,
    end: OwnedFd,
    limit: Option<Instant>,
}

pub struct End {
    /// its exit status as a shell has it: of a signal 128 more
    pub status: i32,
    /// false: it was ended at its limit
    pub in_time: bool,
}

impl Child {
    pub fn start(mut c: Command, limit: Option<Duration>) -> Result<Child> {
        let process = c.spawn().about(c.get_program().to_string_lossy())?;
        let end = pidfd_open(Pid::from_child(&process), PidfdFlags::empty()).about("a pidfd")?;
        Ok(Child { process, end, limit: limit.map(|l| Instant::now() + l) })
    }

    /// Its end; none: it runs.
    pub fn ended(&mut self) -> Option<End> {
        let status = |s: std::process::ExitStatus| s.code().unwrap_or(128 + s.signal().unwrap_or(0));
        if let Ok(Some(s)) = self.process.try_wait() {
            return Some(End { status: status(s), in_time: true });
        }
        if self.limit.is_none_or(|l| Instant::now() < l) {
            return None;
        }
        let _ = self.process.kill();
        let _ = self.process.wait();
        Some(End { status: 124, in_time: false }) // (as timeout says it)
    }

    pub fn terminate(&self) {
        let _ = rustix::process::pidfd_send_signal(&self.end, rustix::process::Signal::TERM);
    }
}

pub struct Events {
    files: Option<OwnedFd>,
    term: UnixStream,
}

impl Events {
    pub fn new() -> Result<Events> {
        let (term, write) = UnixStream::pair().about("a socket pair")?;
        term.set_nonblocking(true).about("a socket pair")?;
        // (a handler, not «ignored»: the programs started here have the default again)
        signal_hook::low_level::pipe::register(signal_hook::consts::SIGTERM, write).about("SIGTERM")?;
        let files = inotify::init(inotify::CreateFlags::CLOEXEC | inotify::CreateFlags::NONBLOCK).about("inotify")?;
        Ok(Events { files: Some(files), term })
    }

    /// From here on a file that appears in DIR ends a wait.
    pub fn look_in(&self, dir: &Path) -> Result<()> {
        let Some(files) = &self.files else { return Ok(()) };
        inotify::add_watch(files, dir, inotify::WatchFlags::CREATE | inotify::WatchFlags::MOVED_TO).about(dir.display())?;
        Ok(())
    }

    /// No file is waited for from here on: a user has 128 inotify instances, which the desktop and the broker need too.
    pub fn no_more_files(&mut self) {
        self.files = None;
    }

    /// Until a file appeared, one of CHILDREN ended or is at its limit, SIGTERM came or it is UNTIL: the caller looks what it was. true: SIGTERM.
    pub fn wait<'a>(&self, children: impl Iterator<Item = &'a Child>, until: Option<Instant>) -> Result<bool> {
        let mut fds: Vec<BorrowedFd> = vec![self.term.as_fd()];
        fds.extend(self.files.as_ref().map(OwnedFd::as_fd));
        let mut end = until;
        for c in children {
            fds.push(c.end.as_fd());
            end = end.into_iter().chain(c.limit).min();
        }
        let ready = wait::any(&fds, end).about("waiting")?;
        let mut events = [0u8; 4096];
        while self.files.as_ref().is_some_and(|f| rustix::io::read(f, &mut events[..]).is_ok_and(|n| n > 0)) {}
        Ok(ready[0].input)
    }
}
