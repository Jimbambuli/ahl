//! The sound the world gets, as sockets, where the caller has not named it (AHL_PIPEWIRE; empty: none).

use crate::Install;
use base::{env, wait};
use std::ffi::OsString;
use std::io::Read;
use std::os::fd::AsFd;
use std::path::{Path, PathBuf};
use std::process::{Child, Stdio};
use std::time::{Duration, Instant};

pub struct Sound {
    pipewire: Option<PathBuf>,
    pulse: Pulse,
}

/// PulseAudio where there is no PipeWire, or beside one that has only the cameras and the screen: its server says who it is.
enum Pulse {
    Is(Option<PathBuf>),
    Asked { server: PathBuf, child: Child, end: Instant },
}

/// Asked beside the start.
pub fn ask(ahl: &Install) -> Sound {
    let run = PathBuf::from(env("XDG_RUNTIME_DIR").unwrap_or_default());
    let desktops = Some(run.join("pipewire-0")).filter(|s| sandbox::is_socket(s));
    let named = |name: &str| std::env::var_os(name).map(|n| Some(n).filter(|n| !n.is_empty()).map(PathBuf::from));
    let pulse = match (named("AHL_PULSE"), named("AHL_PIPEWIRE")) {
        (Some(pulse), _) => Pulse::Is(pulse),
        (None, Some(_)) => Pulse::Is(None),
        (None, None) => pulse(ahl, &run, desktops.is_some()),
    };
    Sound { pipewire: named("AHL_PIPEWIRE").unwrap_or(desktops), pulse }
}

fn pulse(ahl: &Install, run: &Path, pipewire: bool) -> Pulse {
    let server = env("PULSE_SERVER").and_then(|s| s.into_string().ok()).map(|s| PathBuf::from(s.strip_prefix("unix:").unwrap_or(&s)));
    let server = server.unwrap_or_else(|| run.join("pulse/native"));
    if !sandbox::is_socket(&server) {
        return Pulse::Is(None);
    }
    if !pipewire {
        return Pulse::Is(Some(server));
    }
    let mut address = OsString::from("unix:");
    address.push(&server);
    let mut c = ahl.program("ahl_audio_pulse");
    c.arg("--server").env("PULSE_SERVER", address).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    match c.spawn() {
        Ok(child) => Pulse::Asked { server, child, end: Instant::now() + Duration::from_secs(2) },
        Err(_) => Pulse::Is(None),
    }
}

impl Sound {
    /// The sockets of PipeWire and PulseAudio. PipeWire's own PulseAudio says so; a server that does not answer plays nothing.
    pub fn sockets(self) -> (Option<PathBuf>, Option<PathBuf>) {
        let pulse = match self.pulse {
            Pulse::Is(server) => server,
            Pulse::Asked { server, mut child, end } => {
                let said = answer(&mut child, end);
                Some(server).filter(|_| !said.trim().is_empty() && !said.contains("PipeWire"))
            }
        };
        (self.pipewire, pulse)
    }
}

/// What CHILD says until END, when it ends if it has not.
pub fn answer(child: &mut Child, end: Instant) -> String {
    let mut all = vec![];
    if let Some(mut out) = child.stdout.take() {
        let mut part = [0; 4096];
        while wait::any(&[out.as_fd()], Some(end)).is_ok_and(|r| r[0].input) {
            match out.read(&mut part) {
                Ok(n) if n > 0 => all.extend(&part[..n]),
                _ => break,
            }
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    String::from_utf8_lossy(&all).into_owned()
}
