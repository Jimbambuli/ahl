//! helper NAME [ARG...]: a helper of a HAL (rust/README.md) in a sandbox of its own: the system's libraries, AHL's programs, no network, nothing
//! of the user or the world, and the one way to the desktop it is there for. Without ARG it says what the desktop has (ahl world); beside a HAL
//! (hal.rs) or for the broker (midi, ahl.DesktopMidi) it serves it, with the system calls of an app. A helper with a real-time thread has ahl_realtime
//! outside to ask for it.

use crate::bwrap::{exec, real, Args};
use crate::render::app_filter;
use crate::{bus_address, bus_socket, is_socket, mkdir, World};
use base::{env, helper, About, Failed, Result};
use rustix::net::{socketpair, AddressFamily, SocketFlags, SocketType};
use rustix::thread::set_no_new_privs;
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// The HAL's end of the socket (AHL_AUDIO_FD, AHL_BLUETOOTH_FD, AHL_CAMERA_FD, AHL_NFC_FD).
pub const FD: i32 = 9;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Helper {
    AudioPipewire,
    AudioPulse,
    Bluetooth,
    Camera,
    Fprint,
    Location,
    Midi,
    Modem,
    Nfc,
    Sensors,
}

const ALL: [Helper; 10] = [
    Helper::AudioPipewire,
    Helper::AudioPulse,
    Helper::Bluetooth,
    Helper::Camera,
    Helper::Fprint,
    Helper::Location,
    Helper::Midi,
    Helper::Modem,
    Helper::Nfc,
    Helper::Sensors,
];

impl Helper {
    fn of(name: &OsStr) -> Option<Helper> {
        ALL.into_iter().find(|h| name == h.name())
    }

    fn name(self) -> &'static str {
        match self {
            Helper::AudioPipewire => "audio_pipewire",
            Helper::AudioPulse => "audio_pulse",
            Helper::Bluetooth => "bluetooth",
            Helper::Camera => "camera",
            Helper::Fprint => "fprint",
            Helper::Location => "location",
            Helper::Midi => "midi",
            Helper::Modem => "modem",
            Helper::Nfc => "nfc",
            Helper::Sensors => "sensors",
        }
    }

    /// PipeWire's cycles run on a thread of the helper's; PulseAudio has none.
    fn is_real_time(self) -> bool {
        matches!(self, Helper::AudioPipewire | Helper::Midi)
    }

    /// Its program, if this tree has it.
    pub fn program(self, w: &World) -> Option<PathBuf> {
        Some(w.helper(&format!("ahl_{}", self.name()))).filter(|p| p.exists())
    }
}

/// In the place of this process: asked by the start of the world.
pub fn run(w: &World, name: &OsStr, args: &[OsString]) -> Result<()> {
    let helper = Helper::of(name).ok_or_else(|| Failed { status: 2, text: format!("helper: no helper {}", name.to_string_lossy()) })?;
    let mut a = sandbox(w, helper, args)?;
    if !args.is_empty() {
        filters(w, helper, &mut a)?;
    }
    exec(None, a, false)
}

/// Beside this process, which goes on as the HAL.
pub fn beside(w: &World, which: Helper, place: helper::Place) -> Result<()> {
    let mut own = vec!["serve".into()];
    if which == Helper::Sensors {
        // those the world started with
        let list = std::fs::read_to_string(w.made.join("sensors")).unwrap_or_default();
        own.push(list.trim_end_matches('\n').into());
    }
    let mut args = sandbox(w, which, &own)?;
    filters(w, which, &mut args)?;
    let (list, held) = args.into_list();
    let mut c = Command::new("bwrap");
    c.args(list);
    let r = helper::beside(place, c);
    drop(held); // (the HAL does not inherit it)
    r
}

/// The system calls of an app; of a helper in the world's pid namespace without those that reach another process.
fn filters(w: &World, helper: Helper, a: &mut Args) -> Result<()> {
    let mut all = vec![app_filter(w)?];
    if helper.is_real_time() {
        let f = w.made.join("alone-seccomp.bpf");
        all.push(File::open(&f).about(f.display())?);
    }
    for f in all {
        let fd = a.inherit(f)?;
        a.first(&[&"--add-seccomp-fd", &fd]);
    }
    Ok(())
}

fn sandbox(w: &World, helper: Helper, args: &[OsString]) -> Result<Args> {
    let native = real(&w.native)?;
    let program = native.join("bin").join(format!("ahl_{}", helper.name()));
    let mut a = Args::new();
    // (the Bluetooth helper ends by itself with its HAL: it has links to close first)
    if helper != Helper::Bluetooth || args.is_empty() {
        a.options("--die-with-parent");
    }
    // One with a real-time thread is in the world's pid namespace: the Realtime portal knows the threads of no other. It has no /proc, where it would see
    // the world's processes; its own user namespace closes their memory to it, its filter and pw::alone signals to them
    a.options(match helper.is_real_time() {
        true => "--unshare-user --unshare-ipc --unshare-net --unshare-uts --unshare-cgroup-try",
        false => "--unshare-all --unshare-user --proc /proc",
    });
    a.options("--disable-userns --cap-drop ALL --dev /dev");
    a.ro("/usr", "/usr");
    a.system_dirs();
    a.try_ro("/etc/ld.so.cache", "/etc/ld.so.cache");
    a.ro(&native, &native);
    a.options("--chdir / --clearenv");
    // (libraries the AppImage brings along; the sound servers' are the desktop's)
    if !matches!(helper, Helper::AudioPipewire | Helper::AudioPulse | Helper::Midi) {
        a.set("LD_LIBRARY_PATH", native.join("lib"));
    }
    match helper {
        Helper::AudioPipewire | Helper::Midi => {
            a.try_ro("/etc/pipewire", "/etc/pipewire");
            sound(&mut a, "AHL_PIPEWIRE", "PIPEWIRE_REMOTE", "")?;
            if !args.is_empty() {
                realtime(w, &mut a)?;
            }
        }
        Helper::AudioPulse => {
            a.try_ro("/etc/pulse", "/etc/pulse");
            sound(&mut a, "AHL_PULSE", "PULSE_SERVER", "unix:")?;
        }
        Helper::Bluetooth => {
            bus(w, &mut a, helper, "DBUS_SYSTEM_BUS_ADDRESS");
            // the pairings this world made, the only ones an app may remove: kept there
            if !args.is_empty() {
                let kept = w.at.sys.join("misc/ahl_bluetooth");
                mkdir(&kept)?;
                a.rw(&kept, &kept);
                a.set("AHL_BLUETOOTH_BONDS", kept.join("bonds"));
            }
        }
        // only cameras: PipeWire's socket is not in the sandbox, its connections come from outside
        Helper::Camera => {
            a.try_ro("/etc/pipewire", "/etc/pipewire");
            if let Some(socket) = env("AHL_PIPEWIRE") {
                let mut c = w.command(&w.helper("ahl"));
                c.args(["sandbox", "connect"]).arg(socket);
                let fd = outside(&mut a, c, "the connections to PipeWire")?;
                a.set("AHL_PIPEWIRE_FD", fd);
            }
            no_buses(&mut a);
        }
        Helper::Fprint | Helper::Modem => bus(w, &mut a, helper, "DBUS_SYSTEM_BUS_ADDRESS"),
        // iio-sensor-proxy, or SensorFW
        Helper::Sensors => {
            bus(w, &mut a, helper, "DBUS_SYSTEM_BUS_ADDRESS");
            const NAME: &str = "SENSORFW_SOCKET_PATH";
            let socket = env(NAME).map_or("/run/sensord.sock".into(), PathBuf::from);
            if is_socket(&socket) {
                a.rw(&socket, &socket);
            }
            a.set(NAME, &socket);
        }
        // the location portal, or the place set by hand: the broker's file, in a directory of its own because it is replaced
        Helper::Location => {
            bus(w, &mut a, helper, "DBUS_SESSION_BUS_ADDRESS");
            let place = w.at.sys.join(PLACE);
            let dir = place.parent().unwrap_or(&place);
            mkdir(dir)?;
            a.ro(dir, dir);
            a.set("AHL_LOCATION_CONF", &place);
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

/// The desktop's place as AHL Settings has it (ahl.HostLocation), below the world's /data.
pub const PLACE: &str = "misc/ahl_location/place";

/// The helper's own bus, as the library's VARIABLE.
fn bus(w: &World, a: &mut Args, helper: Helper, variable: &str) {
    let address = bus_address(w, helper.name(), variable);
    if let Some(bus) = bus_socket(&address).filter(|b| is_socket(b)) {
        a.rw(&bus, &bus);
    }
    a.set(variable, &address);
}

/// The sound server's socket, the one the start has named (FROM), as the library's variable TO.
fn sound(a: &mut Args, from: &str, to: &str, before: &str) -> Result<()> {
    if let Some(socket) = env(from).filter(|s| is_socket(Path::new(s))) {
        a.rw(&socket, &socket);
        let mut address = OsString::from(before);
        address.push(&socket);
        a.set(to, address);
    }
    no_buses(a);
    Ok(())
}

/// The sound servers' libraries look for them.
fn no_buses(a: &mut Args) {
    a.try_ro("/etc/machine-id", "/etc/machine-id");
    a.set("DBUS_SESSION_BUS_ADDRESS", "disabled:");
    a.set("DBUS_SYSTEM_BUS_ADDRESS", "disabled:");
}

/// PROGRAM beside the sandbox, a socket pair between them: the number of the helper's end; the other is PROGRAM's standard input.
fn outside(a: &mut Args, mut program: Command, what: &str) -> Result<String> {
    let (own, other) = socketpair(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket pair")?;
    // (the environment may be the broker's, whose libraries are the device's)
    program.env_remove("LD_PRELOAD").env_remove("LD_LIBRARY_PATH").stdin(Stdio::from(other)).stdout(Stdio::null());
    set_no_new_privs(true).about("no_new_privs")?;
    program.spawn().about(what)?;
    a.inherit(own)
}

/// ahl_realtime beside the sandbox, whose end of the socket the helper inherits. Without it the sound has the priority of any program.
fn realtime(w: &World, a: &mut Args) -> Result<()> {
    let program = w.helper("ahl_realtime");
    if !program.exists() {
        return Ok(());
    }
    let fd = outside(a, Command::new(program), "ahl_realtime")?;
    a.set("AHL_REALTIME_FD", fd);
    Ok(())
}
