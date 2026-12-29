//! All of AHL in one file, and back. Only while no world runs: `ahl backup`, `ahl restore`, or between two worlds for AHL Settings (asked).
//!
//! The file is a plain tar (apps are compressed already). Its first entry, ahl-backup, says what it is, KEY VALUE a line: format, ahl (the version), arch, layout,
//! date (seconds), data yes|no, parts, size (bytes). Then the parts of the data directory by their names; links into it start with /AHL-HOME/. With the data all
//! apps' own (keystore2's keys are in broker/misc/keystore) and the shared storage; without them only what is installed, AHL's settings, permissions and
//! notification settings. Never caches, compiled code (made again at the next start), logs (rules.rs).
//!
//! A restore unpacks beside the data (restore/) and takes only what AHL itself writes (unpack.rs), then the parts change places: what was there stays in earlier-N
//! until the user deletes it.
//!
//! In outside/ `backup`: the outcome for AHL Settings (ahl.AppConfig: backup), KEY VALUE a line: what backup|restore, state done|cancelled|failed,
//! why space|write|fat|file|newer|format|arch, file, size, earlier, time. Its request, the world's file run/backup, a line each: backup|restore, data yes|no, the document (the desktop's
//! portal has the file the user picked, and says whether it is AHL's).

#![forbid(unsafe_code)]

mod files;
mod pack;
mod rules;
pub mod tar;
#[cfg(test)]
mod tests;
mod unpack;
mod work;

use base::dir::Dir;
use base::layout::Layout;
use base::{About, Failed, Result};
use rustix::fs::FileType;
use rustix::io::Errno;
use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::fs::File;
use std::io::{BufReader, ErrorKind};
use std::os::fd::BorrowedFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::UNIX_EPOCH;
use work::{Of, Shared};

pub use work::inside;

const FORMAT: &str = "1";
const ABOUT: &str = "ahl-backup";
/// The exit status of what the user cancelled
pub const CANCELLED: u8 = 130;
const MB: u64 = 1 << 20;
/// Of the restored files AHL reads two itself; they are small.
const LONGEST_TEXT: u64 = 16 * MB;

/// The AHL whose data it is.
pub struct Backup<'a> {
    pub at: &'a Layout,
    pub version: &'a str,
    /// what the file `layout` of the data directory says (AHL_LAYOUT)
    pub layout: &'a str,
    /// AHL Settings' package: its data are settings
    pub starter: &'a str,
    /// None: no window (no display, or a terminal)
    pub window: Option<Window<'a>>,
    /// has something to read once it is to be cancelled: Ctrl+C, the session's end
    pub stop: Option<BorrowedFd<'a>>,
}

/// The desktop's programs that show the work. (The caller's: they are asked for AHL's start too.)
pub struct Window<'a> {
    /// how far it is, by the file, which is its standard input too
    pub shows: Box<dyn Fn(&Path) -> Command + 'a>,
    /// the way to stop the work of this name: its exit status is CANCELS then
    pub cancels: Box<dyn Fn(&str) -> Command + 'a>,
}
/// host::message::PRESSED
pub const CANCELS: i32 = 10;

/// What came of it, for the command line.
pub struct Done {
    pub size: u64,
    /// the directory beside the data that has what was there before
    pub earlier: Option<String>,
    /// entries were left out: what to tell the user
    pub left: Option<String>,
}

struct No {
    why: &'static str,
    text: String,
}

fn no(why: &'static str, text: impl Into<String>) -> No {
    No { why, text: text.into() }
}

fn now() -> u64 {
    UNIX_EPOCH.elapsed().map_or(0, |t| t.as_secs())
}

fn free(at: &Path) -> Option<u64> {
    rustix::fs::statvfs(at).ok().map(|s| s.f_bavail.saturating_mul(s.f_frsize))
}

/// The file `ahl backup NAMED` writes: in a directory one with the day in its name.
pub fn file_of(named: &Path) -> Result<PathBuf> {
    let named = std::path::absolute(named).about(named.display())?;
    if !named.is_dir() {
        return Ok(named);
    }
    let zone = tz::TimeZone::local().or_else(|_| tz::TimeZone::fixed(0)).about("the time zone")?;
    let day = tz::DateTime::from_timespec(now() as i64, 0, zone.as_ref()).about("the time")?;
    Ok(named.join(format!("AHL-{}-{:02}-{:02}.tar", day.year(), day.month(), day.month_day())))
}

impl Backup<'_> {
    fn home(&self) -> Result<Dir> {
        Dir::top(&self.at.home)
    }

    fn real(&self) -> Result<PathBuf> {
        self.at.home.canonicalize().about(self.at.home.display())
    }

    /// The outcome for AHL Settings.
    fn ended(&self, what: &str, state: &str, file: &Path, more: &[(&str, &str)]) {
        let name = file.file_name().unwrap_or_default().to_string_lossy().replace('\n', " ");
        let mut text = format!("what {what}\nstate {state}\nfile {name}\n");
        for (k, v) in more {
            let _ = writeln!(text, "{k} {v}");
        }
        let _ = writeln!(text, "time {}", now());
        let (new, at) = (self.at.outside.join("backup.new"), self.at.outside.join("backup"));
        let _ = std::fs::write(&new, text).and_then(|()| std::fs::rename(new, at));
    }

    /// ... of RESULT, which the caller tells the user.
    fn outcome<T>(&self, what: &str, file: &Path, result: std::result::Result<T, Stopped>) -> Result<T> {
        result.map_err(|e| match e {
            Stopped::No(n) => {
                self.ended(what, "failed", file, &[("why", n.why)]);
                Failed::new(n.text)
            }
            Stopped::Cancelled(f) => {
                self.ended(what, "cancelled", file, &[]);
                f
            }
        })
    }

    /// Is Android's screen lock's key in this desktop's keyring (ahl.DesktopKey)? On another computer the recovery code opens it.
    pub fn locked(&self) -> bool {
        matches!(self.home().and_then(|h| h.kind("broker/system/ahl_desktop_key")), Ok(Some(FileType::RegularFile)))
    }

    /// Into the file F, an absolute path; data: the apps' too.
    pub fn make(&self, f: &Path, data: bool) -> Result<Done> {
        self.make_(f, data, false)
    }

    fn make_(&self, f: &Path, data: bool, replace: bool) -> Result<Done> {
        let size = self.outcome("backup", f, self.write(f, data, replace))?;
        self.ended("backup", "done", f, &[("size", &size.to_string())]);
        Ok(Done { size, earlier: None, left: None })
    }

    fn write(&self, f: &Path, data: bool, replace: bool) -> std::result::Result<u64, Stopped> {
        let real = self.real()?;
        let mut parts: Vec<String> = rules::BASE.iter().chain(rules::DATA.iter().filter(|_| data)).map(|p| (*p).into()).collect();
        if !data {
            parts.push(format!("apps/{}", self.starter));
        }
        let home = self.home()?;
        parts.retain(|p| matches!(home.kind(p), Ok(Some(FileType::Directory))));
        let about = |size: u64| {
            let (arch, data) = (std::env::consts::ARCH, if data { "yes" } else { "no" });
            let (version, layout, date) = (self.version, self.layout, now());
            format!("format {FORMAT}\nahl {version}\narch {arch}\nlayout {layout}\ndate {date}\ndata {data}\nparts {}\nsize {size}\n", parts.join(" "))
        };
        let run = |what: &str, about: &str, to: Of, size: u64| {
            let mut args = vec![what.as_bytes(), real.as_os_str().as_bytes(), self.at.home.as_os_str().as_bytes(), about.as_bytes()];
            args.extend(parts.iter().map(|p| p.as_bytes()));
            self.work("backup", Shared::Read(&real), to, size, &args)
        };
        let size = match run("size", &about(0), Of::Nothing, 0)? {
            Ok(r) => r.size,
            Err(r) => return Err(no("write", format!("the data of AHL cannot be read: {}", r.why())).into()),
        };
        // what is there and is no backup is somebody's: it is not replaced. (By the portal the user has said so in the dialog)
        let there = there(f);
        if there && !replace && self.about(f).is_none() {
            return Err(no("write", format!("{} is there and is no backup of AHL: it is not replaced", f.display())).into());
        }
        let dir = f.parent().unwrap_or(Path::new("/"));
        let cannot = || no("write", format!("{} cannot be written", f.display()));
        if free(dir).ok_or_else(cannot)? <= size + MB {
            return Err(no("space", format!("not enough space for {}: {} MB are needed", f.display(), size / MB)).into());
        }
        // (FAT by its number)
        if size >= 1 << 32 && rustix::fs::statfs(dir).is_ok_and(|s| s.f_type == 0x4d44) {
            return Err(no("fat", "this drive (FAT) takes no file of 4 GB or more").into());
        }
        // private data: for this user alone; the file takes its name only once it is whole
        let part_of = |n: u32| {
            let mut part = f.as_os_str().to_owned();
            part.push(if n == 0 { ".part".into() } else { format!(".part-{n}") });
            PathBuf::from(part)
        };
        let open = |n| (part_of(n), File::options().write(true).create_new(true).mode(0o600).open(part_of(n)));
        // (one that is there is another backup's, or somebody's)
        let opened = (0..100).map(open).find(|(_, o)| !o.as_ref().is_err_and(|e| e.kind() == ErrorKind::AlreadyExists));
        let (part, to) = opened.and_then(|(p, o)| Some((p, o.ok()?))).ok_or_else(cannot)?;
        let written = || -> std::result::Result<u64, Stopped> {
            let failed = |why: &str| no("write", format!("the backup was not written: {why}"));
            run("pack", &about(size), Of::Output(&to), size)?.map_err(|r| failed(r.why()))?;
            // (a file that came meanwhile stays)
            let named = || match there {
                true => std::fs::rename(&part, f),
                false => name_new(&part, f),
            };
            let done = to.sync_all().and_then(|()| named()).and_then(|()| to.metadata());
            let size = done.map_err(|e| failed(&e.to_string()))?.len();
            let _ = File::open(dir).and_then(|d| d.sync_all());
            Ok(size)
        }();
        if written.is_err() {
            let _ = std::fs::remove_file(&part);
        }
        written
    }

    /// May this AHL take the file F? Else what to tell the user; nothing was changed.
    pub fn fits(&self, f: &Path) -> Result<()> {
        self.look(f).map(drop).map_err(|n| Failed::new(n.text))
    }

    fn look(&self, f: &Path) -> std::result::Result<About_, No> {
        let name = f.display();
        let a = self.about(f).ok_or_else(|| no("file", format!("{name} is no backup of AHL")))?;
        let arch = std::env::consts::ARCH;
        if a.format != FORMAT || a.layout != self.layout {
            Err(no("format", format!("{name} has a format this AHL does not know")))
        } else if base::version::older(self.version, &a.ahl) {
            Err(no("newer", format!("{name} was made by AHL {}, this is {}: update AHL first", a.ahl, self.version)))
        } else if a.arch != arch {
            Err(no("arch", format!("{name} was made on a computer with another processor ({}): its apps do not run here", a.arch)))
        } else if free(&self.at.home).unwrap_or(0) <= a.size + 100 * MB {
            Err(no("space", format!("not enough space in {}: {} MB are needed", self.at.home.display(), a.size / MB + 100)))
        } else {
            Ok(a)
        }
    }

    /// The file's first entry.
    fn about(&self, f: &Path) -> Option<About_> {
        let mut from = tar::Reader::new(BufReader::new(plain(f)?));
        let e = from.entry().ok()??;
        let tar::Kind::File(c) = &e.kind else { return None };
        if e.path != ABOUT.as_bytes() || c.size > 4096 || *c != tar::Content::whole(c.size) {
            return None;
        }
        let mut text = vec![0; c.size as usize];
        from.data(&mut text).ok()?;
        About_::read(std::str::from_utf8(&text).ok()?, self.starter)
    }

    /// The file F in the place of what is there. GONE: before that, with the packages that are in it: the menu entries of others go.
    pub fn restore(&self, f: &Path, gone: &mut dyn FnMut(&HashSet<String>)) -> Result<Done> {
        let (about, earlier, left) = self.outcome("restore", f, self.take(f, gone))?;
        let size = about.size;
        self.ended("restore", "done", f, &[("size", &size.to_string()), ("data", &about.data), ("earlier", &earlier)]);
        let log = self.at.said.join("restore.log");
        let left = (left > 0).then(|| {
            format!(
                "{left} entries of {} are not what AHL writes and were left out (they are named in {}): somebody may have changed this file",
                f.display(),
                log.display()
            )
        });
        Ok(Done { size, earlier: Some(earlier), left })
    }

    fn take(&self, f: &Path, gone: &mut dyn FnMut(&HashSet<String>)) -> std::result::Result<(About_, String, usize), Stopped> {
        let about = self.look(f)?;
        let real = self.real()?;
        self.clean()?;
        let from = plain(f).ok_or_else(|| no("file", format!("{} cannot be read", f.display())))?;
        let home = self.home()?;
        let d = home.make("restore", 0o777)?;
        let unpacked = if ["broker", "reg"].iter().all(|p| about.parts.iter().any(|q| q == p)) {
            let mut args = vec![&b"unpack"[..], real.as_os_str().as_bytes()];
            args.extend(about.parts.iter().map(|p| p.as_bytes()));
            self.work("restore", Shared::Write(&real.join("restore")), Of::Input(&from), about.size, &args)
        } else {
            Ok(Err(work::Report { text: vec!["a part is missing".into()], ..Default::default() }))
        };
        let log = |text: String| std::fs::write(self.at.said.join("restore.log"), text);
        let report = match unpacked {
            Ok(Ok(r)) => r,
            Ok(Err(r)) => {
                let _ = log(r.text.join("\n") + "\n");
                self.clean()?;
                return Err(no("file", format!("{} is damaged, nothing was changed: {}", f.display(), r.why())).into());
            }
            Err(e) => {
                self.clean()?;
                return Err(e.into());
            }
        };
        let _ = log(report.names.iter().map(|n| format!("left out: {n}\n")).collect());
        gone(&packages(&d.read("broker/system/packages.list", LONGEST_TEXT).unwrap_or_default()));
        offered_anew(&d)?;
        let earlier = (1..).map(|n: u32| format!("earlier-{n}")).find(|e| !matches!(home.kind(e), Ok(Some(_)))).unwrap_or_default();
        d.sync()?;
        d.put("ready.whole", format!("{}\n", self.at.home.join(&earlier).display()).as_bytes())?;
        d.sync()?;
        d.rename("ready.whole", &d, "ready")?;
        self.settle()?;
        Ok((about, earlier, report.left))
    }

    fn clean(&self) -> Result<()> {
        self.home()?.remove("restore")
    }

    /// The parts change places, by renaming; a start after an interrupted one goes on where it was. For every start: nothing where no restore is.
    pub fn settle(&self) -> Result<()> {
        let home = self.home()?;
        match home.kind("restore")? {
            None => return Ok(()),
            Some(FileType::Directory) => {}
            Some(_) => return self.clean(),
        }
        let d = home.make("restore", 0o777)?;
        let parts = || rules::BASE.iter().chain(&rules::DATA);
        if let Some(text) = d.read("ready", 4096) {
            let text = String::from_utf8_lossy(&text).into_owned();
            let n = text.trim_end().rsplit_once("earlier-").map_or("", |t| t.1);
            if n.is_empty() || !n.bytes().all(|c| c.is_ascii_digit()) {
                return Err(Failed::new(format!("{}: restore/ready is damaged", self.at.home.display())));
            }
            let e = home.own(&format!("earlier-{n}"), 0o777)?;
            for x in parts() {
                if e.kind(x)?.is_none() && home.kind(x)?.is_some() {
                    home.rename(x, &e, x)?;
                }
            }
            home.sync()?;
            d.rename("ready", &d, "moved")?;
        }
        if d.read("moved", 4096).is_some() {
            for x in parts() {
                if d.kind(x)?.is_some() {
                    d.rename(x, &home, x)?;
                }
            }
        }
        home.sync()?;
        self.clean() // (neither: an unfinished one, nothing was changed)
    }

    /// Removes the directory `restore` or `earlier-N`.
    pub fn delete(&self, name: &str) -> Result<()> {
        let number = name.strip_prefix("earlier-").is_some_and(|n| !n.is_empty() && n.bytes().all(|c| c.is_ascii_digit()));
        let home = self.home()?;
        if !(name == "restore" || number) || home.kind(name)? != Some(FileType::Directory) {
            return Err(Failed::new(format!("{} is no directory of a restore", self.at.home.join(name).display())));
        }
        home.remove(name)
    }

    /// Between two worlds: what AHL Settings asked for, REQUEST. DOCUMENT: the file of one by its name, to read or (true) to write; none: the user has not picked it.
    pub fn asked(&self, request: &str, document: &dyn Fn(&str, bool) -> Option<PathBuf>, gone: &mut dyn FnMut(&HashSet<String>)) -> Result<Option<Done>> {
        let lines: Vec<&str> = request.lines().collect();
        let (what, data, id) = match lines[..] {
            [what @ ("backup" | "restore"), data, id] => (what, data == "yes", id),
            _ => return Ok(None),
        };
        let writes = what == "backup";
        let Some(file) = document(id, writes).filter(|f| f.is_absolute()) else {
            let why = no(if writes { "write" } else { "file" }, "the file is none that the user has picked");
            return self.outcome(what, Path::new(""), Err(why.into()));
        };
        match writes {
            true => self.make_(&file, data, true).map(Some),
            false => self.restore(&file, gone).map(Some),
        }
    }
}

enum Stopped {
    No(No),
    Cancelled(Failed),
}

impl From<No> for Stopped {
    fn from(n: No) -> Stopped {
        Stopped::No(n)
    }
}

impl From<Failed> for Stopped {
    fn from(f: Failed) -> Stopped {
        if f.status == CANCELLED {
            Stopped::Cancelled(f)
        } else {
            Stopped::No(no("write", f.text))
        }
    }
}

/// What a backup says of itself.
#[derive(Debug, PartialEq, Eq)]
struct About_ {
    format: String,
    ahl: String,
    arch: String,
    layout: String,
    data: String,
    parts: Vec<String>,
    size: u64,
}

impl About_ {
    fn read(text: &str, starter: &str) -> Option<About_> {
        if text.chars().any(|c| c.is_control() && c != '\n') {
            return None; // (it is told to the user)
        }
        let lines: HashMap<&str, &str> = text.lines().filter_map(|l| l.split_once(' ')).collect();
        let get = |key: &str| lines.get(key).map_or(String::new(), |v| v.trim().to_string());
        let size = get("size");
        let good = !get("format").is_empty() && (1..=15).contains(&size.len()) && size.bytes().all(|c| c.is_ascii_digit());
        let parts: Vec<String> = get("parts").split_whitespace().map(String::from).collect();
        let known = |p: &String| rules::BASE.iter().chain(&rules::DATA).any(|k| k == p) || p.strip_prefix("apps/") == Some(starter);
        if !good || !parts.iter().all(known) {
            return None;
        }
        Some(About_ { format: get("format"), ahl: get("ahl"), arch: get("arch"), layout: get("layout"), data: get("data"), parts, size: size.parse().ok()? })
    }
}

/// Is PATH there, itself where it is a link?
fn there(path: &Path) -> bool {
    path.symlink_metadata().is_ok()
}

/// FILE to read, where it is a plain one.
fn plain(file: &Path) -> Option<File> {
    let f = File::options().read(true).custom_flags(rustix::fs::OFlags::NONBLOCK.bits() as i32).open(file).ok()?;
    f.metadata().ok()?.is_file().then_some(f)
}

/// PART gets the name FILE, which nothing has. A file system that cannot do it at once (the document portal's) is asked before.
fn name_new(part: &Path, file: &Path) -> std::io::Result<()> {
    use rustix::fs::{renameat_with, RenameFlags, CWD};
    match renameat_with(CWD, part, CWD, file, RenameFlags::NOREPLACE) {
        Err(Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) if there(file) => Err(Errno::EXIST.into()),
        Err(Errno::INVAL | Errno::NOSYS | Errno::OPNOTSUPP) => std::fs::rename(part, file),
        done => Ok(done?),
    }
}

/// The first word of each line of Android's packages.list.
fn packages(list: &[u8]) -> HashSet<String> {
    String::from_utf8_lossy(list).lines().filter_map(|l| l.split(' ').next()).map(String::from).collect()
}

/// The menu entries are offered again, in the restored data D: which were, app-config says.
fn offered_anew(d: &Dir) -> Result<()> {
    let Some(text) = d.read("broker/system/app-config", LONGEST_TEXT) else { return Ok(()) };
    let kept: Vec<&[u8]> = text.split_inclusive(|c| *c == b'\n').filter(|l| l.split(|c| *c == b' ').nth(1) != Some(b"offered")).collect();
    match d.below("broker/system")? {
        Some(system) => system.put("app-config", &kept.concat()),
        None => Ok(()),
    }
}
