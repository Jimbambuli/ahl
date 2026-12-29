//! The devices the user names for a graphics driver AHL does not know, in $XDG_CONFIG_HOME/ahl/gpu-devices: a path or a pattern below /dev a
//! line, # begins a comment. Read here alone: the world gets what came of it (AHL_GPU_DEVICES).

use sandbox::gpu::{devices_and, paths_like};
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};

#[derive(Default, Debug, PartialEq, Eq)]
pub struct Named {
    pub devices: Vec<String>,
    /// the lines without effect: "N (PATH)", or "N" where the path is not to be shown
    pub ignored: Vec<String>,
}

pub fn named() -> Named {
    let file = crate::user_dir("XDG_CONFIG_HOME", ".config").join("ahl/gpu-devices");
    std::fs::read(file).map(|all| read(&String::from_utf8_lossy(&all))).unwrap_or_default()
}

/// For AHL_GPU_DEVICES.
pub fn list() -> String {
    named().devices.join(" ")
}

/// All a render server gets.
pub fn all() -> Vec<PathBuf> {
    devices_and(&list())
}

fn read(all: &str) -> Named {
    let mut named = Named::default();
    for (i, line) in all.lines().enumerate() {
        let line = line.split(['#', '\r']).next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let ignored = |path: &str| match is_path(path) {
            true => format!("{} ({path})", i + 1),
            false => (i + 1).to_string(),
        };
        let found = if line.starts_with("/dev/") { paths_like(line) } else { vec![] };
        let found: Vec<String> = found.iter().filter(|p| p.exists() || p.is_symlink()).map(|p| p.to_string_lossy().into_owned()).collect();
        if found.is_empty() {
            named.ignored.push(ignored(line));
        }
        for path in found {
            if is_device(&path) {
                named.devices.push(path);
            } else {
                named.ignored.push(ignored(&path));
            }
        }
    }
    named.devices.sort();
    named.devices.dedup();
    named
}

/// What may be in a list with spaces, and in a report.
fn is_path(path: &str) -> bool {
    path.strip_prefix("/dev/").is_some_and(|rest| !rest.is_empty() && rest.chars().all(|c| c.is_ascii_alphanumeric() || "]_./:@+*?[-".contains(c)))
}

/// A character device below /dev, by its name and by where a link leads; no input device, camera, sound card or shared memory, and not FUSE.
pub fn is_device(path: &str) -> bool {
    let device = is_path(path) && !path.contains(['*', '?', '[', ']']) && Path::new(path).metadata().is_ok_and(|m| m.file_type().is_char_device());
    device && Path::new(path).canonicalize().is_ok_and(|real| allowed(path) && allowed(&real.to_string_lossy()))
}

fn allowed(path: &str) -> bool {
    const NONE: [&str; 10] = ["input", "snd", "shm", "net", "pts", "bus", "uinput", "uhid", "kvm", "mem"];
    const NONE_LIKE: [&str; 7] = ["video", "hidraw", "media", "v4l", "vhost", "tty", "binder"];
    let Some(name) = path.strip_prefix("/dev/") else { return false };
    let first = name.split('/').next().unwrap_or("");
    let sg = first.strip_prefix("sg").is_some_and(|n| n.starts_with(|c: char| c.is_ascii_digit()));
    !(NONE.contains(&first) || first == "fuse" || sg || NONE_LIKE.iter().any(|n| first.starts_with(n)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lines_with_and_without_effect() {
        let n = read("# mine\n/dev/nul[l] # one\n/dev/zero\n/dev/null\r\n/dev/none0\n/home/u/x\n/dev/$(x)\n/dev/../dev/null\n/dev/fd\n");
        assert_eq!(n.devices, ["/dev/../dev/null", "/dev/null", "/dev/zero"]);
        assert_eq!(n.ignored, ["5 (/dev/none0)", "6", "7", "9 (/dev/fd)"]);
    }

    #[test]
    fn kinds_that_are_none() {
        for no in ["/dev/input/event0", "/dev/video0", "/dev/snd/pcm", "/dev/fuse", "/dev/sg0", "/dev/ttyS0", "/dev/shm/x", "/proc/self/mem"] {
            assert!(!allowed(no), "{no}");
        }
        assert!(allowed("/dev/vendor0") && allowed("/dev/dri/renderD128") && allowed("/dev/sgx"));
    }
}
