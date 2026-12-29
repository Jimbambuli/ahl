//! The world in a systemd scope of its own, not in the unit of the app that was started first: its end, or an app over the memory limit, does not
//! end the world (OOMPolicy). Delegate: each app's sandbox gets a cgroup of its own below it (AHL_CGROUP), which systemd-oomd then takes alone.
//! Without systemd's user manager: as it was started.

use crate::{Install, Kind, ID};
use std::ffi::OsString;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const ROOT: &str = "/sys/fs/cgroup";

/// The cgroup below which the apps' are, and the most memory one of them gets, in bytes.
pub struct Scope {
    pub cgroup: PathBuf,
    pub app_memory: u64,
}

pub fn enter(ahl: &Install) -> Option<Scope> {
    let unit = format!("app-{ID}-{}.scope", std::process::id());
    let processes: Vec<String> = image_mount(ahl).into_iter().chain([std::process::id()]).map(|p| p.to_string()).collect();
    let mut question = vec!["scope", &unit, "AHL (Android)"];
    question.extend(processes.iter().map(String::as_str));
    if !ahl.ask(5, &question).status().is_ok_and(|s| s.success()) {
        return None;
    }
    // (systemd has taken it on; the kernel tells nobody when a process has moved)
    let end = Instant::now() + Duration::from_secs(2);
    let cgroup = loop {
        match own_cgroup() {
            Some(c) if c.file_name().is_some_and(|n| *n == *unit) => break c,
            _ if Instant::now() > end => return None,
            _ => std::thread::sleep(Duration::from_millis(1)),
        }
    };
    // no process beside a cgroup's children: these, and with them the world, in one of its own
    let world = cgroup.join("world");
    std::fs::create_dir(&world).ok()?;
    processes.iter().try_for_each(|p| std::fs::write(world.join("cgroup.procs"), p)).ok()?;
    std::fs::write(cgroup.join("cgroup.subtree_control"), "+memory").ok()?;
    Some(Scope { app_memory: app_memory(&cgroup)?, cgroup })
}

fn own_cgroup() -> Option<PathBuf> {
    let all = std::fs::read_to_string("/proc/self/cgroup").ok()?;
    Some(PathBuf::from(format!("{ROOT}{}", all.lines().find_map(|l| l.strip_prefix("0::"))?)))
}

/// Three quarters of the machine's memory, or of a smaller limit CGROUP is under. An app that leaks reaches it before the machine's memory ends, and
/// the kernel then looks for its victim in this cgroup alone, not among the other apps.
fn app_memory(cgroup: &Path) -> Option<u64> {
    let all = std::fs::read_to_string("/proc/meminfo").ok()?;
    let total: u64 = all.lines().find_map(|l| l.strip_prefix("MemTotal:"))?.trim().trim_end_matches(" kB").parse().ok()?;
    let limit = |c: &Path| std::fs::read_to_string(c.join("memory.max")).ok()?.trim().parse::<u64>().ok();
    let limits = cgroup.ancestors().take_while(|c| *c != Path::new(ROOT)).filter_map(limit);
    Some(limits.chain([total * 1024]).min()? / 4 * 3)
}

/// The process that serves this AppImage's mount (its runtime, the file system in user space): it has the other end of a pipe this one inherited,
/// and ends with the last that holds it. It has to be in the world's scope, else it ends with the unit of the app that was started first.
fn image_mount(ahl: &Install) -> Option<u32> {
    let Kind::AppImage { file, .. } = &ahl.kind else { return None };
    let file = ahl.tree.to_string_lossy().starts_with("/tmp/.mount_").then(|| file.metadata().ok())??;
    let own = pipes(std::process::id());
    let processes = std::fs::read_dir("/proc").ok()?.flatten().filter_map(|e| e.file_name().to_str()?.parse::<u32>().ok());
    let is_file = |p: &u32| std::fs::metadata(format!("/proc/{p}/exe")).is_ok_and(|m| (m.dev(), m.ino()) == (file.dev(), file.ino()));
    processes.filter(is_file).find(|p| pipes(*p).iter().any(|f| own.contains(f)))
}

fn pipes(process: u32) -> Vec<OsString> {
    let all = std::fs::read_dir(format!("/proc/{process}/fd")).into_iter().flatten().flatten();
    all.filter_map(|e| std::fs::read_link(e.path()).ok()).filter(|l| l.as_os_str().as_encoded_bytes().starts_with(b"pipe:")).map(OsString::from).collect()
}
