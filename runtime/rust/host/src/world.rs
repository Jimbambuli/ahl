//! The world's sandbox, as Flatpak makes one: an empty root and /dev, the system's /usr and /etc read only, AHL's tree at /app/ahl, a pid namespace of its
//! own; it ends with the broker. Of the desktop AHL's data, its folders switched on in AHL Settings, and the sockets
//! of Wayland, PipeWire or PulseAudio, pcscd, sensord and the filtered buses.

use crate::alarm::{self, Alarm};
use crate::autostart::Autostart;
use crate::buses::Filter;
use crate::data::Lock;
use crate::entries::Entries;
use crate::{data, gpu, kernel, need, scope, sound, view, Install, ID};
use base::{env, wait, About, Result};
use rustix::fs::inotify;
use rustix::io::{fcntl_setfd, FdFlags};
use rustix::process::{pidfd_open, Pid, PidfdFlags};
use sandbox::bwrap::{real, Args};
use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// What the worlds of one `ahl broker` share.
pub struct Outside<'a> {
    pub ahl: &'a Install,
    pub lock: Lock,
    /// becomes readable with SIGTERM, which systemd sends to all at the end of a session's or an app's scope: the broker writes first, this one ends with it
    pub term: UnixStream,
    scope: Option<scope::Scope>,
    /// when this process began, until its first world is under way
    first: std::cell::Cell<Option<Duration>>,
}

/// The desktop's folders: the key of xdg-user-dirs, AHL Settings' name.
const FOLDERS: [(&str, &str); 5] = [("DOWNLOAD", "downloads"), ("DOCUMENTS", "documents"), ("PICTURES", "pictures"), ("MUSIC", "music"), ("VIDEOS", "videos")];

/// Does a variable of the desktop's session reach the world? What the session and graphics drivers need, nothing else (tokens, agents' sockets).
pub(crate) fn session_variable(name: &str) -> bool {
    const EXACT: [&str; 12] =
        ["HOME", "PATH", "USER", "LOGNAME", "SHELL", "LANG", "LANGUAGE", "TZ", "WAYLAND_DISPLAY", "PULSE_SERVER", "LD_LIBRARY_PATH", "DRI_PRIME"];
    const LIKE: [&str; 16] =
        ["AHL_", "LC_", "XDG_", "DBUS_", "ALSA_", "GST_", "GI_", "MESA_", "LIBGL_", "GALLIUM_", "LIBVA_", "VK_", "__EGL_", "__GL", "__NV", "__VK_"];
    // (the token is the command's that started the world)
    name != "XDG_ACTIVATION_TOKEN" && (EXACT.contains(&name) || name == "PYTHONUSERBASE" || LIKE.iter().any(|p| name.starts_with(p)))
}

/// The world's environment.
struct Variables(BTreeMap<OsString, OsString>);

impl Variables {
    /// ... without what the start says anew, or the world has no use for.
    fn of_session() -> Variables {
        let mut all = Variables(std::env::vars_os().filter(|(n, _)| n.to_str().is_some_and(session_variable)).collect());
        const NOT: [&str; 9] = [
            "AHL_PIPEWIRE",
            "AHL_PULSE",
            "AHL_DESKTOP_DATA",
            "AHL_AUTOSTART",
            "AHL_ALARM",
            "AHL_CGROUP",
            "AHL_APP_MEMORY",
            "VK_ICD_FILENAMES",
            "VK_DRIVER_FILES",
        ];
        NOT.iter().for_each(|n| all.remove(n));
        all
    }
    fn set(&mut self, name: &str, value: impl AsRef<OsStr>) {
        self.0.insert(name.into(), value.as_ref().into());
    }
    fn remove(&mut self, name: &str) {
        self.0.remove(OsStr::new(name));
    }
}

impl<'a> Outside<'a> {
    /// waited: this process began long before its first world, not for it.
    pub fn new(ahl: &'a Install, lock: Lock, term: UnixStream, waited: bool) -> Outside<'a> {
        Outside { ahl, lock, term, scope: scope::enter(ahl), first: std::cell::Cell::new(process_start().filter(|_| !waited)) }
    }

    /// Was there a SIGTERM?
    pub fn ended(&self) -> bool {
        wait::any(&[self.term.as_fd()], Some(Instant::now())).is_ok_and(|r| r[0].input)
    }

    /// One world from its start to its end.
    pub fn run(&self) -> Result<()> {
        let ahl = self.ahl;
        let begun = self.first.take().unwrap_or_else(since_boot);
        // what is asked beside the start. The document portal gets 1 s at most: no files through it then, until the next start
        let sound = sound::ask(ahl);
        let mut documents = ahl.ask(1, &["documents"]).spawn().about("ahl_desktop")?;
        let wakes = alarm::ask(ahl);
        let asked = Instant::now();
        let instance = format!("ahl-{}", std::process::id());
        let buses = Filter::start(ahl, &instance)?;
        let autostart = Autostart::new(ahl)?;
        let entries = Entries::new(ahl)?;
        gpu::make_files(ahl, self.term.as_fd());
        let (mut a, devices) = view::world(ahl)?;
        let mut vars = Variables::of_session();
        ahl.at.environment().iter().for_each(|(n, v)| vars.set(n, v));
        vars.set("AHL_CLI", &ahl.command); // (the tree's path: its store dir changes with each build)
        vars.set("AHL_ICONS", ahl.tree.join("broker/icons")); // the tray's icon, where the desktop finds it (ahl.DesktopTray)
        vars.set("AHL_INSTANCE", &instance);
        vars.set("AHL_BEGUN", begun.as_millis().to_string()); // (AHL Settings says how long the start took)
        vars.set("AHL_GPU_DEVICES", &devices); // (whatever the environment says)
        vars.set("HOSTNAME", rustix::system::uname().nodename().to_string_lossy().as_ref()); // a recording leaves it out (ahl.Recording)

        // (--allow-new-privs: what bwrap marks here every app would inherit; the world's sandboxes but the apps' mark themselves)
        let mut first = Args::new();
        first.options("--allow-new-privs --unshare-pid --unshare-ipc --unshare-uts --hostname localhost --die-with-parent --cap-drop ALL");
        for (kind, file) in [("passwd", user()), ("group", group())] {
            let fd = a.data(file.as_bytes())?;
            a.add(&[&"--ro-bind-data", &fd, &format!("/etc/{kind}")]);
        }
        // (/dev/fuse: storagemount alone opens it; no sandbox of an app has it)
        a.options("--dev-bind-try /dev/input /dev/input --dev-bind-try /dev/fuse /dev/fuse");
        resolver(&mut a);
        let run = PathBuf::from(env("XDG_RUNTIME_DIR").unwrap_or_default());
        a.add(&[&"--perms", &"0700", &"--dir", &run]);

        // the desktop's sockets
        buses.ready()?;
        let (pipewire, pulse) = sound.sockets();
        pipewire.iter().for_each(|s| vars.set("AHL_PIPEWIRE", s));
        pulse.iter().for_each(|s| vars.set("AHL_PULSE", s));
        let sockets = [env("WAYLAND_DISPLAY").map(|w| run.join(w)), pipewire, pulse, Some("/run/pcscd/pcscd.comm".into()), Some("/run/sensord.sock".into())];
        sockets.iter().flatten().filter(|s| sandbox::is_socket(s)).for_each(|s| a.rw(s, s));
        // the document portal's files of AHL, at the host's path and at Flatpak's
        let portal = sound::answer(&mut documents, asked + Duration::from_secs(1));
        let portal = Path::new(portal.trim_end_matches('\n')).join("by-app");
        if portal.is_absolute() && portal.is_dir() {
            a.try_rw(portal.join(ID), run.join("doc"));
            a.try_rw(portal.join(ID), "/run/flatpak/doc");
        }
        self.data(&mut a, &mut vars)?;
        if let Some(entries) = &entries {
            vars.set("AHL_DESKTOP_DATA", entries.dir());
            vars.set("AHL_MENU", ahl.menu.as_deref().unwrap_or(Path::new(""))); // (its path, for a link to an entry dragged to the desktop)
        }
        if let Some(autostart) = &autostart {
            vars.set("AHL_AUTOSTART", autostart.dir());
        }
        let alarm = Alarm::new(ahl, wakes)?;
        if let Some(alarm) = &alarm {
            vars.set("AHL_ALARM", alarm.dir());
        }
        if let Some(scope) = &self.scope {
            a.rw(&scope.cgroup, "/run/ahl/cgroup");
            vars.set("AHL_CGROUP", "/run/ahl/cgroup");
            vars.set("AHL_APP_MEMORY", scope.app_memory.to_string());
        }
        if let Some(apk) = env("AHL_STARTER_APK").map(PathBuf::from).filter(|f| f.is_file()) {
            a.ro(&apk, &apk); // (tests)
        }
        let driver = need::vulkan_named();
        if !driver.is_empty() {
            vars.set("VK_DRIVER_FILES", &driver); // (for the render servers)
        }
        // of the world, not of what is outside
        let bus = ahl.at.outside.join("bus");
        for (name, value) in [
            ("DBUS_SESSION_BUS_ADDRESS", address(&bus.join("session"))),
            ("DBUS_SYSTEM_BUS_ADDRESS", address(&bus.join("system"))),
            ("AHL_TREE", "/app/ahl".into()),
            ("AHL_B", "/app/ahl/broker".into()),
            ("AHL_N", "/app/ahl/own".into()),
        ] {
            a.set(name, value);
            vars.remove(name);
        }
        let place = Place::new(&run, &instance)?;
        a.ro(place.dir.join(".ref"), "/run/ahl/ref");
        a.options("--lock-file /run/ahl/ref");
        let info = a.inherit(data::above_ten(place.info()?)?)?;
        a.add(&[&"--info-fd", &info, &"/app/ahl/own/bin/ahl", &"world"]);

        let (rest, held) = a.into_list();
        let mut c = Command::new("bwrap");
        c.args(first.into_list().0).args(rest).env_clear().envs(vars.0);
        // its bwrap goes on at SIGTERM, whose end would be the world's at once; `ahl world` in it takes the signal
        kernel::goes_on(&mut c).stdin(Stdio::null()).stdout(Stdio::null());
        fcntl_setfd(&self.lock.world, FdFlags::empty()).about("broker.lock")?;
        let world = c.spawn().about("bwrap");
        fcntl_setfd(&self.lock.world, FdFlags::CLOEXEC).about("broker.lock")?;
        let mut world = world?;
        drop(held);
        let process = pidfd_open(Pid::from_child(&world), PidfdFlags::empty()).about("the world's sandbox")?;
        self.beside(&process, autostart, alarm, entries);
        world.wait().about("the world's sandbox")?;
        Ok(())
    }

    /// While the world runs the session's autostart entry, the timer of the next alarm and the menu follow the broker's, and the broker's what the user removes from the menu.
    fn beside(&self, world: &OwnedFd, autostart: Option<Autostart>, mut alarm: Option<Alarm>, mut entries: Option<Entries>) {
        use inotify::WatchFlags as W;
        let own = autostart.iter().map(Autostart::dir).chain(alarm.iter().map(Alarm::dir)).map(Path::to_path_buf);
        let dirs: Vec<PathBuf> = own.chain(entries.iter().flat_map(Entries::watched)).collect();
        // (a user has few inotify instances, 128 with some systems: without one they follow at the next look)
        let watch = inotify::init(inotify::CreateFlags::CLOEXEC | inotify::CreateFlags::NONBLOCK).ok().filter(|w| {
            let changes = W::CLOSE_WRITE | W::DELETE | W::MOVED_TO | W::MOVED_FROM;
            dirs.iter().all(|d| inotify::add_watch(w, d, changes).is_ok())
        });
        let mut failed = false;
        loop {
            let look = (failed || watch.is_none()).then(|| Instant::now() + Duration::from_secs(if failed { 60 } else { 5 }));
            let fds: Vec<BorrowedFd> = std::iter::once(world.as_fd()).chain(watch.as_ref().map(|w| w.as_fd())).collect();
            let ended = wait::any(&fds, look).is_ok_and(|r| r[0].input);
            let mut events = [0u8; 4096];
            while watch.as_ref().is_some_and(|w| rustix::io::read(w, &mut events[..]).is_ok_and(|n| n > 0)) {}
            let followed = autostart.as_ref().map_or(Ok(()), Autostart::follow);
            let followed = followed.and(alarm.as_mut().map_or(Ok(()), Alarm::follow));
            let followed = followed.and(entries.as_mut().map_or(Ok(()), |e| e.follow(self.ahl)));
            // (a disk that is full, a directory that is closed: tried again, said once)
            if let (Err(e), false) = (&followed, failed) {
                eprintln!("ahl: the desktop's entries: {}", e.text);
            }
            failed = followed.is_err();
            if ended {
                return;
            }
        }
    }

    /// AHL's data, and the desktop's folders; one that is switched off is an empty directory by its name, so that AHL Settings still offers it. One the world may not
    /// have (data::is_above), whatever the switch says, is named by AHL_FOLDERS_REFUSED.
    fn data(&self, a: &mut Args, vars: &mut Variables) -> Result<()> {
        view::data(self.ahl, a)?;
        let (mut off, mut refused) = (vec![], vec![]);
        let others: Vec<PathBuf> = self.ahl.menu.iter().map(|m| m.join("applications/x")).chain(crate::autostart::entry()).collect();
        for (key, name) in FOLDERS {
            let variable = format!("XDG_{key}_DIR");
            vars.remove(&variable);
            let Some(folder) = data::folder(key) else { continue };
            if data::is_above(&folder, &self.ahl.at, &others) {
                eprintln!(
                    "ahl: the desktop's folder {} ({name}) is not shared with Android: the home, AHL's data or its menu entries are in it",
                    folder.display()
                );
                refused.push(name);
                continue;
            }
            vars.set(&variable, &folder);
            match self.ahl.set(&format!("{name} off")) {
                true => off.push(folder),
                false => a.rw(&folder, &folder),
            }
        }
        off.iter().for_each(|d| a.add(&[&"--dir", d]));
        vars.set("AHL_FOLDERS_REFUSED", refused.join(":"));
        Ok(())
    }
}

fn since_boot() -> Duration {
    let t = rustix::time::clock_gettime(rustix::time::ClockId::Boottime);
    Duration::new(t.tv_sec as u64, t.tv_nsec as u32)
}

/// This process' start since boot, as the kernel has it.
fn process_start() -> Option<Duration> {
    let stat = std::fs::read_to_string("/proc/self/stat").ok()?;
    let ticks: u64 = stat.rsplit(')').next()?.split_whitespace().nth(19)?.parse().ok()?;
    Some(Duration::from_millis(ticks * 1000 / rustix::param::clock_ticks_per_second()))
}

fn address(socket: &Path) -> OsString {
    let mut a = OsString::from("unix:path=");
    a.push(socket);
    a
}

/// The resolver's file where /etc/resolv.conf links to it; systemd's with its directory: the file is replaced.
fn resolver(a: &mut Args) {
    let Ok(file) = real(Path::new("/etc/resolv.conf")) else { return };
    match file.parent() {
        Some(dir) if file.starts_with("/run/systemd/resolve") => a.try_ro(dir, dir),
        _ if file.starts_with("/etc") => {}
        _ => a.try_ro(&file, &file),
    }
}

/// The accounts the world sees: the user's line alone, as Flatpak's.
fn user() -> String {
    let id = rustix::process::getuid().as_raw();
    let line = account("/etc/passwd", id).unwrap_or_else(|| {
        // (an account of a directory service is in no file: the session says what the libraries of the world ask for)
        let var = |n: &str, or: &str| env(n).map_or(or.into(), |v| v.to_string_lossy().replace([':', '\n'], "_"));
        let gid = rustix::process::getgid().as_raw();
        format!("{}:x:{id}:{gid}::{}:{}", var("USER", "user"), var("HOME", "/"), var("SHELL", "/bin/sh"))
    });
    format!("{line}\nnobody:x:65534:65534:nobody:/:/usr/sbin/nologin\n")
}

fn group() -> String {
    let id = rustix::process::getgid().as_raw();
    format!("{}\nnobody:x:65534:\n", account("/etc/group", id).unwrap_or_else(|| format!("user:x:{id}:")))
}

fn account(file: &str, id: u32) -> Option<String> {
    let all = String::from_utf8_lossy(&std::fs::read(file).ok()?).into_owned();
    all.lines().find(|l| l.split(':').nth(2) == Some(&id.to_string())).map(str::to_string)
}

/// The instance's directory, as Flatpak has it for its own: the portals read the world's pid namespace there (bwrapinfo.json, by the instance's name in the
/// buses' filter); the lock keeps Flatpak from collecting it.
struct Place {
    dir: PathBuf,
}

impl Place {
    fn new(run: &Path, instance: &str) -> Result<Place> {
        let dir = run.join(".flatpak").join(instance);
        std::fs::create_dir_all(&dir).about(dir.display())?;
        File::create(dir.join(".ref")).about(dir.display())?;
        Ok(Place { dir })
    }
    fn info(&self) -> Result<File> {
        File::create(self.dir.join("bwrapinfo.json")).about(self.dir.display())
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        for f in ["bwrapinfo.json", ".ref"] {
            let _ = std::fs::remove_file(self.dir.join(f));
        }
        let _ = std::fs::remove_dir(&self.dir);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_reaches_the_world() {
        for yes in ["HOME", "LC_ALL", "XDG_CURRENT_DESKTOP", "__GLX_VENDOR", "AHL_LOGS", "MESA_DEBUG"] {
            assert!(session_variable(yes), "{yes}");
        }
        for no in ["GITHUB_TOKEN", "SSH_AUTH_SOCK", "XDG_ACTIVATION_TOKEN", "PULSE_COOKIE", "DISPLAY", "LD_PRELOAD", "PWD"] {
            assert!(!session_variable(no), "{no}");
        }
    }

    #[test]
    fn this_process_began() {
        let (start, now) = (process_start().unwrap(), since_boot());
        assert!(start <= now && now - start < Duration::from_secs(600), "{start:?} {now:?}");
    }

    #[test]
    fn accounts() {
        assert!(user().lines().count() == 2 && user().contains(&format!(":x:{}:", rustix::process::getuid().as_raw())));
        assert!(group().ends_with("nobody:x:65534:\n"));
    }
}
