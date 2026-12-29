//! hal SOCK UID PROGRAM ARG...: an unchanged program of the device build (bionic) as uid UID in a sandbox of its own with the device's
//! layout, the broker's service manager socket SOCK at /dev/socket/rpc_servicemanager; no network, nothing of the user. What a service
//! has beyond that ahl.Hals says in the environment (AHL_HAL_*), from its rc file.

use crate::bwrap::{exec, Args, DEVICE_PATH};
use crate::helper::{beside, Helper};
use crate::render::Server;
use crate::{is_socket, lines, mkdir, pair, World};
use base::{env, About, Failed, Result};
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Command;

fn has(name: &str) -> bool {
    env(name).is_some()
}
fn words(name: &str) -> Vec<String> {
    env(name).map(|v| v.to_string_lossy().split_whitespace().map(String::from).collect()).unwrap_or_default()
}

pub fn run(w: &World, sock: &Path, uid: &OsStr, program: &[OsString]) -> Result<()> {
    let name = sock.file_name().and_then(OsStr::to_str).ok_or_else(|| Failed::new("hal: a socket's path"))?;
    let name = name.strip_suffix(".sock").unwrap_or(name);
    // a native service of init's group graphics gets a render server of its own instead of /dev/dri
    let gpu = match has("AHL_HAL_GPU") {
        true => Some(Server::start(w, w.at.view(&format!("venus-{name}")), &w.at.home.join(format!("venus-cache/run-venus-{name}")))?),
        false => None,
    };

    // its /data directories that init.rc (in its arguments) or AHL_HAL_DATA names: its own, kept in the world's /data; /data/app is the registry, read only
    let named = words("AHL_HAL_DATA");
    let mut data: Vec<&str> = program.iter().filter_map(|a| a.to_str()).chain(named.iter().map(String::as_str)).collect();
    data.retain(|a| a.starts_with("/data/") && *a != "/data/app");
    for d in &data {
        mkdir(&w.data(d))?;
    }
    let sockets = words("AHL_HAL_SOCKETS");
    let socket_dir = init_sockets(w, name, &sockets)?;

    // what gives the service a socket at fd 9: its helper, in a sandbox of its own beside it or, outside, the command that starts the sandbox
    let boxed = [("AHL_HAL_BLUETOOTH", Helper::Bluetooth), ("AHL_HAL_NFC", Helper::Nfc)].into_iter().find(|(switch, h)| has(switch) && h.program(w).is_some());
    let helper = helper(w)?;
    let mut variables = variables(w, program)?;
    let wayland = wayland();
    if wayland.is_some() {
        variables.push("WAYLAND_DISPLAY=/run/ahl/wayland".into());
    }
    if let Some(gpu) = &gpu {
        gpu.ready()?;
    }

    let mut a = Args::new();
    // Namespaces, no capability. A service that signals every uid's processes or tells them by their pid (AHL_HAL_PIDS: lmkd, tombstoned) is in the world's
    // pid namespace with its /proc, every other in one of its own; the network only for one of init's group inet
    let pids = has("AHL_HAL_PIDS");
    a.options("--die-with-parent --new-session");
    a.options(match pids {
        true => "--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try",
        false => "--unshare-all --hostname localhost",
    });
    if has("AHL_HAL_NET") {
        a.options("--share-net");
    }
    a.options("--cap-drop ALL");
    // the partitions
    a.ro(w.device.join("system"), "/system");
    a.ro(w.device.join("vendor"), "/vendor");
    a.ro(w.public.join("product"), "/product");
    a.link("system/system_ext", "/system_ext");
    a.link("/system/bin", "/bin");
    a.options(if pids { "--bind /proc /proc" } else { "--proc /proc" });
    a.options("--dev /dev");
    if let Some(d) = &socket_dir {
        a.rw(d, "/dev/socket");
    }
    // what it has of /data
    for d in &data {
        a.rw(w.data(d), d);
    }
    if named.iter().any(|d| d == "/data/app") {
        a.ro(w.at.reg.canonicalize().about(w.at.reg.display())?, "/data/app");
    }
    if has("AHL_HAL_ALL_DATA") {
        all_data(w, &mut a)?;
    }
    // what every process of the world reads, and the sockets it speaks to
    a.ro(w.device.join("apex"), "/apex");
    a.ro(w.public.join("linkerconfig"), "/linkerconfig");
    w.socket(&mut a, "logdw");
    w.socket(&mut a, "statsdw");
    // (as on a device without HIDL services: libhidl only checks it is there, keystore2 dereferences a null manager without it)
    a.options("--dev-bind /dev/null /dev/hwbinder");
    w.flags(&mut a);
    a.ro(&w.props, "/dev/__properties__");
    a.rw(sock, "/dev/socket/rpc_servicemanager");
    a.add(&[&"--unshare-user", &"--disable-userns", &"--uid", &uid, &"--gid", &uid]);
    if let Some(gpu) = &gpu {
        a.rw(gpu.socket(), "/dev/socket/venus");
    }
    // (all may set properties: those AOSP's policy lets their domain set)
    a.rw(w.made.join("socket/property_service"), "/dev/socket/property_service");
    // (a test's meminfo for lmkd, tests/smoke/lmkdswap.sh, never set otherwise)
    if let (true, Some(m)) = (pids, env("AHL_TEST_MEMINFO")) {
        a.ro(m, "/proc/meminfo");
    }
    // the composer (AHL_HAL_DISPLAY): the broker's sockets for input and tasks, and its display, the desktop's Wayland socket
    if has("AHL_HAL_DISPLAY") {
        a.rw(w.at.view("desktop"), "/dev/socket/desktop");
    }
    if let Some(s) = &wayland {
        a.rw(s, "/run/ahl/wayland");
    }
    a.inside(w)?;

    a.options("--clearenv");
    a.set("PATH", DEVICE_PATH);
    for v in &variables {
        let (name, value) = pair(v);
        a.set(name, value);
    }
    if !sockets.is_empty() {
        a.add(&[&"/system/bin/ahl_init_sockets"]);
        a.all(sockets.into_iter().map(OsString::from));
        a.add(&[&"--"]);
    }
    a.all(program.iter().cloned());
    if helper.is_some() || boxed.is_some() {
        // (bwrap itself sets it for the service)
        rustix::thread::set_no_new_privs(true).about("no_new_privs")?;
    }
    if let Some((_, h)) = boxed {
        beside(w, h)?;
    }
    exec(helper, a, false)
}

/// init's sockets of a service (NAME:TYPE:MODE:...): made in its sandbox at /dev/socket/NAME before its program runs
/// (android_get_control_socket compares that path), in a directory of the world's that is returned, with links where the world looks.
fn init_sockets(w: &World, service: &str, sockets: &[String]) -> Result<Option<PathBuf>> {
    if sockets.is_empty() {
        return Ok(None);
    }
    let dir = w.at.view(&format!("init-{}", service.strip_prefix("hal-").unwrap_or(service)));
    mkdir(&dir)?;
    for s in sockets {
        let name = s.split(':').next().unwrap_or(s);
        let at = w.made.join("socket").join(name);
        if at.read_link().is_ok_and(|l| l == dir.join(name)) {
            continue; // (the service starts again: who connects meanwhile finds the name)
        }
        let _ = std::fs::remove_file(&at);
        std::os::unix::fs::symlink(dir.join(name), &at).about(at.display())?;
    }
    Ok(Some(dir))
}

/// A service init lets reach all of /data (AHL_HAL_ALL_DATA: artd): the world's /data, the registry, the apps' data and the shared
/// directories, each at its real path.
fn all_data(w: &World, a: &mut Args) -> Result<()> {
    a.rw(w.at.sys.canonicalize().about(w.at.sys.display())?, "/data");
    // (init.rc's, empty: no adopted storage; artd's cleanup looks into it)
    a.options("--dir /mnt/expand");
    for d in [&w.at.reg, &w.at.apps] {
        let d = d.canonicalize().about(d.display())?;
        a.rw(&d, &d);
    }
    for d in base::layout::SHARED {
        let d = w.data(d);
        a.rw(&d, &d);
    }
    // (dex2oat takes a thread per CPU it finds there, else one)
    a.options("--ro-bind /sys/devices/system/cpu /sys/devices/system/cpu");
    Ok(())
}

/// The other helpers of HALs: programs of the desktop's side, outside the sandbox, that speak to one of its services and start the sandbox with
/// their socket at fd 9. Without its helper a HAL has nothing to offer: no decoders, no cameras, no sensors, no location, no reader.
fn helper(w: &World) -> Result<Option<Command>> {
    let helper = |switch: &str, name: &str| {
        let program = w.helper(name);
        (has(switch) && program.exists()).then(|| {
            let mut c = w.command(&program);
            // (libraries of the world's, which are the device's)
            c.arg("9").env_remove("LD_PRELOAD").env_remove("LD_LIBRARY_PATH");
            // the system bus: its own services, for one that has none the bus is not there
            c.env_remove("DBUS_SYSTEM_BUS_ADDRESS");
            if ["ahl_sensors", "ahl_modem", "ahl_fprint"].contains(&name) {
                c.envs(crate::bus_address(w, &name[4..]).map(|a| ("DBUS_SYSTEM_BUS_ADDRESS", a)));
            }
            c
        })
    };
    // the desktop's PipeWire, only what the launcher names
    let pipewire = |mut c: Command| {
        c.env_remove("PIPEWIRE_REMOTE");
        c.envs(env("AHL_PIPEWIRE").map(|p| ("PIPEWIRE_REMOTE", p)));
        c
    };
    // Codec2: VA-API. Its codec process, with the GPU, is in another sandbox (render.rs)
    if let Some(mut c) = helper("AHL_HAL_VAAPI", "ahl_vaapi") {
        c.arg(w.helper("ahl")).args(["sandbox", "codec", "9", "--"]);
        return Ok(Some(c));
    }
    // audio: PulseAudio where that has the sound, else PipeWire; without either every stream plays to nothing
    if let (Some(mut c), Some(p)) = (helper("AHL_HAL_AUDIO", "ahl_audio_pulse"), env("AHL_PULSE")) {
        let mut server = OsString::from("unix:");
        server.push(p);
        c.env("PULSE_SERVER", server);
        return Ok(Some(c));
    }
    if let Some(c) = helper("AHL_HAL_AUDIO", "ahl_audio_pipewire") {
        return Ok(Some(pipewire(c)));
    }
    // the camera portal's
    if let Some(c) = helper("AHL_HAL_CAMERA", "ahl_camera") {
        return Ok(Some(pipewire(c)));
    }
    // iio-sensor-proxy; the list is what the world started with
    if let Some(mut c) = helper("AHL_HAL_SENSORS", "ahl_sensors") {
        let list = std::fs::read_to_string(w.made.join("sensors")).unwrap_or_default();
        c.arg(list.trim_end_matches('\n'));
        return Ok(Some(c));
    }
    // GNSS: the place set by hand, else the location portal
    if let Some(mut c) = helper("AHL_HAL_LOCATION", "ahl_location") {
        c.env("AHL_LOCATION_CONF", w.at.sys.join("system/ahl-location"));
        return Ok(Some(c));
    }
    // radio: ModemManager; fingerprint: fprintd
    let plain = [("AHL_HAL_MODEM", "ahl_modem"), ("AHL_HAL_FPRINT", "ahl_fprint")];
    Ok(plain.iter().find_map(|(switch, name)| helper(switch, name)))
}

/// init's environment of its services: artd and the dex2oat it runs read BOOTCLASSPATH and DEX2OATBOOTCLASSPATH from it.
fn variables(w: &World, program: &[OsString]) -> Result<Vec<OsString>> {
    let mut v = lines(&w.public.join("environ"))?;
    // its SELinux domain as init gives it: its own checks (keystore2's) are AOSP's policy's decisions in it
    if let Some(domain) = env("AHL_HAL_DOMAIN") {
        v.push("AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy".into());
        let mut context = OsString::from("AHL_SELINUX_CONTEXT=");
        context.push(domain);
        v.push(context);
    }
    // SurfaceFlinger draws the buffers of every app: minigbm asks its GPU driver before it takes one
    if has("AHL_HAL_COMPOSES") {
        v.push("MINIGBM_IMPORT_CHECKS_GPU=1".into());
    }
    // Thread priorities without rights as in the broker; with "capabilities CHOWN" also a change of owner the sandbox cannot represent.
    // System programs only (a vendor namespace does not reach /system/lib64); the camera HAL's capture devices are its helper's
    if !program[0].to_string_lossy().starts_with("/vendor/") {
        let chown = if has("AHL_HAL_CHOWN") { ":/system/lib64/libahl_d_owner.so" } else { "" };
        v.push(format!("LD_PRELOAD=/system/lib64/libahl_d_prio.so{chown}").into());
    } else if has("AHL_HAL_CAMERA") {
        v.push("LD_PRELOAD=/vendor/lib64/libahl_v4l2.so".into());
    }
    Ok(v)
}

/// The desktop's Wayland socket for the composer; none: no windows.
fn wayland() -> Option<PathBuf> {
    if !has("AHL_HAL_DISPLAY") {
        return None;
    }
    // (a relative name is one in the runtime directory; join keeps an absolute one)
    let path = PathBuf::from(env("XDG_RUNTIME_DIR").unwrap_or_default()).join(env("WAYLAND_DISPLAY")?);
    is_socket(&path).then_some(path)
}
