//! The one place that names the paths of AHL's data directory. All in one file system: the sandboxes' views have hard links of sockets.
//! Beside those below: links/ (a link to the menu entry of each app dragged to the desktop), dalvik-cache/, keychain/, resource-cache/ and
//! shared_relro/ (SHARED), and the file `layout`, the layout of the directory (host/src/data.rs).

use crate::env;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

#[derive(Clone)]
pub struct Layout {
    /// $XDG_DATA_HOME/ahl, or AHL_HOME
    pub home: PathBuf,
    /// installed packages (Android's /data/app)
    pub reg: PathBuf,
    /// apps/PKG/: an app's data: ce/, de/, prof/, root/ (its /data), gpu/ (its render server's shader cache); system and shared-uid packages are in a group's
    /// directory (apps/sys/pkg/PKG, apps/uid-UID/PKG)
    pub apps: PathBuf,
    /// broker/: the Android world's /data (system/: the system services' state)
    pub sys: PathBuf,
    /// the shared storage of each user: storage/N is /storage/emulated/N
    pub store: PathBuf,
    /// broker.log, shell-CMD.log, PKG.log, system.log, the native services' logs. broker.log and PKG.log begin anew with each broker (the run before:
    /// NAME.log.1), shell-CMD.log with each command
    pub log: PathBuf,
    /// only what lives while the broker runs (sockets, locks)
    pub run: PathBuf,
    /// the shell's /data (ahl sandbox am)
    pub shell: PathBuf,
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
        Layout {
            reg: at("reg"),
            apps: at("apps"),
            sys: at("broker"),
            store: at("storage"),
            log: at("log"),
            run: run.unwrap_or_else(|| at("run")),
            shell: at("shell"),
            home,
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
            ("AHL_VIEW", of(&self.view(""))),
        ]
    }
}
