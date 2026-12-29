//! One look or one load, in a process of its own: what ends it (SIGTERM) ends the tool too, whatever it is at.

use crate::progress::Progress;
use crate::state::{State, Told, Why};
use crate::{identity, now};
use base::child::{output, Child, Ended};
use base::{wait, About, Failed, Result};
use rustix::fs::{access, flock, statvfs, Access, FlockOperation};
use rustix::process::Signal;
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::AsFd;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// What the tool says of the file it took: a line of its own, once it compared the keys of the old and the new one
const TAKEN: &str = "New AppImage signature validation report";
const LONGEST_LOG: usize = 1 << 24;

pub struct Job<'a> {
    pub home: &'a Path,
    /// AHL's own name of the AppImage, a link to it (ahl)
    pub link: &'a Path,
    pub tool: &'a Path,
    /// without progress for so long the tool is ended: a dead connection
    pub still: Duration,
    pub stop: UnixStream,
}

fn stopped() -> Failed {
    Failed { status: 143, text: String::new() }
}

impl Job<'_> {
    fn file(&self) -> Result<PathBuf> {
        self.link.canonicalize().about(self.link.display())
    }

    /// quiet: a look nobody asked for, which leaves things as they were when it gets no answer
    pub fn look(&self, quiet: bool) -> Result<()> {
        let file = self.file()?;
        let mut told = Told::read(self.home);
        if !quiet {
            told.write(State::Checking);
        }
        let (how, said) = output(Command::new(self.tool).arg("-j").arg(&file), Duration::from_secs(120), Some(self.stop.as_fd()))?;
        let _ = std::io::stdout().write_all(&said);
        println!("looked for an update of {}: {how:?}", file.display());
        match how {
            Ended::Stopped => return Err(stopped()),
            Ended::Status(status @ (0 | 1)) => {
                told.put("checked", now());
                told.write(if status == 0 { State::Current } else { State::Found });
            }
            _ if quiet => {}
            _ => told.write(State::Failed(Why::Net)),
        }
        Ok(())
    }

    /// The tool works on a second name of the file in a directory beside it; the finished one takes the file's place at once. The world that runs goes on with the old
    /// file, which stays under a name of its own. What a broken connection leaves (*.part) the tool uses the next time.
    pub fn load(&self) -> Result<()> {
        let file = self.file()?;
        let mut told = Told::read(self.home);
        told.no_amounts();
        told.put("file", file.display());
        let (Some(dir), Some(name)) = (file.parent(), file.file_name()) else { return Err(Failed::new("no file")) };
        let beside = crate::beside(&file);
        if !installed("gpg") {
            told.write(State::Failed(Why::Gnupg)); // (the tool runs it)
            return Ok(());
        }
        if access(dir, Access::WRITE_OK).is_err() || std::fs::create_dir_all(&beside).is_err() {
            told.write(State::Failed(Why::Write));
            return Ok(());
        }
        let lock = File::open(&beside).about(beside.display())?;
        if flock(&lock, FlockOperation::NonBlockingLockExclusive).is_err() {
            return Ok(()); // another data directory's AHL, of the same file
        }
        let outcome = self.replace(&file, dir, &beside, &beside.join(name), &mut told)?;
        told.write(outcome);
        if outcome != State::Failed(Why::Net) {
            let _ = std::fs::remove_dir_all(&beside);
        }
        Ok(())
    }

    fn replace(&self, file: &Path, dir: &Path, beside: &Path, new: &Path, told: &mut Told) -> Result<State> {
        for e in std::fs::read_dir(beside).about(beside.display())?.flatten() {
            if e.path().extension().is_none_or(|x| x != "part") {
                let _ = if e.file_type().is_ok_and(|t| t.is_dir()) { std::fs::remove_dir_all(e.path()) } else { std::fs::remove_file(e.path()) };
            }
        }
        let size = file.metadata().about(file.display())?.len();
        let free = statvfs(dir).map_or(0, |s| s.f_bavail.saturating_mul(s.f_frsize));
        if free <= size {
            return Ok(State::Failed(Why::Space));
        }
        told.write(State::Loading);
        if std::fs::hard_link(file, new).is_err() && !self.copy(file, new)? {
            return Ok(State::Failed(Why::Write));
        }
        let (status, log) = self.run(beside, new, told)?;
        println!("appimageupdatetool: {status}");
        if status == 0 && log.lines().any(|l| l.starts_with(TAKEN)) {
            return self.take(file, dir, beside, new, told);
        }
        Ok(if status == 0 && log.contains("Update not required") {
            State::Current
        } else if status == 0 || log.contains("checksum matches OK") {
            State::Failed(Why::Signature)
        } else if log.contains("No space left") {
            State::Failed(Why::Space)
        } else {
            State::Failed(Why::Net)
        })
    }

    /// The tool accepted NEW. An older AHL with a good signature is no update; who wants it back starts its file.
    fn take(&self, file: &Path, dir: &Path, beside: &Path, new: &Path, told: &mut Told) -> Result<State> {
        let version = |f: &Path| self.version(f, &beside.join("v"));
        let (is, comes) = (version(file)?, version(new)?);
        let text = |v: &Option<String>| v.clone().unwrap_or("no version".into());
        println!("AHL {} -> {}", text(&is), text(&comes));
        match (&is, &comes) {
            (Some(is), Some(comes)) if !base::version::older(comes, is) => {}
            _ => return Ok(State::Failed(Why::Older)),
        }
        let name = file.file_name().unwrap_or_default().to_string_lossy();
        let old = dir.join(format!("{}-old.AppImage", name.strip_suffix(".AppImage").unwrap_or(&name)));
        let id = |f: &Path| f.symlink_metadata().ok().filter(|m| m.is_file()).map(|m| (m.dev(), m.ino()));
        if id(new).is_none() || id(new) == id(file) {
            return Ok(State::Failed(Why::Write));
        }
        let _ = std::fs::remove_file(&old);
        let kept = std::fs::hard_link(file, &old).is_ok() || self.copy(file, &old)?;
        let synced = || File::open(new)?.sync_all();
        if !kept || synced().and_then(|()| std::fs::rename(new, file)).is_err() {
            return Ok(State::Failed(Why::Write));
        }
        told.put("old", old.display());
        told.put("self", identity(self.link));
        Ok(State::Ready)
    }

    /// Lets the tool update NEW: its exit status and what it said but the progress, which goes to AHL Settings.
    fn run(&self, beside: &Path, new: &Path, told: &mut Told) -> Result<(i32, String)> {
        let (from, to) = rustix::pipe::pipe_with(rustix::pipe::PipeFlags::CLOEXEC).about("a pipe")?;
        let mut from = File::from(from);
        let mut c = Command::new(self.tool);
        c.arg("-O").arg(new).env("LC_ALL", "C").env("TMPDIR", beside);
        c.stdin(Stdio::null()).stdout(to.try_clone().about("a pipe")?).stderr(to);
        let _ = rustix::process::nice(10);
        let mut tool = Child::start(&mut c)?;
        drop(c); // (the pipe's other end)
        let (mut progress, mut log, mut part) = (Progress::default(), String::new(), Vec::new());
        let mut end = Instant::now() + self.still;
        let mut buffer = [0; 1 << 16];
        loop {
            let ready = wait::any(&[from.as_fd(), self.stop.as_fd(), tool.as_fd()], Some(end)).about("waiting for the tool")?;
            if ready[1].input {
                tool.signal(Signal::TERM);
                let _ = wait::any(&[tool.as_fd()], Some(Instant::now() + Duration::from_secs(2)));
                tool.kill();
                return Err(stopped());
            }
            if Instant::now() >= end || log.len() + part.len() > LONGEST_LOG {
                println!("no progress for {} s: ended", self.still.as_secs());
                tool.kill();
                break;
            }
            let n = if ready[0].input { from.read(&mut buffer).about("the tool's output")? } else { 0 };
            part.extend_from_slice(&buffer[..n]);
            // (what it writes over again ends with a carriage return)
            while let Some(i) = part.iter().position(|c| *c == b'\r').or((n == 0 && !part.is_empty()).then(|| part.len() - 1)) {
                let said = String::from_utf8_lossy(&part.drain(..=i).collect::<Vec<_>>()).into_owned();
                if progress.read(&said) {
                    end = Instant::now() + self.still;
                }
                if said.contains('\n') {
                    print!("{said}");
                    log += &said;
                }
            }
            if let Some((loaded, size)) = progress.amounts() {
                told.put("loaded", loaded);
                told.put("size", size);
                told.write(State::Loading);
            }
            if n == 0 && (ready[0].input || ready[2].input) {
                break;
            }
        }
        Ok((tool.wait()?, log))
    }

    /// AHL's version in an AppImage: out of the signed image, not by a name; the AppImage's own runtime reads it.
    fn version(&self, image: &Path, dir: &Path) -> Result<Option<String>> {
        let _ = std::fs::remove_dir_all(dir);
        std::fs::create_dir(dir).about(dir.display())?;
        let mut c = Command::new(image);
        c.args(["--appimage-extract", "ahl/data/version"]).current_dir(dir).env_remove("TARGET_APPIMAGE").stderr(Stdio::null());
        if let Ok((Ended::Stopped, _)) = output(&mut c, Duration::from_secs(60), Some(self.stop.as_fd())) {
            return Err(stopped());
        }
        let text = std::fs::read_to_string(dir.join("squashfs-root/ahl/data/version")).unwrap_or_default();
        let version = text.trim();
        let good = version.len() < 100 && version.starts_with(|c: char| c.is_ascii_digit()) && !version.contains(|c: char| c.is_control() || c == ' ');
        Ok(good.then(|| version.to_string()))
    }

    /// FROM's copy, sharing its blocks where the file system can; false: not done.
    fn copy(&self, from: &Path, to: &Path) -> Result<bool> {
        let _ = std::fs::remove_file(to);
        let copy = || -> std::io::Result<bool> {
            let (mut a, mut b) = (File::open(from)?, File::options().write(true).create_new(true).open(to)?);
            let m = a.metadata()?;
            if rustix::fs::ioctl_ficlone(&b, &a).is_err() {
                let mut buffer = vec![0; 1 << 20];
                loop {
                    let n = a.read(&mut buffer)?;
                    if n == 0 {
                        break;
                    }
                    b.write_all(&buffer[..n])?;
                    if wait::any(&[self.stop.as_fd()], Some(Instant::now()))?[0].input {
                        return Ok(false);
                    }
                }
            }
            b.set_permissions(std::fs::Permissions::from_mode(m.mode() & 0o7777))?;
            b.set_modified(m.modified()?)?;
            Ok(true)
        };
        if let Ok(true) = copy() {
            return Ok(true);
        }
        let _ = std::fs::remove_file(to);
        if wait::any(&[self.stop.as_fd()], Some(Instant::now())).about("a signal")?[0].input {
            Err(stopped())
        } else {
            Ok(false)
        }
    }
}

fn installed(program: &str) -> bool {
    let path = base::env("PATH").unwrap_or_default();
    let found = std::env::split_paths(&path).any(|d| d.join(program).is_file() && access(d.join(program), Access::EXEC_OK).is_ok());
    found
}
