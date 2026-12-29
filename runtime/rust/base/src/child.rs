//! A program that is waited for: its end is a descriptor, its time has a limit, and what stops its caller stops it.

use crate::{wait, About, Result};
use rustix::process::{pidfd_open, pidfd_send_signal, Pid, PidfdFlags, Signal};
use std::io::Read;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::process::ExitStatusExt;
use std::process::{Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

/// More than this a program that is asked does not say.
const LONGEST: usize = 1 << 20;

pub struct Child {
    pub process: std::process::Child,
    end: OwnedFd,
}

/// Readable once it ended.
impl AsFd for Child {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.end.as_fd()
    }
}

impl Child {
    pub fn start(c: &mut Command) -> Result<Child> {
        let process = c.spawn().about(c.get_program().to_string_lossy())?;
        let end = pidfd_open(Pid::from_child(&process), PidfdFlags::empty()).about("a pidfd")?;
        Ok(Child { process, end })
    }

    /// Its exit status as a shell has it (of a signal 128 more); none: it runs.
    pub fn ended(&mut self) -> Option<i32> {
        self.process.try_wait().ok().flatten().map(status)
    }

    pub fn signal(&self, signal: Signal) {
        let _ = pidfd_send_signal(&self.end, signal);
    }

    /// Ends it at once and waits for that.
    pub fn kill(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }

    pub fn wait(&mut self) -> Result<i32> {
        Ok(status(self.process.wait().about("a program's end")?))
    }
}

fn status(s: ExitStatus) -> i32 {
    s.code().unwrap_or(128 + s.signal().unwrap_or(0))
}

#[derive(PartialEq, Eq, Debug)]
pub enum Ended {
    Status(i32),
    /// ended here: its time was over
    TooLate,
    /// ended here: STOP has something
    Stopped,
}

/// What C says on its standard output until it ends, LIMIT is over or STOP has something to read.
pub fn output(c: &mut Command, limit: Duration, stop: Option<BorrowedFd>) -> Result<(Ended, Vec<u8>)> {
    let end = Instant::now() + limit;
    let mut child = Child::start(c.stdin(Stdio::null()).stdout(Stdio::piped()))?;
    let mut said = Vec::new();
    let mut from = child.process.stdout.take();
    let how = loop {
        let mut fds = vec![child.as_fd()];
        fds.extend(stop);
        fds.extend(from.as_ref().map(|f| f.as_fd()));
        let ready = wait::any(&fds, Some(end)).about("waiting for a program")?;
        if stop.is_some() && ready[1].input {
            break Ended::Stopped;
        }
        if from.is_some() && ready[ready.len() - 1].input && !more(&mut from, &mut said) {
            from = None;
        } else if ready[0].input {
            // (what it left in the pipe; a program of its own may still hold the other end)
            while from.as_ref().is_some_and(|f| wait::any(&[f.as_fd()], Some(Instant::now())).is_ok_and(|r| r[0].input)) && more(&mut from, &mut said) {}
            return Ok((Ended::Status(child.wait()?), said));
        } else if Instant::now() >= end {
            break Ended::TooLate;
        }
    };
    child.kill();
    Ok((how, said))
}

/// Reads once; false: that was all, or too much.
fn more(from: &mut Option<impl Read>, said: &mut Vec<u8>) -> bool {
    let mut buffer = [0; 4096];
    match from.as_mut().map(|f| f.read(&mut buffer)) {
        Some(Ok(n @ 1..)) if said.len() + n <= LONGEST => {
            said.extend_from_slice(&buffer[..n]);
            true
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_it_says_its_status_its_time() {
        let sh = |script: &str, ms, stop| output(Command::new("sh").args(["-c", script]), Duration::from_millis(ms), stop).unwrap();
        assert_eq!(sh("echo a; echo b; exit 3", 20000, None), (Ended::Status(3), b"a\nb\n".to_vec()));
        assert_eq!(sh("kill -TERM $$", 20000, None).0, Ended::Status(143));
        assert_eq!(sh("echo a; exec sleep 30", 200, None), (Ended::TooLate, b"a\n".to_vec()));
        assert_eq!(sh("sleep 3 & echo a", 20000, None).1, b"a\n");
        assert_eq!(sh("exec >&-; sleep 0.1; exit 4", 20000, None).0, Ended::Status(4));
        let (a, b) = std::os::unix::net::UnixStream::pair().unwrap();
        drop(b);
        assert_eq!(sh("exec sleep 30", 20000, Some(a.as_fd())).0, Ended::Stopped);
    }
}
