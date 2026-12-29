//! AHL's data directory between the worlds.

use crate::Install;
use base::dir::Dir;
use base::layout::Layout;
use base::{env, About, Result};
use rustix::fs::{flock, FlockOperation};
use std::fs::File;
use std::os::fd::OwnedFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

/// The layout of the data directory (its file `layout`).
pub const LAYOUT: &str = "AHL 0.9.9 device world";

/// The file FILE of outside/ locked for this process and those that inherit it. wait: until it is free, else none while another has it.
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
    let layout = Dir::top(home)?.read("layout", 4096).unwrap_or_default();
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
        Dir::top(home)?.chmod(0o700)?;
        std::fs::rename(home, &to).about(home.display())?;
        aside = Some(to);
        Dir::top(home)?.chmod(0o700)?;
    }
    let new = Dir::top(home)?;
    new.put("layout", format!("{LAYOUT}\n").as_bytes())?;
    new.sync()?;
    Ok(aside)
}

/// What an AHL before outside/ (1.0 Beta 1) had in the data directory and is there now goes, so that nobody reads an old log or state. Not taken over: the world could
/// change it.
pub fn earlier_files(at: &Layout) -> Result<()> {
    const FILES: [(&str, &[&str]); 3] = [
        ("", &["start.lock", "updates", "backup"]),
        ("run", &["version", "update", "cmd.lock", "next.lock", "update.fifo", "check.fifo", "bus", "work"]),
        ("log", &["broker.log", "broker.log.1", "message.log", "splash.log", "update.log", "buses.log", "restore.log"]),
    ];
    let home = Dir::top(&at.home)?;
    for (dir, names) in FILES {
        // (a link in the place of one of the two is made a directory later)
        let below = if dir.is_empty() { None } else { home.below(dir).ok().flatten() };
        for name in names.iter().filter(|_| dir.is_empty() || below.is_some()) {
            below.as_ref().unwrap_or(&home).remove(name)?;
        }
    }
    Ok(())
}

/// The world's log begins anew; the run before stays as broker.log.1.
pub fn new_log(at: &Layout) -> Result<()> {
    let log = at.said.join("broker.log");
    if log.metadata().is_ok_and(|m| m.len() > 0) {
        std::fs::rename(&log, at.said.join("broker.log.1")).about(log.display())?;
    }
    File::create(&log).about(log.display()).map(|_| ())
}

/// The apps' cache directories, by their paths in the data directory. An app's own may be a link to its group's directory, and its ce and de links into its
/// root/: past those no link is followed (Dir::below), the app's own may lead anywhere.
pub fn app_caches(at: &Layout) -> Vec<PathBuf> {
    let mut all = vec![];
    let (Ok(home), Ok(real)) = (Dir::top(&at.home), at.home.canonicalize()) else { return all };
    let below = |p: PathBuf| p.canonicalize().ok()?.strip_prefix(&real).ok().map(Path::to_path_buf);
    for app in std::fs::read_dir(real.join("apps")).into_iter().flatten().flatten().filter_map(|e| below(e.path())) {
        for part in ["ce", "de"] {
            let to = std::fs::read_link(real.join(&app).join(part)).unwrap_or(part.into());
            for cache in ["cache", "code_cache"] {
                // (by its words, which do not lead out of the data directory: a link on the way is none of them)
                let mut path = app.clone();
                for c in to.join(cache).components() {
                    match c {
                        Component::Normal(name) => path.push(name),
                        Component::ParentDir => drop(path.pop()),
                        _ => {}
                    }
                }
                if path.starts_with("apps") && path.to_str().is_some_and(|p| matches!(home.below(p), Ok(Some(_)))) {
                    all.push(path);
                }
            }
        }
    }
    all.sort();
    all.dedup();
    all
}

/// The world's caches (AHL Settings' «Clear the cache»): compiled code, the package manager's parsed packages, the apps' caches; the apps' data stay.
pub fn clear_caches(at: &Layout) -> Result<()> {
    let home = Dir::top(&at.home)?;
    let mut all: Vec<PathBuf> = vec!["dalvik-cache".into(), "broker/system/package_cache".into()];
    all.extend(app_caches(at));
    for dir in all.iter().filter_map(|d| home.below(d.to_str()?).ok()?) {
        for (name, _) in dir.names()? {
            let _ = dir.remove(name); // (what cannot go stays)
        }
    }
    if let Ok(Some(packages)) = home.below("reg") {
        for (name, _) in packages.names()? {
            if let Some(Ok(Some(package))) = name.to_str().map(|n| packages.below(n)) {
                let _ = package.remove("oat");
            }
        }
    }
    eprintln!("ahl: the world's caches cleared");
    Ok(())
}

/// The directories in which the way to PATH looks up a name: whoever may write in one of them leads the way elsewhere.
fn way(path: &Path) -> Vec<PathBuf> {
    let (mut at, mut looked, mut links) = (PathBuf::from("/"), vec![], 0u32);
    let mut rest: Vec<_> = path.components().rev().map(|c| c.as_os_str().to_owned()).collect();
    while let Some(name) = rest.pop() {
        match Path::new(&name).components().next() {
            Some(Component::RootDir) => at = "/".into(),
            Some(Component::ParentDir) => drop(at.pop()),
            Some(Component::Normal(_)) => {
                looked.push(at.clone());
                match at.join(&name).read_link() {
                    Ok(to) if links < 40 => {
                        links += 1;
                        rest.extend(to.components().rev().map(|c| c.as_os_str().to_owned()));
                    }
                    _ => at.push(name),
                }
            }
            _ => {}
        }
    }
    looked
}

/// May the world not have FOLDER, for writing as it has the desktop's folders? One that is above the home, AHL's data or outside/, or in the latter, or has a link on
/// the way to one of them, is a way to what the world only reads. OTHERS: where else AHL leaves files that are run or read outside.
pub fn is_above(folder: &Path, at: &Layout, others: &[PathBuf]) -> bool {
    let home = env("HOME").map(PathBuf::from);
    let own = [&at.home, &at.outside].into_iter().chain(&home).chain(others);
    own.flat_map(|p| way(p)).any(|d| d.starts_with(folder)) || at.outside.canonicalize().is_ok_and(|o| folder.starts_with(o))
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
    let is = real.is_dir() && Some(&real) != home.canonicalize().ok().as_ref();
    // (the world has them in lists)
    (is && !real.to_string_lossy().contains([':', '\n'])).then_some(real)
}

/// The processes that have the file IS open as descriptor NUMBER.
pub fn holders(number: i32, is: &std::fs::Metadata) -> Vec<rustix::process::Pid> {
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

/// broker.lock, held: no world runs, and none starts meanwhile.
pub struct Lock {
    /// outside/broker.lock: this process' alone, for whoever has a lock's descriptor can open it
    pub own: OwnedFd,
    /// broker.lock in the data directory, which every process of the world's sandbox holds too: whoever is left of a broker that was killed keeps the next one away.
    /// An AHL before outside/ (1.0 Beta 1: another package of it, or the one an update replaced) has this one alone
    pub world: OwnedFd,
}
/// The number `ahl broker` and all in the world's sandbox have the latter by.
pub const WORLD: i32 = 7;

impl Lock {
    /// This process is the broker's: outside/broker.lock says so to broker_processes().
    pub fn mine(&self) -> Result<()> {
        use std::io::Write;
        let mut f = File::from(self.own.try_clone().about("broker.lock")?);
        f.set_len(0).and_then(|()| writeln!(f, "{}", std::process::id())).about("broker.lock")
    }
}

/// What the world is asked and asks for in one word is not longer.
const LONGEST_WORD: u64 = 256;

impl Install {
    pub fn data(&self) -> Result<Dir> {
        Dir::top(&self.at.home)
    }

    fn broker_lock(&self) -> PathBuf {
        self.at.outside.join("broker.lock")
    }

    pub fn lock_broker(&self, how: FlockOperation) -> Result<Option<Lock>> {
        let Some(own) = lock(&self.broker_lock(), how)? else { return Ok(None) };
        let world = self.data()?.lockable("broker.lock")?;
        let is = locked(&world, how).about("broker.lock")?;
        Ok(is.then(|| Lock { own: own.into(), world: world.into() }))
    }

    /// Is there a broker, starting, serving or ending?
    pub fn running(&self) -> bool {
        is_locked(&self.broker_lock()) || self.earlier_runs()
    }

    /// Is there one of an AHL before outside/, or what is left of one that was killed?
    pub fn earlier_runs(&self) -> bool {
        let other = || self.data()?.lockable("broker.lock").map(|f| matches!(locked(&f, FlockOperation::NonBlockingLockExclusive), Ok(false)));
        !is_locked(&self.broker_lock()) && other().unwrap_or(false)
    }

    /// `ahl broker` and all in its sandbox.
    pub fn broker_processes(&self) -> Vec<rustix::process::Pid> {
        let world = self.data().and_then(|d| d.lockable("broker.lock")).ok();
        let mut all = world.and_then(|f| f.metadata().ok()).map_or(vec![], |m| holders(WORLD, &m));
        // (one that has ended may have left its number to another process: that one has not the file)
        let own = std::fs::read_to_string(self.broker_lock()).ok().and_then(|t| t.trim().parse().ok()).and_then(rustix::process::Pid::from_raw);
        let has = |p: &rustix::process::Pid| {
            let fds = std::fs::read_dir(format!("/proc/{}/fd", p.as_raw_nonzero())).into_iter().flatten().flatten();
            fds.map(|f| f.path()).any(|f| sandbox::same(&f, &self.broker_lock()))
        };
        all.extend(own.filter(has));
        all
    }

    /// The file the broker's process holds locked while it lives, which the world makes.
    pub fn alive(&self) -> Option<File> {
        let run = self.data().ok()?.below("run").ok()??;
        run.kind("alive.lock").ok()??;
        run.lockable("alive.lock").ok()
    }

    /// Its socket is there and its process lives (it holds run/alive.lock); a crashed one leaves the socket, and its sandbox holding broker.lock ends only a while
    /// later.
    pub fn serving(&self) -> bool {
        let lives = |f: File| matches!(locked(&f, FlockOperation::NonBlockingLockExclusive), Ok(false));
        self.socket("shell.sock").is_some() && self.alive().is_none_or(lives)
    }

    /// The broker's socket NAME, held (base::dir::held): what the world has put there by that name is a socket of its own, or none.
    pub fn socket(&self, name: &str) -> Option<OwnedFd> {
        self.data().ok()?.socket(&format!("run/sock/{name}"))
    }

    /// What the world asks for by its file run/NAME, once: the file goes. It is a word (or a few) out of those the caller knows, never a path or a command.
    pub fn asked(&self, name: &str) -> Option<String> {
        let run = self.data().ok()?.below("run").ok()??;
        let text = run.read(name, LONGEST_WORD);
        let _ = run.remove(name);
        String::from_utf8(text?).ok()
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
        // out of the data directory: by words, by a link in the place of an app, of a cache
        std::fs::create_dir_all(d.join("mine/ce/cache")).unwrap();
        std::fs::write(d.join("mine/ce/cache/f"), "").unwrap();
        std::fs::create_dir(at.apps.join("e.f")).unwrap();
        std::os::unix::fs::symlink("../../../mine/ce", at.apps.join("e.f/ce")).unwrap();
        std::os::unix::fs::symlink("../other", at.apps.join("e.f/de")).unwrap();
        std::os::unix::fs::symlink(d.join("mine"), at.apps.join("g.h")).unwrap();
        std::os::unix::fs::symlink(d.join("mine"), at.home.join("dalvik-cache")).unwrap();
        std::os::unix::fs::symlink(&d, at.home.join("reg")).unwrap();
        std::fs::create_dir_all(d.join("mine/oat")).unwrap();
        assert_eq!(app_caches(&at), [PathBuf::from("apps/a.b/de/code_cache"), "apps/a.b/root/data/cache".into()]);
        clear_caches(&at).unwrap();
        assert!(!at.apps.join("a.b/root/data/cache/f").exists() && at.home.join("other/cache/f").exists());
        assert!(d.join("mine/ce/cache/f").exists() && d.join("mine/oat").exists());
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn what_an_earlier_one_left() {
        let d = dir("earlier");
        let at = Layout::at(d.join("data"), None);
        std::fs::create_dir_all(at.home.join("run/bus")).unwrap();
        std::fs::write(d.join("broker.log"), "mine").unwrap();
        std::fs::write(at.home.join("run/bus/session"), "").unwrap();
        std::os::unix::fs::symlink(&d, at.home.join("log")).unwrap();
        std::os::unix::fs::symlink(d.join("broker.log"), at.home.join("updates")).unwrap();
        earlier_files(&at).unwrap();
        assert!(d.join("broker.log").exists() && at.home.join("updates").symlink_metadata().is_err() && !at.home.join("run/bus").exists());
        std::fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn folders_above_what_is_ahls() {
        let d = dir("folders").canonicalize().unwrap();
        for p in ["share/docs", "real/deep/data", "links"] {
            std::fs::create_dir_all(d.join(p)).unwrap();
        }
        // AHL_HOME by a link, whose directory has nothing else to do with the data
        std::os::unix::fs::symlink("../real/deep", d.join("links/to")).unwrap();
        let at = Layout::at(d.join("links/to/data"), None);
        std::fs::create_dir_all(at.outside.join("bus")).unwrap();
        let no = |p: &str| is_above(&d.join(p), &at, &[d.join("menu/applications")]);
        assert!(["", "real", "real/deep", "links", "menu", "real/deep/data.outside", "real/deep/data.outside/bus"].iter().all(|p| no(p)));
        assert!(is_above(Path::new("/"), &at, &[]) && !no("share") && !no("share/docs") && !no("real/deep/data/storage"));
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
