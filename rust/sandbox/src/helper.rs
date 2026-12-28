//! helper NAME [ARG...]: a helper of a HAL (rust/README.md) in a sandbox of its own: the system's libraries, AHL's programs, no network, nothing
//! of the user or the world, and the one way to the desktop it is there for. Without ARG it says what the desktop has (device-world.sh); beside a HAL
//! it serves it (hal.rs), with the system calls of an app.

use crate::bwrap::{exec, real, Args};
use crate::render::app_filter;
use crate::{is_socket, mkdir, World};
use base::{env, helper, Failed, Result};
use std::ffi::{OsStr, OsString};
use std::path::PathBuf;
use std::process::Command;

/// The HAL's end of the socket (AHL_NFC_FD, AHL_BLUETOOTH_FD).
const FD: i32 = 9;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Helper {
    Bluetooth,
    Nfc,
}

impl Helper {
    fn of(name: &OsStr) -> Option<Helper> {
        [Helper::Bluetooth, Helper::Nfc].into_iter().find(|h| name == h.name())
    }

    fn name(self) -> &'static str {
        match self {
            Helper::Bluetooth => "bluetooth",
            Helper::Nfc => "nfc",
        }
    }

    /// Its program, if this tree has it.
    pub fn program(self, w: &World) -> Option<PathBuf> {
        Some(w.helper(&format!("ahl_{}", self.name()))).filter(|p| p.exists())
    }
}

/// In the place of this process: asked by the start of the world.
pub fn run(w: &World, name: &OsStr, args: &[OsString]) -> Result<()> {
    let helper = Helper::of(name).ok_or_else(|| Failed { status: 2, text: format!("helper: no helper {}", name.to_string_lossy()) })?;
    exec(None, sandbox(w, helper, args)?, false)
}

/// Beside this process, which goes on as the HAL.
pub fn beside(w: &World, which: Helper) -> Result<()> {
    let mut args = sandbox(w, which, &["serve".into()])?;
    let filter = args.inherit(app_filter(w)?)?;
    let (list, held) = args.into_list();
    let mut c = Command::new("bwrap");
    c.args(["--seccomp", &filter]).args(list);
    let r = helper::beside(FD, c);
    drop(held); // (the HAL does not inherit it)
    r
}

fn sandbox(w: &World, helper: Helper, args: &[OsString]) -> Result<Args> {
    let native = real(&w.native)?;
    let program = native.join("bin").join(format!("ahl_{}", helper.name()));
    let mut a = Args::new();
    // (the Bluetooth helper ends by itself with its HAL: it has links to close first)
    if helper != Helper::Bluetooth || args.is_empty() {
        a.options("--die-with-parent");
    }
    a.options("--unshare-all --unshare-user --disable-userns --cap-drop ALL");
    a.ro("/usr", "/usr");
    a.system_dirs();
    a.try_ro("/etc/ld.so.cache", "/etc/ld.so.cache");
    a.options("--proc /proc --dev /dev");
    a.ro(&native, &native);
    a.options("--chdir / --clearenv");
    // (libraries the AppImage brings along)
    a.set("LD_LIBRARY_PATH", native.join("lib"));
    match helper {
        Helper::Bluetooth => {
            const NAME: &str = "DBUS_SYSTEM_BUS_ADDRESS"; // the world's filtered one (host.sh)
            let address = env(NAME).unwrap_or("unix:path=/run/dbus/system_bus_socket".into());
            if let Some(bus) = bus_socket(&address).filter(|b| is_socket(b)) {
                a.rw(&bus, &bus);
            }
            a.set(NAME, &address);
            // the pairings this world made, the only ones an app may remove: kept there
            if !args.is_empty() {
                let kept = w.at.sys.join("misc/ahl_bluetooth");
                mkdir(&kept)?;
                a.rw(&kept, &kept);
                a.set("AHL_BLUETOOTH_BONDS", kept.join("bonds"));
            }
        }
        Helper::Nfc => {
            const NAME: &str = "PCSCLITE_CSOCK_NAME"; // pcsc-lite's own variable for another place of its socket
            let socket = env(NAME).map_or("/run/pcscd/pcscd.comm".into(), PathBuf::from);
            if is_socket(&socket) {
                a.rw(&socket, &socket);
            }
            a.set(NAME, &socket);
        }
    }
    a.inside(w)?;
    a.add(&[&program]);
    a.all(args.iter().cloned());
    Ok(a)
}

/// The socket of a D-Bus address: unix:path=SOCKET,...;...
fn bus_socket(address: &OsStr) -> Option<PathBuf> {
    let first = address.to_str()?.split(';').next()?.strip_prefix("unix:")?;
    first.split(',').find_map(|p| p.strip_prefix("path=")).map(PathBuf::from)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bus_addresses() {
        let socket = |a: &str| bus_socket(OsStr::new(a));
        assert_eq!(socket("unix:path=/run/bus"), Some("/run/bus".into()));
        assert_eq!(socket("unix:guid=1,path=/run/bus,x=y;unix:path=/other"), Some("/run/bus".into()));
        assert_eq!((socket("unix:abstract=/x"), socket("tcp:host=a,path=/x"), socket("")), (None, None, None));
    }
}
