//! AHL's own window (ahl_splash): how far a start is, or the mark that one failed.

use crate::Install;
use base::env;
use std::fs::File;
use std::path::Path;
use std::process::{Child, Stdio};

/// The picture of AHL's name and version, in the tree (tools/logo-text.py).
pub const TEXT: &str = "data/logo-text.pgm";

/// Is there a place for a window? (AHL_SPLASH=0: none, for tests)
pub fn possible() -> bool {
    std::env::var_os("AHL_SPLASH").is_none_or(|s| s != "0") && env("WAYLAND_DISPLAY").is_some()
}

/// The window that shows what STATUS tells, a file open to read; NAME: whose processes these are.
pub fn open(ahl: &Install, name: &Path, status: File, errors: Stdio) -> std::io::Result<Child> {
    ahl.program("ahl_splash").arg(name).arg(ahl.tree.join(TEXT)).stdin(status).stdout(Stdio::null()).stderr(errors).spawn()
}

/// The mark, until it is closed.
pub fn failed(ahl: &Install) {
    if !possible() {
        return;
    }
    let file = ahl.at.outside.join(format!("window-{}", std::process::id()));
    let _ = std::fs::write(&file, "error\n").and_then(|_| open(ahl, &file, File::open(&file)?, Stdio::null())).and_then(|mut c| c.wait());
    let _ = std::fs::remove_file(&file);
}
