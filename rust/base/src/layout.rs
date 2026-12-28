//! The paths of AHL's data directory, as broker/layout.sh names them for the scripts (what each is: there).

use crate::env;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

pub struct Layout {
    pub home: PathBuf,
    pub reg: PathBuf,
    pub apps: PathBuf,
    pub sys: PathBuf,
    pub store: PathBuf,
    pub log: PathBuf,
    pub run: PathBuf,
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
