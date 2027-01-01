//! What the world sees of the system and its devices, and AHL's tree at /app/ahl. The graphics driver is asked in the same view (report).

use crate::{gpu, Install};
use base::{About, Result};
use sandbox::bwrap::{real, Args};
use std::os::fd::OwnedFd;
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

/// ... and, for its render servers, the devices the world may name (AHL_GPU_DEVICES) and the kernel modules their driver looks for.
pub fn world(ahl: &Install) -> Result<(Args, String)> {
    let mut a = system(ahl)?;
    let named = gpu::list();
    for d in sandbox::gpu::devices_and(&named) {
        a.add(&[&"--dev-bind-try", &d, &d]);
    }
    for m in sandbox::gpu::modules() {
        a.try_ro(&m, &m);
    }
    if test_networks(&ahl.tree, base::env("AHL_TEST_TAPS").is_some()) {
        a.options("--dev-bind-try /dev/net/tun /dev/net/tun");
    }
    Ok((a, named))
}

/// CTS's networks of its own (tests/cts/session.sh) are TUN devices: only for a tree with the test part, which no package has.
fn test_networks(tree: &Path, asked: bool) -> bool {
    asked && tree.join("device/test/adbd/world.sh").is_file()
}

/// AHL's data, by its path and its real one; of what is outside the world only to look.
pub fn data(ahl: &Install, a: &mut Args) -> Result<()> {
    let home = &ahl.at.home;
    let is = real(home)?;
    a.rw(&is, &is);
    if is != *home {
        a.rw(&is, home);
    }
    a.ro(real(&ahl.at.outside)?, &ahl.at.outside);
    Ok(())
}

/// `ahl sandbox am cmd COMMAND...`: what a command at the terminal runs in the world. Its sandbox is made of paths in the data directory and by the world's word, so it
/// is made where the world's are, in this view: wherever those lead, nothing else of the user is there. What runs in it may be the world's too (its /data, the linker's
/// configuration): of the user's terminal it has only what TERMINAL says, the input and output of a command he gave, and types nothing into it. The
/// descriptors are its own until it runs.
pub fn shell(ahl: &Install, terminal: bool) -> Result<(Command, Vec<OwnedFd>)> {
    let mut a = Args::new();
    if !terminal {
        a.options("--new-session");
    }
    let filter = a.data(&sandbox::filter::terminal())?;
    a.add(&[&"--seccomp", &filter]);
    a.options("--unshare-pid --unshare-ipc --unshare-uts --die-with-parent --cap-drop ALL");
    a.all(system(ahl)?.into_list().0);
    a.options("--dev-bind-try /dev/fuse /dev/fuse");
    data(ahl, &mut a)?;
    for (name, value) in [("AHL_TREE", "/app/ahl"), ("AHL_B", "/app/ahl/broker"), ("AHL_N", "/app/ahl/own")] {
        a.set(name, value);
    }
    a.options("/app/ahl/own/bin/ahl sandbox am cmd");
    let (args, held) = a.into_list();
    let mut c = Command::new("bwrap");
    c.args(args).envs(ahl.at.environment()).env_remove("WAYLAND_DISPLAY");
    Ok((c, held))
}

fn system(ahl: &Install) -> Result<Args> {
    let mut a = Args::new();
    a.options("--tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr");
    a.system_dir(&["lib", "lib64", "bin", "sbin"]);
    etc(&mut a);
    a.options("--dir /tmp --dir /var --symlink ../run /var/run");
    for d in SYS.map(|d| format!("/sys/{d}")) {
        a.try_ro(&d, &d);
    }
    tree(&mut a, &ahl.tree)?;
    Ok(a)
}

/// `ahl sandbox driver` in this view: the driver as the render server finds it.
pub fn driver(ahl: &Install) -> Result<Command> {
    asked(ahl, "driver", None)
}

/// `ahl sandbox codec ask` in this view: what decodes the videos on CARD, by its id.
pub fn codec(ahl: &Install, card: &str) -> Result<Command> {
    asked(ahl, "codec ask", Some(card))
}

fn asked(ahl: &Install, role: &str, card: Option<&str>) -> Result<Command> {
    let mut a = Args::new();
    a.options("--allow-new-privs --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --cap-drop ALL");
    let (view, devices) = world(ahl)?;
    a.all(view.into_list().0);
    a.set("AHL_GPU_DEVICES", devices);
    a.set("AHL_TREE", "/app/ahl");
    a.set("AHL_HOME", &ahl.at.home);
    if let Some(card) = card {
        a.set(sandbox::gpu::CARD, card);
    }
    a.options(&format!("/app/ahl/own/bin/ahl sandbox {role}"));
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_networks_are_no_users() {
        let tree = std::env::temp_dir().join(format!("ahl-view-{}", std::process::id()));
        std::fs::create_dir_all(tree.join("device/test/adbd")).unwrap();
        assert!(!test_networks(&tree, true));
        std::fs::write(tree.join("device/test/adbd/world.sh"), "").unwrap();
        assert!(test_networks(&tree, true));
        assert!(!test_networks(&tree, false));
        std::fs::remove_dir_all(tree).unwrap();
    }
}
