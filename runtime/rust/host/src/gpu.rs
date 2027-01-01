//! The devices the user names for a graphics driver AHL does not know, in $XDG_CONFIG_HOME/ahl/gpu-devices: a path or a pattern below /dev a
//! line, # begins a comment. Read here alone: the world gets what came of it (AHL_GPU_DEVICES).

use crate::Install;
use base::child::{output, Ended};
use sandbox::gpu::{devices_and, paths_like, without_files};
use std::os::fd::BorrowedFd;
use std::os::unix::fs::FileTypeExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

/// How long a card's driver may take to make its files.
const DRIVER: Duration = Duration::from_secs(10);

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

/// Before the world's view is made, which has the files that are there: a card of NVIDIA's that nobody used since the computer started has none. Its driver makes them
/// once it is asked outside a sandbox. STOP: no world is wanted any more.
pub fn make_files(ahl: &Install, stop: BorrowedFd) {
    if without_files() {
        let mut ask = ahl.program("ahl_check");
        ask.arg("devices").env("MESA_SHADER_CACHE_DISABLE", "true");
        if let Some(why) = made(&mut ask, DRIVER, stop, without_files) {
            eprintln!("ahl: NVIDIA's driver made no device files, its card is not used: {why}");
        }
    }
}

/// Why they are still WITHOUT.
fn made(ask: &mut Command, limit: Duration, stop: BorrowedFd, without: impl Fn() -> bool) -> Option<String> {
    let how = output(ask, limit, Some(stop));
    (!matches!(how, Ok((Ended::Stopped, _))) && without()).then(|| match how {
        Ok((Ended::Status(n), _)) => format!("exit status {n}"),
        Ok(_) => format!("no answer in {} s", limit.as_secs_f32()),
        Err(e) => e.text,
    })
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
    fn a_driver_makes_its_files() {
        use std::os::{fd::AsFd, unix::net::UnixStream};
        let file = std::env::temp_dir().join(format!("ahl-gpu-made-{}", std::process::id()));
        let (stop, other) = UnixStream::pair().unwrap();
        let ask = |script: &str| {
            let _ = std::fs::remove_file(&file);
            let mut c = Command::new("sh");
            made(c.args(["-c", script, "sh"]).arg(&file), Duration::from_millis(500), stop.as_fd(), || !file.exists())
        };
        assert_eq!(ask(": > \"$1\""), None);
        assert_eq!(ask("exit 3").as_deref(), Some("exit status 3"));
        let begun = std::time::Instant::now();
        assert_eq!(ask("exec sleep 20").as_deref(), Some("no answer in 0.5 s"));
        assert_eq!(ask(": > \"$1\"; exec sleep 20"), None, "made, then it hangs");
        drop(other);
        assert_eq!(ask("exec sleep 20"), None, "the start was given up");
        assert!(begun.elapsed() < Duration::from_secs(5));
        let _ = std::fs::remove_file(&file);
    }

    #[test]
    fn kinds_that_are_none() {
        for no in ["/dev/input/event0", "/dev/video0", "/dev/snd/pcm", "/dev/fuse", "/dev/sg0", "/dev/ttyS0", "/dev/shm/x", "/proc/self/mem"] {
            assert!(!allowed(no), "{no}");
        }
        assert!(allowed("/dev/vendor0") && allowed("/dev/dri/renderD128") && allowed("/dev/sgx"));
    }
}
