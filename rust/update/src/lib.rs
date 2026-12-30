//! AHL's own updates. AppImageUpdate's appimageupdatetool (update/ in the AppImage) does them: it looks for one, loads only what differs and compares the signatures.
//! Here is that no older AHL is taken, when it looks, that AHL's file stays as it is until the tool has accepted the new one, and what AHL Settings shows (state.rs).
//! Only a signed AppImage has update/key (appimage/build.sh) and updates: the tool takes any file as the update of an unsigned one.
//!
//! outside/update.fifo: a line per request: check, load, cancel, due (look if the time has come). It is there while updates are possible.
//!
//! The service (serve) runs beside the broker and does nothing but take requests; what is asked for is a process of its own (job.rs), one at a time.

#![forbid(unsafe_code)]

mod job;
mod progress;
mod state;

use base::child::Child;
use base::dir::Dir;
use base::layout::Layout;
use base::{wait, About, Failed, Result};
use rustix::fs::{mknodat, FileType, Mode, CWD};
use rustix::process::{getppid, pidfd_open, PidfdFlags, Signal};
use state::{State, Told};
use std::ffi::OsString;
use std::fs::File;
use std::io::Read;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, UNIX_EPOCH};

const DAY: u64 = 86400;
const LONGEST_REQUEST: usize = 4096;

/// What of AHL is updated, and how.
pub enum Kind {
    /// an AppImage, by AHL's own link to it
    Image(PathBuf),
    /// a package: the system replaces its files; the command that is then called, of the new version
    Package(PathBuf),
    /// neither: no updates
    None,
}

pub struct Updates<'a> {
    pub at: &'a Layout,
    pub tree: &'a Path,
    pub kind: Kind,
    /// AHL Settings' package, whose «Look for updates» app-config has
    pub starter: &'a str,
    /// what runs a job: this program and the word that leads to `run_job`
    pub job: Vec<OsString>,
    /// the seconds without progress until the tool is ended
    pub still: u64,
}

/// ... but in tests
pub const STILL: u64 = 300;

fn now() -> u64 {
    UNIX_EPOCH.elapsed().map_or(0, |t| t.as_secs())
}

/// By which a file is known again.
fn identity(file: &Path) -> String {
    file.metadata().map_or(String::new(), |m| format!("{}-{}-{}", m.ino(), m.len(), m.mtime()))
}

/// The directory beside FILE a new one is made in.
fn beside(file: &Path) -> PathBuf {
    let mut name = OsString::from(".");
    name.push(file.file_name().unwrap_or_default());
    name.push(".update");
    file.with_file_name(name)
}

/// The AppImage that an update replaced, as outside/ (HOME) has it.
pub fn replaced(home: &Path) -> Option<PathBuf> {
    Told::read(home).get("old").map(PathBuf::from)
}

/// A job: look|quiet|load HOME LINK TOOL SECONDS.
pub fn run_job(args: &[OsString]) -> Result<()> {
    let [what, home, link, tool, still] = args else { return Err(Failed { status: 2, text: "update-job: look|quiet|load HOME LINK TOOL SECONDS".into() }) };
    let still = still.to_str().and_then(|s| s.parse().ok()).unwrap_or(STILL);
    let stop = base::signals::arrive(&[Signal::TERM])?;
    let j = job::Job { home: Path::new(home), link: Path::new(link), tool: Path::new(tool), still: Duration::from_secs(still), stop };
    match what.to_str() {
        Some("load") => j.load(),
        what => j.look(what == Some("quiet")),
    }
}

/// Beside the broker, until SIGTERM comes or the process that started this one ends.
pub fn serve(u: &Updates) -> Result<()> {
    let stop = base::signals::arrive(&[Signal::TERM])?;
    // (killed, that one sends no SIGTERM)
    let above = getppid().ok_or_else(|| Failed::new("no process above"))?;
    let above = pidfd_open(above, PidfdFlags::empty()).about("the process above")?;
    let fifo = u.at.outside.join("update.fifo");
    let _ = std::fs::remove_file(&fifo);
    match &u.kind {
        Kind::Package(command) => package(u, command, &stop, &above),
        Kind::Image(link) if std::fs::metadata(u.tree.join("update/key")).is_ok_and(|m| m.len() > 0) => {
            // what was found is about the file it was found with; what was going on has ended
            let mut told = Told::read(&u.at.outside);
            let is = identity(link);
            if told.get("self") != Some(&is) || !(told.is(State::Found) || told.is(State::Current)) {
                told.put("self", &is);
                told.no_amounts();
                told.write(State::Idle);
            }
            mknodat(CWD, &fifo, FileType::Fifo, Mode::from_raw_mode(0o600), 0).about(fifo.display())?;
            let done = requests(u, link, &fifo, &stop, &above);
            let _ = std::fs::remove_file(&fifo);
            done
        }
        _ => Ok(()),
    }
}

fn requests(u: &Updates, link: &Path, fifo: &Path, stop: &UnixStream, above: &OwnedFd) -> Result<()> {
    // (to write too: so it has no end)
    let mut from = File::options().read(true).write(true).custom_flags(rustix::fs::OFlags::NONBLOCK.bits() as i32).open(fifo).about(fifo.display())?;
    let mut s = Service { u, link, job: None };
    let mut begun = Vec::new();
    s.request("due");
    let hour = || Instant::now() + Duration::from_secs(3600);
    let mut next = hour();
    loop {
        let mut fds = vec![stop.as_fd(), above.as_fd(), from.as_fd()];
        fds.extend(s.job.as_ref().map(|j| j.as_fd()));
        let ready = wait::any(&fds, Some(next)).about("waiting for requests")?;
        if ready[0].input || ready[1].input {
            s.end_job();
            return Ok(());
        }
        if ready.get(3).is_some_and(|r| r.input) && s.job.as_mut().is_some_and(|j| j.ended().is_some()) {
            s.job = None;
            s.given_up();
        }
        if ready[2].input {
            let mut buffer = [0; 512];
            let n = from.read(&mut buffer).unwrap_or(0);
            for c in &buffer[..n] {
                match c {
                    b'\n' => s.request(&String::from_utf8_lossy(&std::mem::take(&mut begun))),
                    c if begun.len() < LONGEST_REQUEST => begun.push(*c),
                    _ => {}
                }
            }
            next = hour();
        } else if Instant::now() >= next {
            s.request("due"); // (a machine that sleeps is not woken by it)
            next = hour();
        }
    }
}

struct Service<'a> {
    u: &'a Updates<'a>,
    link: &'a Path,
    job: Option<Child>,
}

impl Service<'_> {
    fn request(&mut self, what: &str) {
        let told = || Told::read(&self.u.at.outside);
        match what {
            "check" => self.start("look"),
            "load" => self.start("load"),
            "due" if due(&told(), often(self.u)) => self.start("quiet"),
            "cancel" if told().is(State::Loading) => {
                self.end_job();
                if self.given_up() {
                    if let Ok(file) = self.link.canonicalize() {
                        let _ = std::fs::remove_dir_all(beside(&file));
                    }
                }
            }
            _ => {}
        }
    }

    /// One at a time; one that is ready waits for AHL's next start.
    fn start(&mut self, what: &str) {
        if self.job.as_mut().is_some_and(|j| j.ended().is_none()) || Told::read(&self.u.at.outside).is(State::Ready) {
            return;
        }
        let Some((program, args)) = self.u.job.split_first() else { return };
        let mut c = Command::new(program);
        c.args(args).arg(what).arg(&self.u.at.outside).arg(self.link).arg(self.u.tree.join("update/appimageupdatetool"));
        c.arg(self.u.still.to_string()).stdin(Stdio::null());
        match Child::start(&mut c) {
            Ok(j) => self.job = Some(j),
            Err(e) => println!("{e}"),
        }
    }

    /// A job that ended without an outcome (cancelled, killed, an error of its own) is not going on any more. true: it was a load.
    fn given_up(&self) -> bool {
        let mut told = Told::read(&self.u.at.outside);
        let loaded = told.is(State::Loading);
        if loaded || told.is(State::Checking) {
            told.no_amounts();
            told.write(if loaded { State::Found } else { State::Idle });
        }
        loaded
    }

    fn end_job(&mut self) {
        if let Some(mut j) = self.job.take() {
            j.signal(Signal::TERM);
            let _ = j.wait();
        }
    }
}

/// The days between two looks, as AHL Settings has them; none: never.
fn often(u: &Updates) -> Option<u64> {
    let text = Dir::top(&u.at.home).ok().and_then(|d| d.read("broker/system/app-config", 1 << 24)).unwrap_or_default();
    let key = format!("{} updates ", u.starter);
    let days = |v: &str| [("daily", 1), ("weekly", 7), ("monthly", 30)].iter().find(|d| d.0 == v).map(|d| d.1);
    String::from_utf8_lossy(&text).lines().find_map(|l| l.strip_prefix(&key)).and_then(days)
}

/// A time of the last look that is still to come: the clock was set back.
fn due(told: &Told, days: Option<u64>) -> bool {
    let last = told.get("checked").and_then(|c| c.parse().ok()).unwrap_or(0);
    days.is_some_and(|d| last > now() || now() - last >= d * DAY)
}

/// A package's files were replaced (another file has components.txt's name): the new version's command ends this world if no app is open, else tells the user.
fn package(u: &Updates, command: &Path, stop: &UnixStream, above: &OwnedFd) -> Result<()> {
    Told::read(&u.at.outside).write(State::System);
    let path = u.tree.join("components.txt");
    let id = |m: std::io::Result<std::fs::Metadata>| m.ok().map(|m| (m.dev(), m.ino()));
    let version = || std::fs::read(&path).unwrap_or_default();
    let is = version();
    // (held: its number is no other file's meanwhile)
    let mut held = File::open(&path).about(path.display())?;
    loop {
        let ready = wait::any(&[stop.as_fd(), above.as_fd()], Some(Instant::now() + Duration::from_secs(10))).about("waiting")?;
        if ready.iter().any(|r| r.input) {
            return Ok(());
        }
        if id(path.metadata()) == id(held.metadata()) {
            continue;
        }
        base::settled::settled(u.tree, Some(stop));
        let Ok(new) = File::open(&path) else { continue };
        held = new;
        if version() != is {
            println!("AHL's package was updated");
            let _ = Command::new(command).arg("boot").stdin(Stdio::null()).status();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn when_a_look_is_due() {
        let at = std::env::temp_dir().join(format!("ahl-update-{}", std::process::id()));
        std::fs::create_dir(&at).unwrap();
        let mut told = Told::read(&at);
        assert!(!due(&told, None) && due(&told, Some(30)));
        for (ago, days, is) in [(6 * DAY, 7, false), (7 * DAY + 1, 7, true), (DAY - 60, 1, false), (DAY + 1, 1, true)] {
            told.put("checked", now() - ago);
            assert_eq!(due(&told, Some(days)), is, "{ago}");
        }
        told.put("checked", now() + 1000);
        assert!(due(&told, Some(30)));
        told.put("odd", "a\nstate ready");
        told.write(State::Failed(state::Why::Older));
        let again = Told::read(&at);
        assert_eq!((again.get("state"), again.get("why"), again.get("odd")), (Some("failed"), Some("older"), None));
        std::fs::remove_dir_all(at).unwrap();
    }

    /// A job that ends without a word, as one that is killed: AHL Settings does not show it as going on for ever.
    #[test]
    fn a_job_that_dies() {
        let at = std::env::temp_dir().join(format!("ahl-update-job-{}", std::process::id()));
        std::fs::create_dir_all(at.join("w.outside")).unwrap();
        let layout = Layout::at(at.join("w"), None);
        for (begins, ends) in [(State::Checking, "idle"), (State::Loading, "found")] {
            let mut told = Told::read(&layout.outside);
            told.put("loaded", 5);
            told.write(begins);
            let u = Updates { at: &layout, tree: &at, kind: Kind::None, starter: "s", job: vec!["false".into()], still: 1 };
            let fifo = at.join("fifo");
            let _ = std::fs::remove_file(&fifo);
            mknodat(CWD, &fifo, FileType::Fifo, Mode::from_raw_mode(0o600), 0).unwrap();
            let (stop, end) = UnixStream::pair().unwrap();
            let above = pidfd_open(rustix::process::getpid(), PidfdFlags::empty()).unwrap();
            let state = || Told::read(&layout.outside);
            std::thread::scope(|s| {
                let service = s.spawn(|| requests(&u, &at, &fifo, &stop, &above));
                std::fs::write(&fifo, "check\n").unwrap();
                let until = Instant::now() + Duration::from_secs(5);
                while state().get("state") != Some(ends) && Instant::now() < until {
                    std::thread::sleep(Duration::from_millis(10));
                }
                drop(end);
                service.join().unwrap().unwrap();
            });
            assert_eq!((state().get("state"), state().get("loaded")), (Some(ends), None));
        }
        std::fs::remove_dir_all(at).unwrap();
    }

    #[test]
    fn names_beside_a_file() {
        assert_eq!(beside(Path::new("/a/ahl.AppImage")), Path::new("/a/.ahl.AppImage.update"));
        assert!(identity(Path::new("/nonexistent")).is_empty());
    }
}
