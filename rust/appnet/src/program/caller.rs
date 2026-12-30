//! The process a call came from: its descriptors, by the number of the thread that waits.

use rustix::fs::{openat, Mode, OFlags, CWD};
use rustix::io::Errno;
use rustix::process::{getpid, pidfd_getfd, pidfd_open, Pid, PidfdFlags, PidfdGetfdFlags};
use std::fs::File;
use std::io::{self, Read};
use std::os::fd::OwnedFd;

/// PIDFD_THREAD, since Linux 6.9
const THREAD: PidfdFlags = PidfdFlags::from_bits_retain(0o200);

pub enum Callers {
    /// the kernel has a descriptor for a thread
    Threads,
    /// only for a process, whose number is in /proc
    Processes(OwnedFd),
}

impl Callers {
    pub fn new() -> io::Result<Callers> {
        match pidfd_open(getpid(), THREAD) {
            Ok(_) => Ok(Callers::Threads),
            Err(_) => Callers::by_proc(),
        }
    }

    fn by_proc() -> io::Result<Callers> {
        Ok(Callers::Processes(openat(CWD, "/proc", OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC, Mode::empty())?))
    }

    pub fn needs_files(&self) -> bool {
        matches!(self, Callers::Processes(_))
    }

    /// Descriptor NUMBER of THREAD's process. Who asks looks afterwards whether the thread still waits.
    pub fn descriptor(&self, thread: u32, number: u64) -> io::Result<OwnedFd> {
        let of = |n: u32| i32::try_from(n).ok().and_then(Pid::from_raw).ok_or(Errno::SRCH);
        let process = match self {
            Callers::Threads => pidfd_open(of(thread)?, THREAD)?,
            Callers::Processes(proc) => pidfd_open(of(process_of(proc, thread)?)?, PidfdFlags::empty())?,
        };
        Ok(pidfd_getfd(process, number as i32, PidfdGetfdFlags::empty())?) // (an int: the lower half, as the kernel takes it)
    }
}

fn process_of(proc: &OwnedFd, thread: u32) -> io::Result<u32> {
    let mut text = String::new();
    File::from(openat(proc, format!("{thread}/status"), OFlags::RDONLY | OFlags::CLOEXEC, Mode::empty())?).read_to_string(&mut text)?;
    text.lines().find_map(|l| l.strip_prefix("Tgid:")).and_then(|n| n.trim().parse().ok()).ok_or(Errno::SRCH.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustix::net::sockopt::socket_cookie;
    use std::os::fd::AsRawFd;
    use std::sync::mpsc::channel;

    #[test]
    fn a_descriptor_of_another_thread() {
        let (a, _b) = std::os::unix::net::UnixStream::pair().unwrap();
        let (tell, told) = channel();
        let (end, ended) = channel::<()>();
        let t = std::thread::spawn(move || {
            tell.send(rustix::thread::gettid().as_raw_nonzero().get() as u32).unwrap();
            let _ = ended.recv();
        });
        let thread = told.recv().unwrap();
        for c in [Callers::new().unwrap(), Callers::by_proc().unwrap()] {
            let same = c.descriptor(thread, a.as_raw_fd() as u64).unwrap();
            assert_eq!(socket_cookie(&same).unwrap(), socket_cookie(&a).unwrap());
            assert!(c.descriptor(thread, 1 << 20).is_err());
        }
        drop(end);
        t.join().unwrap();
    }
}
