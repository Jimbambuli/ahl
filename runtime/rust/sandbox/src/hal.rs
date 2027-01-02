//! hal SOCK UID PROGRAM ARG...: an unchanged program of the device build (bionic) as uid UID in a sandbox of its own with the device's
//! layout, the broker's service manager socket SOCK at /dev/socket/rpc_servicemanager; no network, nothing of the user. What a service
//! has beyond that ahl.Hals says in the environment (AHL_HAL_*), from its rc file.

use crate::bwrap::{exec, Args, DEVICE_PATH};
use crate::gpu;
use crate::helper::{beside, Helper, FD};
use crate::render::{card, other_filter, Of, Server};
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
    // (before anything else is opened, which could have the number)
    let place = base::helper::Place::keep(FD);
    // a native service of init's group graphics gets a render server of its own instead of /dev/dri
    let of = if has("AHL_HAL_DISPLAY") { Of::Composer } else { Of::Other };
    let gpu = match has("AHL_HAL_GPU") {
        true => Some(Server::start(w, w.at.view(&format!("venus-{name}")), &w.at.home.join(format!("venus-cache/run-venus-{name}")), of)?),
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
    // (audio: PulseAudio where that has the sound, else PipeWire; without either every stream plays to nothing)
    let sound = if env("AHL_PULSE").is_some() { Helper::AudioPulse } else { Helper::AudioPipewire };
    let boxed = [
        ("AHL_HAL_AUDIO", sound),
        ("AHL_HAL_BLUETOOTH", Helper::Bluetooth),
        ("AHL_HAL_CAMERA", Helper::Camera),
        ("AHL_HAL_FPRINT", Helper::Fprint),
        ("AHL_HAL_LOCATION", Helper::Location),
        ("AHL_HAL_MODEM", Helper::Modem),
        ("AHL_HAL_NFC", Helper::Nfc),
        ("AHL_HAL_SENSORS", Helper::Sensors),
    ];
    let boxed = boxed.into_iter().find(|(switch, h)| has(switch) && h.program(w).is_some());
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
    let filter = a.inherit(other_filter(w)?)?;
    a.add(&[&"--seccomp", &filter]);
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
    // (the cores: bionic counts one where the list is missing, and the software codecs and dex2oat take a thread per core)
    a.options("--ro-bind /sys/devices/system/cpu /sys/devices/system/cpu");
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
    // netd's part for the apps' sockets says whose they are to the program that connects them (appnet; the directory: the program may start anew)
    if env("AHL_APPNET").is_some() && sockets.iter().any(|s| s.starts_with("fwmarkd:")) {
        a.rw(w.at.view("appnet"), "/dev/socket/appnet");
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
        beside(w, h, place?)?;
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
    Ok(())
}

/// Codec2: VA-API's helper, outside the sandbox, which starts it with their socket at fd 9. Its codec process, with the GPU, is in another sandbox (render.rs).
/// Without it there are no decoders.
fn helper(w: &World) -> Result<Option<Command>> {
    let program = w.helper("ahl_vaapi");
    if !has("AHL_HAL_VAAPI") || !program.exists() {
        return Ok(None);
    }
    let mut c = w.command(&program);
    // (libraries of the world's, which are the device's)
    c.arg("9").env_remove("LD_PRELOAD").env_remove("LD_LIBRARY_PATH").env_remove("DBUS_SYSTEM_BUS_ADDRESS");
    c.arg(w.helper("ahl")).args(["sandbox", "codec", "--"]);
    Ok(Some(c))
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
    // the allocators' minigbm: windows' buffers in memory the desktop's card reaches too, and rows that every card's driver takes
    if has(gpu::SHOWN_ELSEWHERE) {
        v.push("MINIGBM_SHOWN_ELSEWHERE=1".into());
    }
    if has("AHL_HAL_GPU") && gpu::cards().len() > 1 {
        v.push("MINIGBM_SEVERAL_GPUS=1".into());
    }
    // the composer: a workaround for that driver (quirks/nvidia-window-buffers-held.cpp)
    if has("AHL_HAL_DISPLAY") && gpu::nvidia(card().as_deref()) {
        v.push("AHL_NVIDIA_DRIVER=1".into());
    }
    // Thread priorities without rights as in the broker; with "capabilities CHOWN" also a change of owner the sandbox cannot represent
    // (system programs only). A vendor program has the vendor's copy: its namespace does not reach /system/lib64. The camera HAL's
    // capture devices are its helper's
    v.push(if !program[0].to_string_lossy().starts_with("/vendor/") {
        let chown = if has("AHL_HAL_CHOWN") { ":/system/lib64/libahl_d_owner.so" } else { "" };
        format!("LD_PRELOAD=/system/lib64/libahl_d_prio.so{chown}").into()
    } else {
        let camera = if has("AHL_HAL_CAMERA") { ":/vendor/lib64/libahl_v4l2.so" } else { "" };
        format!("LD_PRELOAD=/vendor/lib64/libahl_d_prio.so{camera}").into()
    });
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
