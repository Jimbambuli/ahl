//! Waiting without a clock: the kernel says when a descriptor has something, a file appears or a process ends. AHL's programs have one
//! thread that waits here for all they serve and owns their state (rust/README.md).

use rustix::event::{poll, PollFd, PollFlags, Timespec};
use rustix::fs::inotify;
use rustix::io::Errno;
use std::io;
use std::os::fd::AsFd;
use std::os::fd::{BorrowedFd, OwnedFd};
use std::path::Path;
use std::time::{Duration, Instant};

/// What happened to a descriptor.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Ready {
    /// something to read, or its other end is closed: a read tells
    pub input: bool,
    /// its other end is closed or it has an error; there may still be something to read
    pub closed: bool,
}

/// Until one of FDS has something or END comes: what each has, in their order.
pub fn any(fds: &[BorrowedFd], end: Option<Instant>) -> io::Result<Vec<Ready>> {
    let mut polled: Vec<PollFd> = fds.iter().map(|f| PollFd::from_borrowed_fd(*f, PollFlags::IN)).collect();
    loop {
        let left = end.map(|e| e.saturating_duration_since(Instant::now()));
        let left = left.map(|l| Timespec { tv_sec: l.as_secs() as i64, tv_nsec: l.subsec_nanos().into() });
        match poll(&mut polled, left.as_ref()) {
            Err(Errno::INTR) => continue,
            Err(e) => return Err(e.into()),
            Ok(_) => break,
        }
    }
    let ready = |p: &PollFd| {
        let r = p.revents();
        let closed = r.intersects(PollFlags::HUP | PollFlags::ERR | PollFlags::NVAL);
        Ready { input: r.contains(PollFlags::IN) || closed, closed }
    };
    Ok(polled.iter().map(ready).collect())
}

#[derive(PartialEq, Eq, Debug)]
pub enum Came {
    /// the first of the paths that is there
    There(usize),
    /// the process ended before
    Ended,
    TooLate,
}

/// Until one of PATHS is there, whose directories exist, the process of the pidfd PROCESS ends or LIMIT is over.
pub fn until_there(paths: &[&Path], process: Option<&OwnedFd>, limit: Duration) -> io::Result<Came> {
    let end = Instant::now() + limit;
    let watch = inotify::init(inotify::CreateFlags::CLOEXEC | inotify::CreateFlags::NONBLOCK)?;
    for p in paths {
        let dir = p.parent().unwrap_or(Path::new("/"));
        inotify::add_watch(&watch, dir, inotify::WatchFlags::CREATE | inotify::WatchFlags::MOVED_TO)?;
    }
    let mut ended = false;
    loop {
        // (the watch is there first: what appears from here on is not missed)
        if let Some(i) = paths.iter().position(|p| p.exists()) {
            return Ok(Came::There(i));
        }
        if ended {
            return Ok(Came::Ended);
        }
        if Instant::now() >= end {
            return Ok(Came::TooLate);
        }
        let fds: Vec<BorrowedFd> = std::iter::once(watch.as_fd()).chain(process.map(|p| p.as_fd())).collect();
        ended = any(&fds, Some(end))?.get(1).is_some_and(|p| p.input);
        let mut events = [0u8; 4096];
        while rustix::io::read(&watch, &mut events[..]).is_ok_and(|n| n > 0) {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::process::{pidfd_open, Pid, PidfdFlags};

    #[test]
    fn a_file_a_process_the_time() {
        let at = std::env::temp_dir().join(format!("ahl-wait-{}", std::process::id()));
        std::fs::create_dir(&at).unwrap();
        let (file, none) = (at.join("file"), at.join("none"));
        let later = file.clone();
        let maker = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            std::fs::write(later, "").unwrap();
        });
        let long = Duration::from_secs(20);
        assert_eq!(until_there(&[&none, &file], None, long).unwrap(), Came::There(1));
        maker.join().unwrap();
        let mut child = std::process::Command::new("true").spawn().unwrap();
        let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).unwrap();
        assert_eq!(until_there(&[&none], Some(&process), long).unwrap(), Came::Ended);
        child.wait().unwrap();
        assert_eq!(until_there(&[&none], None, Duration::from_millis(20)).unwrap(), Came::TooLate);
        std::fs::remove_dir_all(at).unwrap();
    }
}
