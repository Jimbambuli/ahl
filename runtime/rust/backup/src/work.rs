//! The part of the work that touches the apps' files or somebody's file, in a sandbox of its own: no network, no process, of the user's files only the one directory.
//! As that sandbox's root: an app's files may be closed to their owner too.

use crate::{Backup, CANCELLED, CANCELS};
use base::child::Child;
use base::{wait, About, Failed, Result};
use rustix::process::Signal;
use sandbox::bwrap::Args;
use std::ffi::OsStr;
use std::fs::File;
use std::io::{BufReader, IsTerminal, Read, Write};
use std::os::fd::{AsFd, BorrowedFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::process::CommandExt;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const INSIDE: &str = "/data";
/// Names of what was left out that are told; the number is of all.
const TOLD: usize = 10000;
const LONGEST_REPORT: u64 = 1 << 24;

/// What the sandbox said, a line each on its standard error.
#[derive(Default, Debug, PartialEq, Eq)]
pub struct Report {
    pub size: u64,
    pub left: usize,
    pub names: Vec<String>,
    /// what else there is: why it failed
    pub text: Vec<String>,
}

impl Report {
    fn read(said: &[u8]) -> Report {
        let mut r = Report::default();
        for l in String::from_utf8_lossy(said).lines() {
            match l.split_once(' ') {
                Some(("size", n)) if n.parse::<u64>().is_ok() => r.size = n.parse().unwrap_or(0),
                Some(("left", n)) if n.parse::<usize>().is_ok() => r.left = n.parse().unwrap_or(0),
                Some(("out", name)) => r.names.push(name.into()),
                _ => r.text.push(l.strip_prefix("failed ").unwrap_or(l).into()),
            }
        }
        r
    }

    pub fn why(&self) -> &str {
        self.text.first().map_or("", String::as_str)
    }
}

/// What the sandbox runs (ahl backup-box): size|pack REAL NAMED ABOUT PART..., the file is the standard output; or unpack REAL PART..., it is the standard input.
pub fn inside(args: &[&[u8]]) -> Result<()> {
    let text = |a: &[&[u8]]| a.iter().map(|p| String::from_utf8_lossy(p).into_owned()).collect::<Vec<_>>();
    let at = Path::new(INSIDE);
    let done = match args {
        [b"size", real, named, about, parts @ ..] => {
            crate::pack::pack(None::<std::io::Sink>, at, &[real, named], about, &text(parts)).map(|n| format!("size {n}\n"))
        }
        [b"pack", real, named, about, parts @ ..] => {
            let to = std::io::stdout().as_fd().try_clone_to_owned().about("the file")?;
            crate::pack::pack(Some(File::from(to)), at, &[real, named], about, &text(parts)).map(|n| format!("size {n}\n"))
        }
        [b"unpack", real, parts @ ..] => {
            let from = std::io::stdin().as_fd().try_clone_to_owned().about("the file")?;
            crate::unpack::unpack(BufReader::with_capacity(1 << 16, File::from(from)), at, real, &text(parts)).map(|left| {
                let names: String = left.iter().take(TOLD).map(|n| format!("out {}\n", n.escape_ascii())).collect();
                format!("left {}\n{names}", left.len())
            })
        }
        _ => return Err(Failed { status: 2, text: "backup-box: size|pack|unpack ...".into() }),
    };
    let (said, status) = done.map_or_else(|e| (format!("failed {}\n", e.text.replace('\n', " ")), 1), |s| (s, 0));
    let _ = std::io::stderr().write_all(said.as_bytes());
    if status == 0 {
        Ok(())
    } else {
        Err(Failed { status, text: String::new() })
    }
}

pub enum Shared<'a> {
    Read(&'a Path),
    Write(&'a Path),
}

pub enum Of<'a> {
    Nothing,
    Output(&'a File),
    Input(&'a File),
}

impl Backup<'_> {
    fn command(&self, data: Shared, args: &[&[u8]]) -> Result<Command> {
        let mut a = Args::new();
        a.options("--unshare-user --unshare-pid --unshare-net --unshare-ipc --unshare-uts --die-with-parent --uid 0 --gid 0 --cap-drop ALL");
        a.options("--cap-add CAP_DAC_OVERRIDE --cap-add CAP_FOWNER --cap-add CAP_FSETID --tmpfs / --ro-bind /usr /usr");
        a.system_dirs();
        a.try_ro("/etc/ld.so.cache", "/etc/ld.so.cache");
        match data {
            Shared::Read(p) => a.ro(p, INSIDE),
            Shared::Write(p) => a.rw(p, INSIDE),
        }
        a.ro(std::env::current_exe().about("AHL's program")?, "/ahl");
        a.options("--remount-ro / --chdir / /ahl backup-box");
        a.all(args.iter().map(|a| OsStr::from_bytes(a).to_owned()));
        let mut c = Command::new("bwrap");
        // (a group of its own: Ctrl+C comes to this process alone, which ends it)
        c.args(a.into_list().0).process_group(0).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::piped());
        Ok(c)
    }

    /// ARGS in the sandbox; the place in the file says how far it is of SIZE bytes, in a window beside a notification with the button to cancel, or at the terminal, for the work WHAT.
    pub(crate) fn work(&self, what: &str, data: Shared, file: Of, size: u64, args: &[&[u8]]) -> Result<std::result::Result<Report, Report>> {
        let mut c = self.command(data, args)?;
        let file = match file {
            Of::Nothing => None,
            Of::Output(f) => {
                c.stdout(f.try_clone().about("the file")?);
                Some(f)
            }
            Of::Input(f) => {
                c.stdin(f.try_clone().about("the file")?);
                Some(f)
            }
        };
        let mut shown = Shown::new(self, what, file.is_some());
        let mut child = Child::start(&mut c)?;
        drop(c); // (the pipe's other end)
        let mut from = child.process.stderr.take().ok_or_else(|| Failed::new("no pipe"))?;
        let (mut said, mut cancelled) = (Vec::new(), false);
        loop {
            let mut fds: Vec<BorrowedFd> = vec![from.as_fd()];
            fds.extend(self.stop);
            fds.extend(shown.cancels.as_ref().map(|c| c.as_fd()));
            let ready = wait::any(&fds, Some(Instant::now() + Duration::from_millis(200))).about("waiting")?;
            let button = shown.cancels.as_mut().and_then(Child::ended);
            if button.is_some() {
                shown.cancels = None;
            }
            if !cancelled && ((self.stop.is_some() && ready[1].input) || button == Some(CANCELS)) {
                cancelled = true;
                child.signal(Signal::KILL); // (and with it all in the sandbox)
            }
            // the pipe's end is the end of all that could still write
            if ready[0].input && from.by_ref().take(1 << 16).read_to_some(&mut said)? == 0 {
                break;
            }
            if cancelled {
                std::thread::sleep(Duration::from_millis(5)); // (STOP stays readable)
            }
            if let Some(f) = file {
                shown.at(rustix::fs::tell(f).unwrap_or(0), size);
            }
        }
        let status = child.wait()?;
        drop(shown);
        if cancelled {
            return Err(Failed { status: CANCELLED, text: "cancelled, nothing was changed".into() });
        }
        let r = Report::read(&said);
        Ok(if status == 0 { Ok(r) } else { Err(r) })
    }
}

trait ReadSome {
    fn read_to_some(&mut self, to: &mut Vec<u8>) -> Result<usize>;
}

impl<R: Read> ReadSome for std::io::Take<R> {
    /// One read; what is over a report's length is not kept.
    fn read_to_some(&mut self, to: &mut Vec<u8>) -> Result<usize> {
        let mut buffer = [0; 4096];
        let n = self.read(&mut buffer).about("the sandbox's report")?;
        if to.len() as u64 <= LONGEST_REPORT {
            to.extend_from_slice(&buffer[..n]);
        }
        Ok(n)
    }
}

/// How far it is: at the terminal, else in a window (rust/splash) that reads the file outside/work.
struct Shown {
    terminal: bool,
    window: Option<Child>,
    cancels: Option<Child>,
    file: Option<(File, std::path::PathBuf)>,
    last: Option<u64>,
}

impl Shown {
    fn new(b: &Backup, what: &str, shown: bool) -> Shown {
        let mut s = Shown { terminal: shown && std::io::stderr().is_terminal(), window: None, cancels: None, file: None, last: None };
        if !shown || s.terminal {
            return s;
        }
        let path = b.at.outside.join("work");
        let Some(window) = &b.window else { return s };
        if std::fs::write(&path, format!("{what}\n")).is_ok() {
            if let (Ok(to), Ok(from)) = (File::options().append(true).open(&path), File::open(&path)) {
                let mut c = (window.shows)(&path);
                s.window = Child::start(c.stdin(from).stdout(Stdio::null()).stderr(Stdio::null())).ok();
                s.cancels = Child::start(&mut (window.cancels)(what)).ok();
                s.file = Some((to, path));
            }
        }
        s
    }

    fn at(&mut self, place: u64, of: u64) {
        let percent = (u128::from(place) * 100 / u128::from(of.max(1))).min(99) as u64;
        if self.last == Some(percent) {
            return;
        }
        self.last = Some(percent);
        if self.terminal {
            eprint!("\rahl: {percent} %");
        } else if let Some((f, _)) = &mut self.file {
            let _ = writeln!(f, "percent {percent}");
        }
    }
}

impl Drop for Shown {
    fn drop(&mut self) {
        if self.terminal && self.last.is_some() {
            eprint!("\r            \r");
        }
        for w in [&mut self.window, &mut self.cancels].into_iter().flatten() {
            w.signal(Signal::TERM);
            let _ = w.wait();
        }
        if let Some((_, path)) = &self.file {
            let _ = std::fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_the_sandbox_says() {
        let r = Report::read(b"size 12\nleft 2\nout a\nout b c\nbwrap: no\nfailed it ends too early\nsize x\n");
        assert_eq!((r.size, r.left, r.names.len(), r.why()), (12, 2, 2, "bwrap: no"));
        assert_eq!(Report::read(b"failed x: y\n").why(), "x: y");
        assert_eq!(Report::read(b"\xff\n\n").size, 0);
    }
}
