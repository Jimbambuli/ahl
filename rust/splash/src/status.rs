//! The status file: a line for each thing that happens, written by AHL's start, the broker and the backup. A file that grows, read to its end
//! whenever the kernel says it did. Its lines are other programs' (an app's name is in them): what is no message is left out.

use base::{About, Result};
use rustix::fs::inotify;
use std::fs::File;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::fs::FileExt;

#[derive(Debug, PartialEq, Eq)]
pub enum Status {
    /// `start`: the world starts, its broker first
    Start,
    /// `services I N NAME`: the world's step
    Services(Step),
    /// `app`: the world serves
    Serves,
    /// `app LABEL`: this app starts
    App(String),
    /// `appstep I N NAME`: the app's step (task, sandbox, process)
    AppStep(Step),
    /// `done`: the app's first window is there, or none comes while the desktop is idle
    Done,
    /// `first`: AHL's first start
    First,
    /// `error TEXT`: the start failed
    Error(String),
    /// `need KEY [VALUE]`: the system lacks what AHL needs, by the key of its text
    Need { key: String, value: String },
    /// `removed FILE`: AHL is removed, its FILE is left
    Removed(String),
    /// `backup`: the backup is written
    Backup,
    /// `restore`: it is read
    Restore,
    /// `percent N`: how much of it is done
    Percent(u8),
}

/// Step AT (from 1) of OF.
#[derive(Debug, PartialEq, Eq)]
pub struct Step {
    pub at: u32,
    pub of: u32,
    pub name: String,
}

impl Status {
    pub fn read(line: &str) -> Option<Status> {
        // (a label shows no control characters)
        let line: String = line.chars().filter(|c| !c.is_control()).collect();
        let (word, rest) = line.split_once(' ').unwrap_or((&line, ""));
        let text = || (!rest.is_empty()).then(|| rest.to_owned());
        Some(match (word, rest) {
            ("start", "") => Status::Start,
            ("app", "") => Status::Serves,
            ("done", "") => Status::Done,
            ("first", "") => Status::First,
            ("backup", "") => Status::Backup,
            ("restore", "") => Status::Restore,
            ("app", _) => Status::App(text()?),
            ("error", _) => Status::Error(text()?),
            ("removed", _) => Status::Removed(text()?),
            ("services", _) => Status::Services(Step::read(rest)?),
            ("appstep", _) => Status::AppStep(Step::read(rest)?),
            ("percent", _) => Status::Percent(rest.parse().ok().filter(|p| *p <= 100)?),
            ("need", _) => {
                let (key, value) = rest.split_once(' ').unwrap_or((rest, ""));
                Status::Need { key: key.to_owned(), value: value.to_owned() }
            }
            _ => return None,
        })
    }
}

impl Step {
    fn read(text: &str) -> Option<Step> {
        let mut parts = text.splitn(3, ' ');
        let mut number = || parts.next()?.parse::<u32>().ok();
        let (at, of) = (number()?, number()?);
        (1..=of).contains(&at).then(|| Step { at, of, name: parts.next().unwrap_or_default().to_owned() })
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
        let step = |at, of, name: &str| Step { at, of, name: name.into() };
        for (line, want) in [
            ("start", Some(Status::Start)),
            ("services 3 64 power", Some(Status::Services(step(3, 64, "power")))),
            ("appstep 2 3 app sandbox", Some(Status::AppStep(step(2, 3, "app sandbox")))),
            ("app", Some(Status::Serves)),
            ("app Mein  Spiel", Some(Status::App("Mein  Spiel".into()))),
            ("app a\u{7}\u{0}b", Some(Status::App("ab".into()))),
            ("error no, sorry", Some(Status::Error("no, sorry".into()))),
            ("need glibc 2.39", Some(Status::Need { key: "glibc".into(), value: "2.39".into() })),
            ("need allow", Some(Status::Need { key: "allow".into(), value: String::new() })),
            ("percent 100", Some(Status::Percent(100))),
            ("done", Some(Status::Done)),
            ("", None),
            ("done now", None),
            ("error", None),
            ("percent 101", None),
            ("percent -1", None),
            ("services 0 4 a", None),
            ("services 5 4 a", None),
            ("services 1", None),
            ("services 99999999999 4 a", None),
            ("else", None),
        ] {
            assert_eq!(Status::read(line), want, "{line}");
        }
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
