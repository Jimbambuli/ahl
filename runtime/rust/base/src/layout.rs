//! The one place that names the paths of AHL's data directory. All in one file system: the sandboxes' views have hard links of sockets.
//! Whatever is in it the Android world may change, also into links: what is outside the world's sandbox (rust/host, rust/ahl) reads and writes there by dir()
//! alone. What only that side writes, or trusts, is in a directory of its own beside it (`outside`).
//! Beside those below: links/ (a link to the menu entry of each app dragged to the desktop), dalvik-cache/, keychain/, resource-cache/ and
//! shared_relro/ (SHARED), and the file `layout`, the layout of the directory (host/src/data.rs).

use crate::dir::Dir;
use crate::{env, Failed, Result};
use std::ffi::OsString;
use std::path::{Path, PathBuf};

#[derive(Clone)]
pub struct Layout {
    /// $XDG_DATA_HOME/ahl, or AHL_HOME
    pub home: PathBuf,
    /// installed packages (Android's /data/app)
    pub reg: PathBuf,
    /// apps/PKG/: an app's data: ce/, de/, prof/, root/ (its /data), gpu/ (its render server's shader cache). root/ and gpu/ of the system's
    /// packages are in apps/sys/, those of a shared user id in apps/uid-UID/
    pub apps: PathBuf,
    /// broker/: the Android world's /data (system/: the system services' state)
    pub sys: PathBuf,
    /// the shared storage of each user: storage/N is /storage/emulated/N
    pub store: PathBuf,
    /// PKG.log, system.log, the native services' logs. PKG.log begins anew with each world (the run before: NAME.log.1), as broker.log in `said`;
    /// shell-CMD.log there with each command
    pub log: PathBuf,
    /// only what lives while the broker runs (sockets, locks)
    pub run: PathBuf,
    /// the shell's /data (ahl sandbox am)
    pub shell: PathBuf,
    /// HOME.outside, which the world sees read only: the locks, `version`, `update`, the state of the updates and the last backup, the filtered buses
    /// (bus/), requests' pipes. (On NFS the world cannot lock cmd.lock, which it has for reading alone: there it does not end by itself.) Not in the data directory: whoever may write there puts another directory in its place, a mount point of his or not
    pub outside: PathBuf,
    /// outside/log: broker.log, message.log, shell-CMD.log and the other logs written there
    pub said: PathBuf,
}

/// The world's /data directories that are directly in the data directory, by their last name.
pub const SHARED: [&str; 4] = ["dalvik-cache", "misc/keychain", "resource-cache", "misc/shared_relro"];

impl Layout {
    /// Of AHL_RUN, the run directory in it, else AHL_HOME, else the user's.
    pub fn of_environment() -> Layout {
        let run = env("AHL_RUN").map(PathBuf::from);
        let home = match (&run, env("AHL_HOME")) {
            (Some(run), _) => run.parent().unwrap_or(Path::new("/")).to_path_buf(),
            (None, Some(home)) => home.into(),
            (None, None) => match env("XDG_DATA_HOME") {
                Some(data) => PathBuf::from(data).join("ahl"),
                None => PathBuf::from(env("HOME").unwrap_or_default()).join(".local/share/ahl"),
            },
        };
        Layout::at(home, run)
    }

    /// Of the data directory HOME; run: another run directory than its own.
    pub fn at(home: PathBuf, run: Option<PathBuf>) -> Layout {
        let at = |name: &str| home.join(name);
        let mut outside = home.clone().into_os_string();
        outside.push(".outside");
        let outside = PathBuf::from(outside);
        Layout {
            reg: at("reg"),
            apps: at("apps"),
            sys: at("broker"),
            store: at("storage"),
            log: at("log"),
            run: run.unwrap_or_else(|| at("run")),
            shell: at("shell"),
            said: outside.join("log"),
            outside,
            home,
        }
    }

    /// PATH below the data directory, or it itself, made where it is missing; a link in its place or on the way is an error.
    pub fn dir(&self, path: &Path) -> Result<Dir> {
        let top = Dir::top(&self.home)?;
        match path.strip_prefix(&self.home).ok().and_then(Path::to_str) {
            Some("") => Ok(top),
            Some(below) => top.make(below, 0o777),
            None => Err(Failed::new(format!("{} is not in {}", path.display(), self.home.display()))),
        }
    }

    /// A view of the sandboxes, made anew while the broker runs.
    pub fn view(&self, name: &str) -> PathBuf {
        self.home.join(format!("run-{name}"))
    }

    /// As the programs started here find it in their environment.
    pub fn environment(&self) -> Vec<(&'static str, OsString)> {
        let of = |p: &Path| p.as_os_str().to_owned();
        vec![
            ("AHL_HOME", of(&self.home)),
            ("AHL_REG", of(&self.reg)),
            ("AHL_APPS", of(&self.apps)),
            ("AHL_SYS", of(&self.sys)),
            ("AHL_STORE", of(&self.store)),
            ("AHL_LOG", of(&self.log)),
            ("AHL_RUN", of(&self.run)),
            ("AHL_SHELL", of(&self.shell)),
            ("AHL_OUTSIDE", of(&self.outside)),
            ("AHL_VIEW", of(&self.view(""))),
        ]
    }
}
