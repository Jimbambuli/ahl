//! The folders of the desktop's user that the world shows.

use crate::{exists_line, own_settings};
use base::env;
use std::ffi::OsString;
use std::path::{Path, PathBuf};

pub struct Folder {
    /// its name in the shared storage
    pub name: &'static str,
    pub desktop: PathBuf,
    /// not switched off in AHL Settings
    pub shown: bool,
}

pub struct Folders(pub Vec<Folder>);

/// Android's name, XDG's, AHL Settings'
const NAMES: [(&str, &str, &str); 5] = [
    ("Download", "DOWNLOAD", "downloads"),
    ("Documents", "DOCUMENTS", "documents"),
    ("Pictures", "PICTURES", "pictures"),
    ("Music", "MUSIC", "music"),
    ("Movies", "VIDEOS", "videos"),
];

impl Folders {
    pub fn of_desktop(sys: &Path) -> Folders {
        let known = NAMES.iter().filter_map(|(name, xdg, key)| Some((name, key, xdg_dir(xdg)?)));
        let off = |key: &str| exists_line(&own_settings(sys), &format!("io.github.jimbambuli.ahl.settings {key} off"));
        Folders(known.map(|(name, key, desktop)| Folder { name, desktop, shown: !off(key) }).collect())
    }

    /// PREFIX NAME=DESKTOP:..., of all folders or the shown ones
    pub fn list(&self, prefix: &str, shown: bool) -> OsString {
        let mut out = OsString::new();
        for f in self.0.iter().filter(|f| f.shown || !shown) {
            if !out.is_empty() {
                out.push(":");
            }
            out.push(format!("{prefix}{}=", f.name));
            out.push(&f.desktop);
        }
        out
    }
}

/// The folder XDG_KEY_DIR of the environment, else of user-dirs.dirs, as xdg-user-dir names it: none where it is the home itself or a path that
/// the lists of folders cannot hold.
fn xdg_dir(key: &str) -> Option<PathBuf> {
    let (name, home) = (format!("XDG_{key}_DIR"), PathBuf::from(env("HOME").unwrap_or_default()));
    let named = env(&name).and_then(|v| v.into_string().ok()).or_else(|| {
        let config = env("XDG_CONFIG_HOME").map_or_else(|| home.join(".config"), PathBuf::from);
        let all = std::fs::read_to_string(config.join("user-dirs.dirs")).ok()?;
        all.lines().rev().find_map(|l| Some(l.strip_prefix(&format!("{name}=\""))?.strip_suffix('"')?.to_string()))
    })?;
    let dir = match named.strip_prefix("$HOME") {
        Some(rest) => PathBuf::from(format!("{}{rest}", home.display())),
        None => named.into(),
    };
    let real = dir.is_absolute().then(|| dir.canonicalize().ok())??;
    let is = real.is_dir() && home.canonicalize().ok().as_deref() != Some(&*real) && real != Path::new("/") && !real.to_str()?.contains([':', '\n']);
    is.then_some(real)
}
