//! What is set up once with root's rights, each in one call and so with one password: by sudo at a terminal, else with the desktop's password window (pkexec).

use crate::{menu, need, Install, Kind, ID};
use base::dir::Dir;
use base::{About, Failed, Result};
use std::io::IsTerminal;
use std::path::{Path, PathBuf};
use std::process::Command;

pub const PROFILE: &str = "/etc/apparmor.d/ahl";
const POLICY: &str = "/etc/polkit-1/actions/io.github.Jimbambuli.AHL.policy";

/// PROGRAM ARG... with root's rights; false: it did not happen.
fn as_root(command: &[&str]) -> bool {
    let terminal = std::io::stdin().is_terminal() && std::io::stderr().is_terminal();
    Command::new(if terminal { "sudo" } else { "pkexec" }).args(command).status().is_ok_and(|s| s.success())
}

/// AppArmor's profile that lets PROGRAM make user namespaces (a package installs its own: make-ahl install); beside AHL's bwrap also storagemount, which a command of
/// the shell starts first.
pub fn profile(name: &str, program: &str) -> String {
    let program = program.strip_suffix("/bin/bwrap").map_or(program.to_string(), |t| format!("{t}/{{bin/bwrap,own/bin/storagemount}}"));
    format!("abi <abi/4.0>,\nprofile {name} \"{program}\" flags=(unconfined) {{\n  userns,\n}}\n")
}

/// Where the system needs it so the sandboxes run, a profile that lets the AppImage's file, or the bwrap of an AHL that is none, make user namespaces. What it starts
/// keeps the profile, so any program of the user that runs AHL's bwrap has them too, as with every bwrap the system allows. It takes effect at once.
pub fn setup_sandbox(ahl: &Install) -> Result<String> {
    if !need::sandbox_closed() {
        return Ok("the sandbox setup is already in place".into());
    }
    let file = match &ahl.kind {
        Kind::AppImage { file, .. } => file.clone(),
        _ => ahl.tree.join("bin/bwrap").canonicalize().about("bin/bwrap")?,
    };
    let file = file.to_string_lossy();
    if file.contains(['"', '\\', '*', '?', '{', '}', '[', ']', '^', '@', ',']) {
        return Err(Failed::new(format!("{file}: AppArmor reads characters of this path as a pattern, move or rename it")));
    }
    // AHL's one use of a shell, here, in setup_auth and in remove_roots: a fixed text, what it writes and where as arguments. Two steps take one password this
    // way, and root runs only the system's programs and reads no file: a program or a file of AHL's would be one that the user, and whatever runs as him, can
    // change while the password is asked for
    const STEPS: &str = "umask 022 && printf %s \"$1\" > \"$2\" && apparmor_parser -r \"$2\"";
    if !as_root(&["sh", "-c", STEPS, "sh", &profile("ahl", &file), PROFILE]) {
        return Err(Failed::new("the sandbox setup did not finish: no root rights"));
    }
    Ok(format!("the sandbox setup is done: AppArmor's profile is at {PROFILE} for {file}; run this again after moving the file"))
}

/// polkit's action of AHL where polkit reads the machine's own: the desktop password confirms a key bound to Android's screen lock.
pub fn setup_auth(ahl: &Install) -> Result<String> {
    let file = ahl.tree.join(format!("data/{ID}.policy"));
    let Ok(own) = std::fs::read_to_string(&file) else { return Err(Failed::new(format!("no polkit action in this AHL ({})", file.display()))) };
    let done = format!("polkit's action of AHL is set up ({POLICY})");
    if std::fs::read(POLICY).is_ok_and(|p| p == own.as_bytes()) {
        return Ok(done);
    }
    const STEPS: &str = "umask 022 && printf %s \"$1\" > \"$2\"";
    if !as_root(&["sh", "-c", STEPS, "sh", &own, POLICY]) {
        return Err(Failed::new("polkit's action not installed (no root rights)"));
    }
    Ok(format!("{done}: the desktop's password confirms Android's keys"))
}

/// What root installed goes: AppArmor's profile, polkit's action, and the udev rule for /dev/udmabuf an earlier version made.
fn remove_roots() {
    const RULE: &str = "/etc/udev/rules.d/70-ahl.rules";
    let has = |f: &str, own: &dyn Fn(&str) -> bool| std::fs::read(f).is_ok_and(|t| own(&String::from_utf8_lossy(&t)));
    let mut files = vec![];
    files.extend(has(PROFILE, &|t| t.lines().any(|l| l.starts_with("profile ahl "))).then_some(PROFILE));
    files.extend(has(RULE, &|t| t.contains("udmabuf")).then_some(RULE));
    files.extend(Path::new(POLICY).is_file().then_some(POLICY));
    if files.is_empty() {
        return;
    }
    const STEPS: &str = "u=; for f; do case $f in */apparmor.d/*) apparmor_parser -R \"$f\";; */rules.d/*) u=1;; esac; rm -f \"$f\"; done; [ -z \"$u\" ] || udevadm control --reload";
    if !as_root(&[&["sh", "-c", STEPS, "sh"], &files[..]].concat()) {
        eprintln!("ahl: left, root rights are needed: {}", files.join(" "));
    }
}

/// While no broker runs: what AHL made on the desktop goes, only what calls this AHL. replaced: the AppImage the last update replaced. purge: AHL's data too.
/// An AppImage's file, which stays, is returned.
pub fn uninstall(ahl: &Install, purge: bool, replaced: Option<PathBuf>) -> Result<Option<PathBuf>> {
    let own = ahl.menu.iter().map(|m| m.join(format!("applications/{ID}.desktop"))).filter(|e| menu::is_own(ahl, e));
    own.chain(menu::of_apps(ahl)).for_each(|e| menu::remove(ahl, &e));
    menu::changed(ahl);
    crate::autostart::entry().filter(|e| menu::is_own(ahl, e)).map(std::fs::remove_file);
    if !ahl.named {
        let _ = crate::alarm::remove(ahl); // (no systemd: there is none)
    }
    remove_roots();
    let mut left = None;
    if let Kind::AppImage { file, link } = &ahl.kind {
        let same = |a: &Path, b: &Path| a.canonicalize().ok().is_some_and(|a| b.canonicalize().is_ok_and(|b| a == b)) || sandbox::same(a, b);
        if let Some(old) = replaced.filter(|o| o.to_string_lossy().ends_with("-old.AppImage") && !same(o, link)) {
            let _ = std::fs::remove_file(old);
        }
        left = Some(std::fs::read_link(link).unwrap_or(file.clone()));
        if link.is_symlink() {
            let _ = std::fs::remove_file(link);
        }
    }
    if purge {
        remove_data(ahl)?;
    } else if let Some(all) = ahl.settings() {
        // started again, AHL writes the entries anew
        let kept: String = all.lines().filter(|l| l.split(' ').nth(1) != Some("offered")).map(|l| format!("{l}\n")).collect();
        if let Some(system) = ahl.data()?.below("broker/system")? {
            system.put("app-config", kept.as_bytes())?;
        }
    }
    Ok(left)
}

fn remove_data(ahl: &Install) -> Result<()> {
    let home = &ahl.at.home;
    let real = home.canonicalize().about(home.display())?;
    let left = |why: &str| Failed::new(format!("{why}: left"));
    if ahl.data()?.read("layout", 4096).is_none_or(|l| l.trim_ascii_end() != crate::data::LAYOUT.as_bytes()) {
        return Err(left(&format!("{} is not AHL's data directory", home.display())));
    }
    let mounts = std::fs::read_to_string("/proc/self/mountinfo").unwrap_or_default();
    if mounts.lines().filter_map(|l| l.split(' ').nth(4)).any(|m| m.starts_with(&format!("{}/", real.display()))) {
        return Err(left(&format!("something is mounted in {}", home.display())));
    }
    let _ = std::env::set_current_dir("/");
    let (Some(up), Some(name)) = (real.parent(), real.file_name().and_then(|n| n.to_str())) else { return Err(left("no such directory")) };
    // (what an app may not change is not writable: Dir::remove opens it)
    let data = Dir::top(up)?.remove(name);
    let outside = std::fs::remove_dir_all(&ahl.at.outside).about(ahl.at.outside.display());
    data.and(outside)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn whom_a_profile_names() {
        assert!(profile("a", "/x/bin/bwrap").contains("profile a \"/x/{bin/bwrap,own/bin/storagemount}\" "));
        assert!(profile("a", "/x/a.AppImage").contains("\"/x/a.AppImage\" ") && profile("a", "x").contains("userns"));
    }
}
