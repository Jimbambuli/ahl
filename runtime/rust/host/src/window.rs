//! AHL's own window (ahl_splash): how far a start is, or the mark that one failed.

use crate::Install;
use base::env;
use std::ffi::OsStr;
use std::fs::File;
use std::path::Path;
use std::process::{Child, Stdio};

/// The picture of AHL's name and version, in the tree (tools/logo-text.py).
pub const TEXT: &str = "data/logo-text.pgm";

/// The times of a start, for a computer that has none of its own yet.
const TIMES: &str = "data/splash-times.txt";

const TOKEN: &str = "XDG_ACTIVATION_TOKEN";

/// Is there a place for a window? (AHL_SPLASH=0: none, for tests)
pub fn possible() -> bool {
    std::env::var_os("AHL_SPLASH").is_none_or(|s| s != "0") && env("WAYLAND_DISPLAY").is_some()
}

/// The window that shows what STATUS tells, a file open to read; NAME: whose processes these are; TOKEN: the launcher's activation token, which is good for one
/// window; TIMES: the file of how long the last starts took. Its standard output: a token for the app's.
pub fn open(ahl: &Install, name: &Path, status: File, errors: Stdio, token: Option<&OsStr>, times: Option<&Path>) -> std::io::Result<Child> {
    let mut c = ahl.program("ahl_splash");
    c.env_remove(TOKEN).envs(token.map(|t| (TOKEN, t)));
    c.arg(name).arg(ahl.tree.join(TEXT)).args(times).args(times.map(|_| ahl.tree.join(TIMES))).stdin(status).stdout(Stdio::piped()).stderr(errors).spawn()
}

/// The mark, until it is closed.
pub fn failed(ahl: &Install) {
    if !possible() {
        return;
    }
    let file = ahl.at.outside.join(format!("window-{}", std::process::id()));
    let _ = std::fs::write(&file, "error\n").and_then(|_| open(ahl, &file, File::open(&file)?, Stdio::null(), None, None)).and_then(|mut c| c.wait());
    let _ = std::fs::remove_file(&file);
}
