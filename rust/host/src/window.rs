//! A window of AHL's own (ahl_splash) for one message or question.

use crate::Install;
use base::env;
use std::path::Path;
use std::process::{Child, Stdio};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Answer {
    /// its button was pressed
    Pressed,
    Closed,
    /// there was no window: no display, no GTK
    None,
}

/// Is there a place for a window? (AHL_SPLASH=0: none, for tests)
pub fn possible() -> bool {
    std::env::var_os("AHL_SPLASH").is_none_or(|s| s != "0") && (env("WAYLAND_DISPLAY").is_some() || env("DISPLAY").is_some())
}

/// The window that shows what STATUS, a file, tells.
pub fn open(ahl: &Install, status: &Path, errors: Stdio) -> std::io::Result<Child> {
    let file = std::fs::File::open(status)?;
    ahl.program("ahl_splash").arg(status).arg(&ahl.version).stdin(file).stdout(Stdio::null()).stderr(errors).spawn()
}

/// Shows LINE (splash/src/status.rs) until the window is closed.
pub fn show(ahl: &Install, line: &str) -> Answer {
    if !possible() {
        return Answer::None;
    }
    let file = ahl.at.home.join(format!("window-{}", std::process::id()));
    let shown = std::fs::write(&file, format!("{line}\n")).and_then(|_| open(ahl, &file, Stdio::null())).and_then(|mut c| c.wait());
    let _ = std::fs::remove_file(&file);
    match shown.map(|s| s.code()) {
        Ok(Some(10)) => Answer::Pressed,
        Ok(Some(0) | None) => Answer::Closed, // (ended by a signal: it was there)
        _ => Answer::None,
    }
}
