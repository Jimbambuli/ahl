//! am [cmd] COMMAND...: the shell client (ahl.Shell): app_process64 with broker.dex in a sandbox of its own with a native service's
//! layout, uid 2000, no network, nothing of the user. Its /data is AHL_SHELL, where the broker puts the shell's socket; the shared storage
//! as an app has it (MediaProvider decides for uid 2000), but the volume's Android itself, as vold binds them for a device's shell, and the
//! installed APKs read only. Standard input and output and the exit status are the command's; 68: there is no broker, nothing was done;
//! 69: it ended meanwhile (ahl.D). For a command at the terminal ahl starts it in the world's view (host/src/view.rs).
//! adbd: AOSP's adbd in this very sandbox, only in a CTS test world: its program and what it has beyond the shell are arguments in the
//! tree's test part (tests/cts/adbd), which the package does not have.

use crate::bwrap::{exec, Args, DEVICE_PATH};
use crate::render::other_filter;
use crate::{lines, mkdir, pair, World};
use base::wait::until_there;
use base::{env, About, Failed, Result};
use rustix::fs::{flock, FlockOperation};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::time::Duration;

pub fn run(w: &World, command: &[OsString], adbd: bool) -> Result<()> {
    let test = w.device.join("test/adbd/adbd.args");
    if adbd && (env("AHL_TEST_ADBD").is_none() || !test.is_file()) {
        return Err(Failed { status: 2, text: "no adbd here".into() });
    }
    let command = match command.split_first() {
        Some((first, rest)) if first == "cmd" => rest,
        _ => command,
    };
    crate::open_files()?;
    let mut a = Args::new();
    // the broker does not end meanwhile (ahl.DeviceLife)
    let lock = std::fs::File::open(w.at.outside.join("cmd.lock")).about("cmd.lock")?; // (ahl makes it: here it is read only)
    flock(&lock, FlockOperation::LockShared).about("cmd.lock")?;
    a.inherit(lock)?;
    mkdir(&w.at.shell)?;
    let broker = w.at.shell.join("broker.sock");
    await_broker(&broker)?;
    let mount = w.at.view("mnt-2000");
    mkdir(&mount)?;

    // Namespaces, no capability. adbd stays in the world's pid namespace, with the pids ActivityManager knows; it cannot touch them (tests/cts/adbd)
    a.options("--die-with-parent");
    a.options(match adbd {
        true => "--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try",
        false => "--unshare-all --hostname localhost",
    });
    a.options("--cap-drop ALL --unshare-user --uid 2000 --gid 2000");
    let filter = a.inherit(other_filter(w)?)?;
    a.add(&[&"--seccomp", &filter]);
    // the partitions
    for p in ["system", "vendor", "apex"] {
        a.ro(w.device.join(p), format!("/{p}"));
    }
    a.ro(w.public.join("linkerconfig"), "/linkerconfig");
    a.options(if adbd { "--ro-bind /proc /proc" } else { "--proc /proc" });
    a.no_names()?;
    a.options("--dev /dev --dev-bind /dev/null /dev/hwbinder");
    a.ro(&w.props, "/dev/__properties__");
    w.flags(&mut a);
    w.socket(&mut a, "logdw");
    w.socket_as(&mut a, "property_service_shell", "property_service");
    a.ro(&w.broker, &w.broker);
    // /data and the shared storage
    a.rw(&w.at.shell, "/data");
    a.rw(w.at.sys.join("misc/profman"), "/data/misc/profman");
    a.ro(&w.at.reg, "/data/app");
    a.rw(&broker, "/dev/socket/rpc_servicemanager");
    a.rw(mount.join("0"), "/storage/emulated/0");
    a.try_rw(w.at.store.join("0/Android"), "/storage/emulated/0/Android");
    storage_links(&mut a);
    for d in ["/storage/emulated", "/storage/self", "/storage"] {
        a.add(&[&"--chmod", &"0555", &d]);
    }
    a.link("/system/bin", "/bin");
    a.link("/system/etc", "/etc");
    a.options("--chdir / --clearenv");
    a.set("PATH", DEVICE_PATH);
    for v in lines(&w.public.join("environ"))? {
        let (name, value) = pair(&v);
        a.set(name, value);
    }
    // of this start (ahl.Shell.launch)
    for name in ["AHL_START_SIZE", "AHL_START_DEBUG", "AHL_START_ACTIVATION"] {
        if let Some(value) = env(name) {
            a.set(name, value);
        }
    }
    if adbd {
        a.all(test_args(w, &test)?);
    } else {
        let mut classes = OsString::from("-Djava.class.path=");
        classes.push(w.broker.join("broker.dex"));
        a.add(&[&"/system/bin/app_process64", &classes, &"/system/bin", &"ahl.D", &"shell"]);
        a.all(command.iter().cloned());
    }
    let mut mounted = Args::new();
    mounted.rw(&mount, "/mnt");
    mounted.inside(w)?;
    a.inside(w)?;
    exec(Some(w.storage_mount("2000", &mount, std::iter::empty())), a, false)
}

/// The command that started the broker (ahl: AHL_WAIT, seconds) waits until that one serves, or failed (AHL_FAILED).
fn await_broker(broker: &Path) -> Result<()> {
    let failed = env("AHL_FAILED").map(PathBuf::from);
    if let Some(s) = env("AHL_WAIT").and_then(|s| s.to_str()?.parse().ok()) {
        let mut paths = vec![broker];
        paths.extend(failed.as_deref());
        until_there(&paths, None, Duration::from_secs(s)).about("waiting for the broker")?;
    }
    if failed.is_some_and(|f| f.exists()) {
        return Err(Failed::new("")); // (ahl says why)
    }
    if !crate::is_socket(broker) {
        return Err(Failed { status: 68, text: format!("no broker ({})", broker.display()) });
    }
    Ok(())
}

pub fn storage_links(a: &mut Args) {
    a.options("--dir /storage/self");
    a.link("/storage/emulated/0", "/storage/self/primary");
    a.link("/storage/self/primary", "/sdcard");
}

/// The arguments in FILE of the tree's test part, one a line; a line that begins with one of these names has what it stands for.
pub fn test_args(w: &World, file: &Path) -> Result<Vec<OsString>> {
    let socket = w.made.join("socket");
    let names = [("$DEVICE", w.device.as_path()), ("$SOCKET", &socket), ("$SHELL", &w.at.shell), ("$RUN", &w.at.run), ("$PATH", Path::new(DEVICE_PATH))];
    let known = |line: OsString| {
        let of = |(name, path): &(&str, &Path)| {
            let rest = line.to_str()?.strip_prefix(name)?.to_owned();
            let mut arg = path.as_os_str().to_owned();
            arg.push(rest);
            Some(arg)
        };
        names.iter().find_map(of).unwrap_or(line)
    };
    let written = lines(file)?.into_iter().filter(|l| !l.is_empty() && !l.to_string_lossy().starts_with('#'));
    Ok(written.map(known).collect())
}
