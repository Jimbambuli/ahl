//! What the world cannot start without. Asked by the start and, one by one, by `ahl check`.

use crate::{Install, Kind};
use base::env;
use sandbox::gpu::paths_like;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// The oldest glibc the AppImage's programs run with (appimage/build.sh).
const GLIBC: (u32, u32) = (2, 39);

/// What is missing.
#[derive(Debug, PartialEq, Eq, Clone)]
pub struct Lack {
    /// the key of the text in AHL's window (splash/src/screen.rs), with its value; none: it has none for this
    pub key: Option<String>,
    pub text: String,
    /// the exit status
    pub status: u8,
}

fn lack(key: &str, text: String) -> Lack {
    Lack { key: Some(key.into()), text, status: 1 }
}

/// Can the world start here? Else the first thing that is missing.
pub fn all(ahl: &Install) -> Result<(), Lack> {
    libc(ahl)?;
    programs(ahl)?;
    userns()?;
    fuse()?;
    vulkan()?;
    if !sandbox_closed() {
        return Ok(());
    }
    let command = quoted(&ahl.command.to_string_lossy());
    Err(lack(
        "allow",
        format!(
            "AHL needs a one-time setup that asks for your password (AppArmor keeps AHL from its sandboxes). Press Allow in the window, or run in a terminal: {command} --setup-sandbox"
        ),
    ))
}

/// The system's glibc, as a report shows it; none: another C library. By what its file says of itself: `ahl` may be a program without one.
pub fn glibc() -> Option<String> {
    let arch = std::env::consts::ARCH;
    let dirs = ["/lib64".into(), format!("/lib/{arch}-linux-gnu"), "/usr/lib64".into(), format!("/usr/lib/{arch}-linux-gnu"), "/usr/lib".into(), "/lib".into()];
    dirs.iter().find_map(|d| version_in(&std::fs::read(format!("{d}/libc.so.6")).ok()?))
}

/// GNU C Library (...) stable release version 2.41.
fn version_in(library: &[u8]) -> Option<String> {
    const NAME: &[u8] = b"GNU C Library ";
    let at = library.windows(NAME.len()).position(|w| w == NAME)?;
    let line = String::from_utf8_lossy(&library[at..library.len().min(at + 200)]).into_owned();
    let version: String = line.split_once(" version ")?.1.chars().take_while(|c| c.is_ascii_digit() || *c == '.').collect();
    Some(version.trim_end_matches('.').into())
}

fn numbers(version: &str) -> Option<(u32, u32)> {
    let mut parts = version.split('.').map(|n| n.parse().ok());
    Some((parts.next()??, parts.next()??))
}

/// An AppImage's helpers are made for one glibc and later ones, `ahl` itself and the program of its notifications for none; others were built here.
pub fn libc(ahl: &Install) -> Result<(), Lack> {
    let has = glibc();
    if !matches!(ahl.kind, Kind::AppImage { .. }) || has.as_deref().and_then(numbers).is_some_and(|v| v >= GLIBC) {
        return Ok(());
    }
    let (needs, has) = (format!("{}.{}", GLIBC.0, GLIBC.1), has.unwrap_or("another C library".into()));
    Err(lack(&format!("glibc {needs}"), format!("AHL needs glibc {needs} or newer, this system has {has}")))
}

pub fn programs(ahl: &Install) -> Result<(), Lack> {
    let missing: String = ["bwrap", "xdg-dbus-proxy"].iter().filter(|p| program(p).is_none()).map(|p| format!(" {p}")).collect();
    if !missing.is_empty() {
        return Err(lack(&format!("programs{missing}"), format!("programs of the desktop that AHL needs are not installed:{missing}")));
    }
    // the tree's own is known; another one has to have what the apps' sandboxes use (it also has --disable-userns)
    let own = ahl.tree.join("bin/bwrap").is_file();
    let help = || Command::new("bwrap").arg("--help").stdin(Stdio::null()).output().map(|o| [o.stdout, o.stderr].concat()).unwrap_or_default();
    if own || String::from_utf8_lossy(&help()).contains("--allow-new-privs") {
        return Ok(());
    }
    Err(Lack { key: None, text: "AHL needs its own bubblewrap, bin/bwrap beside broker/".into(), status: 1 })
}

/// Where PATH has NAME.
pub fn program(name: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let is = |p: &PathBuf| p.metadata().is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0);
    std::env::split_paths(&env("PATH")?).map(|d| d.join(name)).find(is)
}

pub fn userns() -> Result<(), Lack> {
    // (the second: Debian's and Arch's kernels)
    for (name, on) in [("user.max_user_namespaces", "10000"), ("kernel.unprivileged_userns_clone", "1")] {
        let has = std::fs::read_to_string(format!("/proc/sys/{}", name.replace('.', "/")));
        if has.is_ok_and(|v| v.trim() == "0") {
            let set = format!("sudo sysctl -w {name}={on}");
            let text = format!("user namespaces are switched off, AHL needs them for its sandboxes: {set} (for good: in a file in /etc/sysctl.d)");
            return Err(lack(&format!("userns {set}"), text));
        }
    }
    Ok(())
}

/// Android's shared storage is a FUSE mount in each app's sandbox.
pub fn fuse() -> Result<(), Lack> {
    if std::fs::File::options().read(true).write(true).open("/dev/fuse").is_ok() {
        return Ok(());
    }
    let text = "AHL needs FUSE for the apps' shared storage, /dev/fuse is missing or closed to you: sudo modprobe fuse";
    Err(Lack { status: 71, ..lack("fuse sudo modprobe fuse", text.into()) }) // (as storagemount)
}

/// A Vulkan driver where the world sees it (/usr and /etc/vulkan): one the environment names, or in the loader's own directories.
pub fn vulkan() -> Result<(), Lack> {
    let there = |d: &str| paths_like(&format!("{d}/vulkan/icd.d/*.json")).iter().any(|p| p.exists());
    if !vulkan_named().is_empty() || ["/usr/share", "/usr/local/share", "/etc"].iter().any(|d| there(d)) {
        return Ok(());
    }
    Err(lack("vulkan", "there is no Vulkan driver (Mesa's package: mesa-vulkan-drivers)".into()))
}

/// Those of the drivers the environment names that the world sees, as VK_DRIVER_FILES has them (VK_ICD_FILENAMES: its older name).
pub fn vulkan_named() -> String {
    let named = env("VK_DRIVER_FILES").or_else(|| env("VK_ICD_FILENAMES")).and_then(|v| v.into_string().ok()).unwrap_or_default();
    let seen = |f: &&str| (f.starts_with("/usr/") || f.starts_with("/etc/vulkan/")) && Path::new(f).exists();
    named.split(':').filter(seen).collect::<Vec<_>>().join(":")
}

/// The system lets only programs it knows make user namespaces (a sandbox in a sandbox, as the world's), and not this bwrap.
pub fn sandbox_closed() -> bool {
    let restricts = std::fs::read_to_string("/proc/sys/kernel/apparmor_restrict_unprivileged_userns").is_ok_and(|v| v.trim() != "0");
    let Some(bwrap) = program("bwrap").filter(|_| restricts) else { return false };
    let boxed = ["--unshare-user", "--unshare-pid", "--ro-bind", "/", "/", "--proc", "/proc"];
    let mut c = Command::new(&bwrap);
    c.args(boxed).arg(&bwrap).args(boxed).arg("true").stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
    !c.status().is_ok_and(|s| s.success())
}

/// A word for the shell, as a user may copy it.
fn quoted(word: &str) -> String {
    let plain = |c: char| c.is_ascii_alphanumeric() || "_@%+=:,./-".contains(c) || !c.is_ascii();
    match !word.is_empty() && word.chars().all(plain) {
        true => word.into(),
        false => word.chars().map(|c| if plain(c) { c.to_string() } else { format!("\\{c}") }).collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_a_c_library_says() {
        let of = |t: &str| version_in(format!("\0\x7fx{t}\0rest").as_bytes());
        assert_eq!(of("GNU C Library (Ubuntu GLIBC 2.35-0ubuntu3) stable release version 2.35.\nCopyright").as_deref(), Some("2.35"));
        assert_eq!((of("musl libc"), of("GNU C Library (x)")), (None, None));
        assert!(numbers("2.35").unwrap() < GLIBC && numbers("2.39") == Some(GLIBC) && numbers("3.0").unwrap() > GLIBC && numbers("x").is_none());
    }
}
