//! The broker, and the world's end with it.

use crate::desktop::Desktop;
use crate::events::{Child, Events};
use crate::{log, log_line, relink, MountPoints, Paths};
use base::{About, Failed, Result};
use rustix::fs::{flock, FlockOperation};
use rustix::io::{dup2, fcntl_dupfd_cloexec, fcntl_setfd, FdFlags};
use rustix::process::{kill_process, Pid, Signal};
use sandbox::render::Server;
use std::ffi::OsString;
use std::fs::File;
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::symlink;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

pub const PRELOAD: &str = "LD_PRELOAD";
/// The programs started here and the broker are the system's (uid 1000, AHL_UID), whatever the desktop user's uid is (jni/ids_device.c); logd
/// too: with a uid of its own all of the world's lines would seem its own to it.
pub const IDS: &str = "/system/lib64/libahl_d_ids.so";

/// The descriptors the broker has at numbers of their own, taken before anything else is open. 5: every process finds the service manager
/// socket at the same path, which leads to fd 5; the broker is the service manager itself, its fd 5 only marks the path. 6: the broker alone
/// holds AHL_RUN/alive.lock: its sockets stay behind when it crashes, so a command in that time sees no broker, waits for this sandbox to end
/// and starts the next one (ahl start_broker).
pub struct Numbers {
    marker: OwnedFd,
    alive: OwnedFd,
}

impl Numbers {
    pub fn reserve() -> Result<Numbers> {
        // (out of the way: it could get one of the two itself)
        let null = fcntl_dupfd_cloexec(File::open("/dev/null").about("/dev/null")?, 7).about("/dev/null")?;
        let at = |n: i32| match fcntl_dupfd_cloexec(&null, n) {
            Ok(fd) if fd.as_raw_fd() == n => Ok(fd),
            _ => {
                let is = std::fs::read_link(format!("/proc/self/fd/{n}")).unwrap_or_default();
                Err(Failed::new(format!("descriptor {n} is not free: {}", is.display())))
            }
        };
        Ok(Numbers { marker: at(5)?, alive: at(6)? })
    }
}

/// All that the start has made.
pub struct Preparation {
    pub numbers: Numbers,
    pub events: Events,
    pub desktop: Desktop,
    pub properties: Option<Child>,
    /// they have no reason to end by themselves
    pub others: Vec<Child>,
    pub gpu: Server,
    pub session: Vec<(&'static str, OsString)>,
    pub env: Vec<(OsString, OsString)>,
    pub classpath: Vec<(OsString, OsString)>,
    pub boot_image: Option<OsString>,
    pub mounts: MountPoints,
    /// a test world's further preload and classes
    pub classes: (OsString, OsString),
}

pub fn run(p: &Paths, mut all: Preparation) -> Result<()> {
    let mut broker = start(p, &mut all)?;
    // SIGTERM (to all at a session's end): the broker writes and ends as below
    loop {
        all.desktop.take()?; // (what comes now counts at the next start)
        if broker.ended().is_some() || all.properties.as_mut().is_some_and(|c| c.ended().is_some()) {
            break;
        }
        if all.events.wait([&broker].into_iter().chain(&all.properties).chain(all.desktop.children()), None)? {
            break;
        }
    }
    end(p, broker, all)
}

fn start(p: &Paths, all: &mut Preparation) -> Result<Child> {
    // from here on the property area is what AOSP's policy lets system_server read, and odsign's result, which AndroidRuntime reads as zygote before trusting the boot
    // image
    let view = p.v.join("propviews/system_server").canonicalize().about("system_server's properties")?;
    const ODSIGN: &str = "u:object_r:odsign_prop:s0";
    std::fs::hard_link(p.w.props.join(ODSIGN), view.join(ODSIGN)).about(ODSIGN)?;
    relink(&view, Path::new("/dev/__properties__"))?;
    symlink("/proc/self/fd/5", "/dev/socket/rpc_servicemanager").about("the service manager's path")?;

    // The broker keeps the desktop session's environment and AHL_*, plus the device's init environment, but no glibc loader variables (the bionic linker reads them
    // too). Preloaded for it alone (AHL_PRELOAD_ONCE): thread priorities without rights (libahl_d_prio), /dev/uinput without the kernel (libahl_d_uinput) and the
    // world's symlinks as mount points (AHL_PATHS), so that canonical paths stay under them as on a device. Its SELinux decisions (AHL_SELINUX_*) are not inherited
    // by the processes it starts. PATH: its glibc helpers use the system's /usr/bin, the AppImage's own first
    let mut c = p.w.command(Path::new("/system/bin/app_process64"));
    // (the linker's namespaces go by real paths)
    let real = |d: &Path| d.canonicalize().about(d.display());
    let parts = real(&p.w.broker)?;
    c.env("AHL_B", &parts).env("AHL_N", real(&p.w.native)?);
    let mut preload = OsString::from(IDS);
    preload.push(":/system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_uinput.so");
    preload.push(&all.classes.0);
    all.mounts.add("/dev/__properties__", &view);
    all.mounts.add("/data/app", &p.w.at.reg.canonicalize().about("/data/app")?);
    // (CertificateTransparencyService makes a link to its list by the canonical path, and the apps follow it)
    all.mounts.add("/data/misc/keychain", &p.w.real.join("keychain"));
    let mut path = OsString::new();
    if p.w.tree.join("bin").is_dir() {
        path.push(p.w.tree.join("bin"));
        path.push(":");
    }
    path.push("/usr/bin:/bin:/system/bin");
    c.env_remove("LD_LIBRARY_PATH").envs([
        (PRELOAD, preload),
        ("AHL_UID", "1000".into()),
        ("AHL_PRELOAD_ONCE", "1".into()),
        ("AHL_PATHS", all.mounts.list().into()),
    ]);
    c.envs(all.session.iter().cloned());
    c.env("AHL_DESKTOP_HOME", base::env("HOME").unwrap_or_default()).env("HOME", p.v.join("home"));
    c.envs(all.env.iter().cloned()).envs(all.classpath.iter().cloned()).env("PATH", path);
    c.env("AHL_SELINUX_POLICY", "/vendor/etc/selinux/precompiled_sepolicy").env("AHL_SELINUX_CONTEXT", "u:r:system_server:s0");
    if let Some(image) = &all.boot_image {
        c.env("AHL_BOOT_IMAGE", image);
        if Path::new(image).is_absolute() {
            let mut option = OsString::from("-Ximage:");
            option.push(image);
            c.arg(option).arg("-Xnorelocate");
        }
    }
    let mut classes = OsString::from("-Djava.class.path=");
    classes.push(parts.join("broker.dex"));
    classes.push(&all.classes.1);
    c.arg(classes).args(["/system/bin", "ahl.D", "broker"]).arg(p.w.at.run.join("sock"));

    // (of one that crashed: whether this one serves is told by it)
    let _ = std::fs::remove_file(p.w.at.run.join("sock/shell.sock"));
    let create = |f: &Path| File::create(f).about(f.display());
    dup2(create(&p.v.join("marker"))?, &mut all.numbers.marker).about("the marker")?;
    let alive = create(&p.w.at.run.join("alive.lock"))?;
    flock(&alive, FlockOperation::LockExclusive).about("alive.lock")?;
    dup2(&alive, &mut all.numbers.alive).about("alive.lock")?;
    let broker = Child::start(from_root(c), None)?;
    // (its own from here on, and no program's started later)
    let null = create(Path::new("/dev/null"))?;
    dup2(&null, &mut all.numbers.alive).about("alive.lock")?;
    for fd in [&all.numbers.marker, &all.numbers.alive] {
        fcntl_setfd(fd, FdFlags::CLOEXEC).about("the broker's descriptors")?;
    }
    Ok(broker)
}

fn from_root(mut c: Command) -> Command {
    c.current_dir("/").stdin(Stdio::null());
    c
}

/// init's shutdown.
fn end(p: &Paths, mut broker: Child, all: Preparation) -> Result<()> {
    // a reboot of the world (AHL Settings' «Restart»: sys.powerctl "reboot,REASON"): ahl starts it anew after this one
    let mut c = Command::new("/system/bin/getprop");
    c.arg("sys.powerctl").env_clear().envs([("PATH", "/system/bin"), (PRELOAD, IDS), ("AHL_UID", "1000")]).stdin(Stdio::null());
    let power = c.output().map(|o| String::from_utf8_lossy(&o.stdout).trim_end().to_string()).unwrap_or_default();
    if let Some(reason) = power.strip_prefix("reboot,ahl-") {
        std::fs::write(p.w.at.run.join("restart"), format!("{reason}\n")).about("restart")?;
        log_line!("sys.powerctl: {power}");
    }
    // its Watchdog has ended it (ahl.SystemServices): the next world, as init starts zygote again
    let hung = std::fs::remove_file(p.w.at.run.join("hung")).is_ok();
    if hung && broker.ended().is_some() {
        std::fs::write(p.w.at.run.join("restart"), "watchdog\n").about("restart")?;
        log("the Android services did not answer any more: the world starts anew");
    }
    // ... or it crashed, though it served: its end in order takes the socket away
    let crashed = broker.ended().is_some_and(|e| e.status != 0) && p.w.at.run.join("sock/shell.sock").exists();
    if crashed && !hung && power.is_empty() {
        std::fs::write(p.w.at.run.join("restart"), "crash\n").about("restart")?;
        log("the Android services crashed: the world starts anew");
    }
    let five = || Instant::now() + Duration::from_secs(5);
    // the broker gets SIGTERM, as init sends its services, and 5 s
    if broker.ended().is_none() {
        log("sys.powerctl: the broker ends");
        broker.terminate();
        let until = five();
        while broker.ended().is_none() && Instant::now() < until {
            all.events.wait([&broker].into_iter(), Some(until))?;
        }
    }
    log("the broker ended, ending the sandbox");
    all.others.iter().chain(&all.properties).chain(all.desktop.children()).for_each(Child::terminate);
    all.gpu.terminate();
    // a sandbox with its own pid namespace inside this one ends by itself now, and its bwrap reports that to the bwrap outside; killed from here it cannot, and the
    // one outside would wait for ever, an orphan of the user's session. At most 5 s
    let (own, until) = (std::fs::read_link("/proc/self/ns/pid").ok(), five());
    while Instant::now() < until && processes().any(|n| std::fs::read_link(format!("/proc/{n}/ns/pid")).is_ok_and(|ns| Some(ns) != own)) {
        std::thread::sleep(Duration::from_millis(10));
    }
    // every process of this sandbox's pid namespace but its first and this one
    let me = std::process::id();
    for _ in 0..10 {
        let mut any = false;
        for pid in processes().filter(|n| *n != 1 && *n != me).filter_map(|n| Pid::from_raw(n as i32)) {
            any |= kill_process(pid, Signal::KILL).is_ok();
        }
        if !any {
            break;
        }
    }
    Ok(())
}

fn processes() -> impl Iterator<Item = u32> {
    std::fs::read_dir("/proc").into_iter().flatten().flatten().filter_map(|e| e.file_name().to_str()?.parse().ok())
}
