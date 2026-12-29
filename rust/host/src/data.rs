//! AHL's data directory between the worlds.

use crate::Install;
use base::dir::Dir;
use base::layout::Layout;
use base::{env, About, Result};
use rustix::fs::{flock, FlockOperation};
use std::fs::File;
use std::io::Write;
use std::os::fd::OwnedFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// The layout of the data directory (its file `layout`).
pub const LAYOUT: &str = "AHL 0.9.9 device world";

/// The file FILE locked for this process and those that inherit it. wait: until it is free, else none while another has it.
pub fn lock(file: &Path, how: FlockOperation) -> Result<Option<File>> {
    let f = File::options().append(true).create(true).open(file).about(file.display())?;
    Ok(locked(&f, how).about(file.display())?.then_some(f))
}

pub fn locked(f: &File, how: FlockOperation) -> rustix::io::Result<bool> {
    loop {
        match flock(f, how) {
            Ok(()) => return Ok(true),
            Err(rustix::io::Errno::WOULDBLOCK) => return Ok(false),
            Err(rustix::io::Errno::INTR) => {}
            Err(e) => return Err(e),
        }
    }
}

/// Is FILE another's now? (It is made where it is not there.)
pub fn is_locked(file: &Path) -> bool {
    matches!(lock(file, FlockOperation::NonBlockingLockExclusive), Ok(None))
}

/// A data directory of another layout is not this one's (before 0.9.9: a registry of its own, links into its run directory that the world would
/// neither read nor make anew). It is moved aside whole, nothing is deleted: where it is then. A directory of this layout, a new one and one of 0.9.9
/// before the file `layout` get the file. While no broker runs.
pub fn settle(at: &Layout) -> Result<Option<PathBuf>> {
    let home = &at.home;
    let file = home.join("layout");
    let layout = std::fs::read(&file).unwrap_or_default();
    if layout.strip_suffix(b"\n").unwrap_or(&layout) == LAYOUT.as_bytes() {
        return Ok(None);
    }
    let into_run = |name: &str| std::fs::read_link(at.sys.join(name)).is_ok_and(|to| to.starts_with("/run"));
    let mut aside = None;
    // (an empty file: the machine went down while it was written, the data are this layout's)
    if !layout.is_empty() || at.reg.join("packages.conf").exists() || into_run("dalvik-cache") || into_run("resource-cache") {
        let name = |n: u32| {
            let mut name = home.clone().into_os_string();
            name.push(format!(".earlier-{n}"));
            PathBuf::from(name)
        };
        let to = (1..).map(name).find(|p| p.symlink_metadata().is_err()).unwrap_or_default();
        Dir::at(home)?.chmod(0o700)?;
        std::fs::rename(home, &to).about(home.display())?;
        aside = Some(to);
        Dir::at(home)?.chmod(0o700)?;
    }
    std::fs::create_dir_all(home).about(home.display())?;
    write_whole(&file, format!("{LAYOUT}\n").as_bytes())?;
    Ok(aside)
}

/// FILE with CONTENT, or as it was.
pub fn write_whole(file: &Path, content: &[u8]) -> Result<()> {
    let mut new = file.as_os_str().to_owned();
    new.push(".new");
    let mut f = File::create(&new).about(file.display())?;
    f.write_all(content).and_then(|_| f.sync_all()).and_then(|_| std::fs::rename(&new, file)).about(file.display())
}

/// The broker's and the apps' logs begin anew; the run before stays as NAME.log.1.
pub fn new_logs(at: &Layout) -> Result<()> {
    let is = |n: &str| n == "broker.log" || (n.ends_with(".log") && n.trim_end_matches(".log").contains('.'));
    for e in std::fs::read_dir(&at.log).about(at.log.display())?.flatten().filter(|e| e.file_name().to_str().is_some_and(is)) {
        let last = |n: u32| at.log.join(format!("{}.{n}", e.file_name().to_string_lossy()));
        if e.metadata().is_ok_and(|m| m.len() > 0) {
            std::fs::rename(e.path(), last(1)).about(e.path().display())?;
            let _ = std::fs::remove_file(last(2));
        }
    }
    File::create(at.log.join("broker.log")).about("broker.log").map(|_| ())
}

/// The apps' cache directories. An app's ce and de may be links into its root/: past those no link is followed, the app's own may lead anywhere.
pub fn app_caches(at: &Layout) -> Vec<PathBuf> {
    let mut all = vec![];
    for app in std::fs::read_dir(&at.apps).into_iter().flatten().flatten().filter_map(|e| e.path().canonicalize().ok()).filter(|a| a.is_dir()) {
        for part in ["ce", "de"] {
            let to = std::fs::read_link(app.join(part)).unwrap_or(part.into());
            for cache in ["cache", "code_cache"] {
                // (by its words: a link on the way shows as another real path)
                let mut path = app.clone();
                for c in to.join(cache).components() {
                    match c {
                        Component::Normal(name) => path.push(name),
                        Component::ParentDir => drop(path.pop()),
                        _ => {}
                    }
                }
                if path.is_dir() && path.canonicalize().is_ok_and(|real| real == path) {
                    all.push(path);
                }
            }
        }
    }
    all.sort();
    all
}

/// The world's caches (AHL Settings' «Clear the cache»): compiled code, the package manager's parsed packages, the apps' caches; the apps' data stay.
pub fn clear_caches(at: &Layout) {
    let mut all = vec![at.home.join("dalvik-cache"), at.sys.join("system/package_cache")];
    all.extend(app_caches(at));
    for dir in all.iter().filter(|d| d.is_dir()) {
        empty(dir);
    }
    for package in std::fs::read_dir(&at.reg).into_iter().flatten().flatten().filter(|e| e.file_type().is_ok_and(|t| t.is_dir())) {
        let _ = Dir::at(&package.path()).and_then(|d| d.remove("oat"));
    }
    if let Ok(mut log) = File::options().append(true).create(true).open(at.log.join("broker.log")) {
        let _ = writeln!(log, "ahl: the world's caches cleared");
    }
}

fn empty(dir: &Path) {
    let Ok(d) = Dir::at(dir) else { return };
    for name in std::fs::read_dir(dir).into_iter().flatten().flatten().map(|e| e.file_name()) {
        let _ = name.to_str().map(|n| d.remove(n)); // (what cannot go stays)
    }
}

/// Until the package manager is done with a package's files: none is new any more, for two minutes at most.
pub fn settled(tree: &Path) {
    for _ in 0..120 {
        let new = SystemTime::now().checked_sub(Duration::from_secs(5)).and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map_or(0, |t| t.as_secs() as i64);
        if !changed_since(tree, new) {
            return;
        }
        std::thread::sleep(Duration::from_secs(1));
    }
}

fn changed_since(path: &Path, seconds: i64) -> bool {
    let Ok(m) = path.symlink_metadata() else { return false };
    m.ctime() > seconds || m.is_dir() && std::fs::read_dir(path).into_iter().flatten().flatten().any(|e| changed_since(&e.path(), seconds))
}

/// A folder of the desktop's user: XDG_KEY_DIR of the environment, else of user-dirs.dirs, as xdg-user-dir names it. None: it is not there, or the home itself.
pub fn folder(key: &str) -> Option<PathBuf> {
    let name = format!("XDG_{key}_DIR");
    let written = || {
        let all = std::fs::read_to_string(crate::user_dir("XDG_CONFIG_HOME", ".config").join("user-dirs.dirs")).ok()?;
        all.lines().rev().find_map(|l| l.strip_prefix(&name)?.strip_prefix("=\"")?.strip_suffix('"')).map(str::to_string)
    };
    let home = PathBuf::from(env("HOME")?);
    let named = env(&name).map(|v| v.to_string_lossy().into_owned()).or_else(written)?;
    let named = named.strip_prefix("$HOME").map_or_else(|| named.clone(), |rest| format!("{}{rest}", home.display()));
    let real = Path::new(&named).is_absolute().then(|| Path::new(&named).canonicalize().ok())??;
    let is = real.is_dir() && Some(&real) != home.canonicalize().ok().as_ref() && real != Path::new("/");
    // (the world has them in lists)
    (is && !real.to_string_lossy().contains([':', '\n'])).then_some(real)
}

/// The processes that have FILE open as descriptor NUMBER.
pub fn holders(number: u32, file: &Path) -> Vec<rustix::process::Pid> {
    let Ok(is) = file.metadata() else { return vec![] };
    let holds = |p: &i32| std::fs::metadata(format!("/proc/{p}/fd/{number}")).is_ok_and(|m| (m.dev(), m.ino()) == (is.dev(), is.ino()));
    let all = std::fs::read_dir("/proc").into_iter().flatten().flatten().filter_map(|e| e.file_name().to_str()?.parse::<i32>().ok());
    all.filter(holds).filter_map(rustix::process::Pid::from_raw).collect()
}

/// FD by a number that no program has for something of its own.
pub fn above_ten(fd: impl Into<OwnedFd>) -> Result<OwnedFd> {
    rustix::io::fcntl_dupfd_cloexec(fd.into(), 10).about("a descriptor")
}

/// FD as number N, which has to be free.
pub fn at_number(fd: impl Into<OwnedFd>, n: i32) -> Result<OwnedFd> {
    use std::os::fd::AsRawFd;
    let at = rustix::io::fcntl_dupfd_cloexec(fd.into(), n).about("a descriptor")?;
    if at.as_raw_fd() != n {
        return Err(base::Failed::new(format!("descriptor {n} is not free")));
    }
    Ok(at)
}

impl Install {
    pub fn broker_lock(&self) -> PathBuf {
        self.at.home.join("broker.lock")
    }
    /// Is there a broker, starting, serving or ending?
    pub fn running(&self) -> bool {
        is_locked(&self.broker_lock())
    }
    /// Its socket is there and its process lives (it holds run/alive.lock); a crashed one leaves the socket, and its sandbox holding broker.lock ends only a while
    /// later.
    pub fn serving(&self) -> bool {
        let alive = self.at.run.join("alive.lock");
        sandbox::is_socket(&self.at.run.join("sock/shell.sock")) && (!alive.exists() || is_locked(&alive))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ahl-data-{name}-{}", std::process::id()));
        std::fs::create_dir(&d).unwrap();
        d
    }

    #[test]
    fn another_layout_goes_aside_whole() {
        let d = dir("layout");
        let at = Layout::at(d.join("data"), None);
        assert_eq!(settle(&at).unwrap(), None);
        std::fs::write(at.home.join("app"), "").unwrap();
        // the machine went down while it was written
        std::fs::write(at.home.join("layout"), "").unwrap();
        assert_eq!(settle(&at).unwrap(), None);
        assert!(at.home.join("app").exists());
        std::fs::write(at.home.join("layout"), "other\n").unwrap();
        assert_eq!(settle(&at).unwrap(), Some(d.join("data.earlier-1")));
        assert!(d.join("data.earlier-1/app").exists() && !at.home.join("app").exists());
        assert_eq!(settle(&at).unwrap(), None);
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn an_apps_links_lead_nowhere() {
        let d = dir("caches");
        let at = Layout::at(d.canonicalize().unwrap().join("data"), None);
        for p in ["apps/a.b/root/data/cache", "apps/a.b/de/code_cache", "apps/c.d/ce", "other/cache"] {
            std::fs::create_dir_all(at.home.join(p)).unwrap();
        }
        std::os::unix::fs::symlink("root/data", at.apps.join("a.b/ce")).unwrap();
        std::os::unix::fs::symlink(at.home.join("other/cache"), at.apps.join("c.d/ce/cache")).unwrap();
        std::fs::write(at.home.join("other/cache/f"), "").unwrap();
        std::fs::write(at.apps.join("a.b/root/data/cache/f"), "").unwrap();
        std::fs::create_dir_all(&at.log).unwrap();
        assert_eq!(app_caches(&at), [at.apps.join("a.b/de/code_cache"), at.apps.join("a.b/root/data/cache")]);
        clear_caches(&at);
        assert!(!at.apps.join("a.b/root/data/cache/f").exists() && at.home.join("other/cache/f").exists());
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn a_lock_is_seen() {
        let d = dir("lock");
        let f = d.join("lock");
        assert!(!is_locked(&f));
        let held = lock(&f, FlockOperation::LockExclusive).unwrap().unwrap();
        assert!(is_locked(&f));
        drop(held);
        assert!(!is_locked(&f));
        std::fs::remove_dir_all(d).unwrap();
    }
}
