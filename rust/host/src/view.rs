//! What the world sees of the system and its devices, and AHL's tree at /app/ahl. The graphics driver is asked in the same view (report).

use crate::{gpu, Install};
use base::{About, Result};
use sandbox::bwrap::{real, Args};
use std::path::Path;
use std::process::Command;

/// Of the machine its names, time and network, and the settings of the libraries of /usr; no accounts but the user's, no services' files.
const ETC: [&str; 41] = [
    "machine-id",
    "hostname",
    "os-release",
    "localtime",
    "timezone",
    "locale.conf",
    "hosts",
    "host.conf",
    "gai.conf",
    "nsswitch.conf",
    "resolv.conf",
    "services",
    "protocols",
    "ld.so.cache",
    "ld.so.conf",
    "ld.so.conf.d",
    "alternatives",
    "fonts",
    "ssl",
    "pki",
    "ca-certificates",
    "ca-certificates.conf",
    "crypto-policies",
    "gnutls",
    "pkcs11",
    "mime.types",
    "xdg",
    "vulkan",
    "glvnd",
    "egl",
    "OpenCL",
    "drirc",
    "nvidia",
    "libva.conf",
    "vdpau_wrapper.cfg",
    "pipewire",
    "alsa",
    "asound.conf",
    "dconf",
    "gtk-3.0",
    "reader.conf.d",
];
/// The parts Flatpak shows, and those an app domain reads on a device (sandbox/src/app.rs: SYS).
const SYS: [&str; 9] = [
    "block",
    "bus",
    "class",
    "dev",
    "devices",
    "kernel/mm/transparent_hugepage",
    "kernel/mm/pgsize_migration",
    "fs/fuse/features",
    "fs/incremental-fs/features",
];

/// ... and the devices the world may name for its render servers (AHL_GPU_DEVICES).
pub fn world(ahl: &Install) -> Result<(Args, String)> {
    let mut a = Args::new();
    a.options("--tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr");
    a.system_dir(&["lib", "lib64", "bin", "sbin"]);
    etc(&mut a);
    a.options("--dir /tmp --dir /var --symlink ../run /var/run");
    for d in SYS.map(|d| format!("/sys/{d}")) {
        a.try_ro(&d, &d);
    }
    let named = gpu::list();
    for d in sandbox::gpu::devices_and(&named) {
        a.add(&[&"--dev-bind-try", &d, &d]);
    }
    tree(&mut a, &ahl.tree)?;
    Ok((a, named))
}

/// `ahl sandbox driver` in this view: the driver as the render server finds it.
pub fn driver(ahl: &Install) -> Result<Command> {
    let mut a = Args::new();
    a.options("--allow-new-privs --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --cap-drop ALL");
    let (view, devices) = world(ahl)?;
    a.all(view.into_list().0);
    a.set("AHL_GPU_DEVICES", devices);
    a.set("AHL_TREE", "/app/ahl");
    a.set("AHL_HOME", &ahl.at.home);
    a.options("/app/ahl/own/bin/ahl sandbox driver");
    let mut c = Command::new("bwrap");
    c.args(a.into_list().0).env_remove("AHL_B").env_remove("AHL_N").env_remove("AHL_RUN");
    Ok(c)
}

/// A link stays one: the time zone is /etc/localtime's target.
fn etc(a: &mut Args) {
    a.options("--dir /etc");
    for f in ETC.map(|f| format!("/etc/{f}")) {
        match std::fs::read_link(&f) {
            Ok(to) => a.add(&[&"--symlink", &to, &f]),
            Err(_) => a.try_ro(&f, &f),
        }
    }
}

/// Real directories: Android's linker checks its namespaces by real paths. A part that is a link into a build's store is there by its real path too.
fn tree(a: &mut Args, tree: &Path) -> Result<()> {
    let mut parts: Vec<_> = std::fs::read_dir(tree).about(tree.display())?.flatten().map(|e| e.file_name()).collect();
    parts.sort();
    for name in parts.iter().filter(|n| !n.as_encoded_bytes().starts_with(b".")) {
        let part = tree.join(name);
        let is = real(&part)?;
        a.ro(&is, Path::new("/app/ahl").join(name));
        if part.is_symlink() {
            a.ro(&is, &is);
        }
    }
    if tree.join("bin").is_dir() {
        a.set("PATH", "/app/ahl/bin:/usr/bin:/bin"); // the AppImage's own programs first
    }
    Ok(())
}
