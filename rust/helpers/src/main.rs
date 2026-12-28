//! The helpers between Android's HALs or the broker and a service of the desktop that link no library of it (one that is loaded is in the process that needs it alone): one program, whose code is on the
//! disk and in the memory once, by the name it is called by (own/bin has a link for each). Every one is a process of its own.

#![forbid(unsafe_code)]

use std::ffi::{CString, OsStr};
use std::path::Path;
use std::process::ExitCode;

type Helper = fn() -> ExitCode;
/// (components/linux.sh makes the links by these lines)
const HELPERS: [(&str, Helper); 12] = [
    ("ahl_audio_pipewire", audio_pipewire::main),
    ("ahl_audio_pulse", audio_pulse::main),
    ("ahl_bluetooth", bluetooth::main),
    ("ahl_camera", camera::main),
    ("ahl_desktop", desktop::main),
    ("ahl_fprint", fprint::main),
    ("ahl_location", location::main),
    ("ahl_midi", midi::main),
    ("ahl_modem", modem::main),
    ("ahl_nfc", nfc::main),
    ("ahl_realtime", realtime::main),
    ("ahl_sensors", sensors::main),
];

fn main() -> ExitCode {
    let called = std::env::args_os().next().unwrap_or_default();
    let name = Path::new(&called).file_name().and_then(OsStr::to_str).unwrap_or("");
    let Some((name, helper)) = HELPERS.iter().find(|(n, _)| *n == name) else {
        HELPERS.iter().for_each(|(n, _)| println!("{n}"));
        return ExitCode::from(2);
    };
    // its name for who looks at the processes, however it was started
    if let Ok(n) = CString::new(*name) {
        let _ = rustix::thread::set_name(&n);
    }
    helper()
}
