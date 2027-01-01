//! The status file: a line for each thing that happens, written by AHL's start, the broker and the backup. A file that grows, read to its end
//! whenever the kernel says it did. What of it is no message for the window is left out.

use base::{About, Result};
use rustix::fs::inotify;
use std::fs::File;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::fs::FileExt;

#[derive(Debug, PartialEq)]
pub enum Status {
    /// `app`: the world serves, the app is started now
    App,
    /// `done`: the app's first window is there, or none comes while the desktop is idle
    Done,
    /// `error`: a start failed, and the desktop shows no notifications
    Error,
    /// `percent N`: how much of a backup or restore is done
    Percent(f32),
}

impl Status {
    /// None: a line that changes nothing here (`start`, the steps, which times.rs counts, a later AHL's).
    pub fn read(line: &str) -> Option<Status> {
        let (word, rest) = line.split_once(' ').unwrap_or((line, ""));
        Some(match (word, rest) {
            ("done", "") => Status::Done,
            ("app", "") => Status::App,
            ("error", "") => Status::Error,
            ("percent", _) => Status::Percent(rest.parse().ok().filter(|p: &u8| *p <= 100).map(|p| f32::from(p) / 100.0)?),
            _ => return None,
        })
    }
}

/// What is to be seen.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Shown {
    /// the logo in motion, and a bar: how much of a backup or restore is done; a start's is in times.rs
    Going { share: f32 },
    /// a mark that it failed; to be closed
    Failed,
    /// it is done: the window goes
    Gone,
}

impl Shown {
    pub const BEGIN: Shown = Shown::Going { share: 0.0 };

    pub fn after(self, status: Status) -> Shown {
        let Shown::Going { share: before } = self else { return self };
        match status {
            Status::Done => Shown::Gone,
            Status::Error => Shown::Failed,
            Status::App => self,
            Status::Percent(share) => Shown::Going { share: share.max(before) },
        }
    }
}

/// What a line may have, more than any status has.
const LONGEST: usize = 64 << 10;

pub struct StatusFile {
    file: File,
    grew: OwnedFd,
    read: u64,
    /// the begin of a line whose end is not written yet
    begun: Vec<u8>,
}

impl StatusFile {
    /// The standard input, from the file's beginning.
    pub fn of_input() -> Result<StatusFile> {
        StatusFile::new(std::io::stdin().as_fd().try_clone_to_owned().about("the status file")?.into())
    }

    fn new(file: File) -> Result<StatusFile> {
        use std::os::fd::AsRawFd;
        let grew = inotify::init(inotify::CreateFlags::CLOEXEC | inotify::CreateFlags::NONBLOCK).about("inotify")?;
        // (the open file itself: its name may be another start's by now)
        inotify::add_watch(&grew, format!("/proc/self/fd/{}", file.as_raw_fd()), inotify::WatchFlags::MODIFY).about("the status file")?;
        Ok(StatusFile { file, grew, read: 0, begun: vec![] })
    }

    /// The whole lines since the last call.
    pub fn lines(&mut self) -> Result<Vec<String>> {
        let mut buffer = [0; 4096];
        while rustix::io::read(&self.grew, &mut buffer[..]).is_ok_and(|n| n > 0) {}
        let mut lines = vec![];
        loop {
            let n = self.file.read_at(&mut buffer, self.read).about("the status file")?;
            if n == 0 {
                return Ok(lines);
            }
            self.read += n as u64;
            for part in buffer[..n].split_inclusive(|b| *b == b'\n') {
                self.begun.extend_from_slice(part);
                if part.ends_with(b"\n") {
                    let line = std::mem::take(&mut self.begun);
                    lines.push(String::from_utf8_lossy(&line[..line.len() - 1]).into_owned());
                }
            }
            self.begun.truncate(LONGEST);
        }
    }
}

/// Something to read here: the file grew.
impl AsFd for StatusFile {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.grew.as_fd()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn lines_that_are_messages() {
        for (line, want) in [
            ("services 3 64 power", None),
            ("appstep 2 3 app sandbox", None),
            ("percent 100", Some(Status::Percent(1.0))),
            ("app", Some(Status::App)),
            ("error", Some(Status::Error)),
            ("done", Some(Status::Done)),
            ("start", None),
            ("first", None),
            ("app Hello", None),
            ("", None),
            ("done now", None),
            ("percent 101", None),
            ("percent -1", None),
            ("else", None),
        ] {
            assert_eq!(Status::read(line), want, "{line}");
        }
    }

    #[test]
    fn a_start() {
        let after = |lines: &[&str]| lines.iter().filter_map(|l| Status::read(l)).fold(Shown::BEGIN, Shown::after);
        assert_eq!(after(&["start", "services 3 5 c", "app", "app Hello"]), Shown::BEGIN);
        assert_eq!(after(&["backup", "percent 40", "percent 30"]), Shown::Going { share: 0.4 });
        assert_eq!((after(&["error", "done"]), after(&["done", "error"])), (Shown::Failed, Shown::Gone));
    }

    #[test]
    fn a_file_that_grows() {
        let at = std::env::temp_dir().join(format!("ahl-status-{}", std::process::id()));
        let mut to = File::create(&at).unwrap();
        to.write_all(b"start\nservi").unwrap();
        let mut from = StatusFile::new(File::open(&at).unwrap()).unwrap();
        std::fs::remove_file(&at).unwrap();
        assert_eq!(from.lines().unwrap(), ["start"]);
        let ready = |f: &StatusFile| base::wait::any(&[f.as_fd()], Some(std::time::Instant::now())).unwrap()[0].input;
        assert!(!ready(&from));
        to.write_all(b"ces 1 2 a\xff\napp\n").unwrap();
        assert!(ready(&from));
        assert_eq!(from.lines().unwrap(), ["services 1 2 a\u{fffd}", "app"]);
        assert!(!ready(&from));
        to.write_all(&vec![b'x'; 3 * LONGEST]).unwrap();
        assert!(from.lines().unwrap().is_empty() && from.begun.len() <= LONGEST);
        to.write_all(b"\ndone\n").unwrap();
        assert_eq!(from.lines().unwrap().last().unwrap(), "done");
    }
}
