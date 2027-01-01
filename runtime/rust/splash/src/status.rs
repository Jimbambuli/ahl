//! The status file: a line for each thing that happens, written by AHL's start, the broker and the backup. A file that grows, read to its end
//! whenever the kernel says it did. What of it is no message for the window is left out.

use base::{About, Result};
use rustix::fs::inotify;
use std::fs::File;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::fs::FileExt;
use std::time::Duration;

#[derive(Debug, PartialEq)]
pub enum Status {
    /// `services I N NAME`: the world's step
    Services(f32),
    /// `app`: the world serves, the app is started now
    App,
    /// `appstep I N NAME`: the app's step (task, sandbox, process)
    AppStep(f32),
    /// `done`: the app's first window is there, or none comes while the desktop is idle
    Done,
    /// `error`: a start failed, and the desktop shows no notifications
    Error,
    /// `percent N`: how much of a backup or restore is done
    Percent(f32),
}

impl Status {
    /// None: a line that changes nothing here (`start`, `first`, `app LABEL`, a later AHL's).
    pub fn read(line: &str) -> Option<Status> {
        let (word, rest) = line.split_once(' ').unwrap_or((line, ""));
        Some(match (word, rest) {
            ("done", "") => Status::Done,
            ("app", "") => Status::App,
            ("error", "") => Status::Error,
            ("services", _) => Status::Services(step(rest)?),
            ("appstep", _) => Status::AppStep(step(rest)?),
            ("percent", _) => Status::Percent(rest.parse().ok().filter(|p: &u8| *p <= 100).map(|p| f32::from(p) / 100.0)?),
            _ => return None,
        })
    }
}

/// How much was done before the step I (from 1) of N.
fn step(text: &str) -> Option<f32> {
    let mut numbers = text.split(' ').map(|n| n.parse::<u16>().ok());
    let (at, of) = (numbers.next()??, numbers.next()??);
    (1..=of).contains(&at).then(|| f32::from(at - 1) / f32::from(of))
}

/// What is to be seen.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Shown {
    /// the logo in motion, and a bar: SHARE is done, and until the next message it may creep towards UNTIL
    Going { share: f32, until: f32 },
    /// a mark that it failed; to be closed
    Failed,
    /// it is done: the window goes
    Gone,
}

/// The bar's parts, as a start takes its time: until the first service, which tells nothing, to SERVICES; the services to APP; the app's start the rest.
const SERVICES: f32 = 0.3;
const APP: f32 = 0.8;
/// How long it creeps through most of a part that tells nothing.
const CREEP: Duration = Duration::from_millis(1500);

impl Shown {
    pub const BEGIN: Shown = Shown::Going { share: 0.0, until: SERVICES };

    /// How full the bar is, SINCE the last message.
    pub fn level(self, since: Duration) -> f32 {
        let Shown::Going { share, until } = self else { return 1.0 };
        share + (until - share) * (1.0 - (-since.as_secs_f32() / CREEP.as_secs_f32()).exp())
    }

    pub fn after(self, status: Status) -> Shown {
        let Shown::Going { share: before, .. } = self else { return self };
        // (steps run beside each other: the bar never goes back)
        let going = |share: f32, until: f32| Shown::Going { share: share.max(before), until: until.max(before) };
        match status {
            Status::Done => Shown::Gone,
            Status::Error => Shown::Failed,
            Status::App => going(APP, 1.0),
            Status::Services(share) => going(SERVICES + share * (APP - SERVICES), SERVICES + share * (APP - SERVICES)),
            Status::AppStep(share) => going(APP + share * (1.0 - APP), 1.0),
            Status::Percent(share) => going(share, share),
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
            ("services 3 64 power", Some(Status::Services(2.0 / 64.0))),
            ("appstep 2 3 app sandbox", Some(Status::AppStep(1.0 / 3.0))),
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
    fn a_start() {
        let after = |lines: &[&str]| lines.iter().filter_map(|l| Status::read(l)).fold(Shown::BEGIN, Shown::after);
        assert_eq!(Shown::BEGIN, Shown::Going { share: 0.0, until: 0.3 });
        let share = |lines: &[&str]| (after(lines).level(Duration::ZERO) * 1000.0).round();
        assert_eq!(share(&["start", "first", "services 3 5 c", "services 2 5 b"]), 500.0);
        assert_eq!(share(&["services 3 5 c", "app", "app Hello", "appstep 2 4 task", "services 5 5 d"]), 850.0);
        assert_eq!(share(&["backup", "percent 40"]), 400.0);
        // it creeps where nothing is told, and not where each step is
        let (begun, app, step) = (after(&["start"]), after(&["app"]), after(&["services 3 5 c"]));
        let at = |s: Shown, ms| s.level(Duration::from_millis(ms));
        assert!(at(begun, 500) > 0.05 && at(begun, 2000) > at(begun, 500) && at(begun, 60_000) <= 0.3);
        assert!(at(app, 1000) > 0.85 && at(app, 60_000) <= 1.0 && at(step, 5000) == at(step, 0));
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
