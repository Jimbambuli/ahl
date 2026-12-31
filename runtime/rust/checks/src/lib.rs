//! Does this computer suit AHL? `ahl check` prints it, AHL Settings shows it (serve). What the world cannot start without is asked by the start itself (Host), in its
//! words. No name of the user, the machine, a network or a file is in it.
//!
//! A line per point, tabs between: STATE (good|limited|missing) POINT CASE ARG SENTENCE. AHL Settings has the text of POINT and CASE in the user's language
//! (check_POINT, check_POINT_CASE with ARG), SENTENCE is the English one.
//!
//! What AHL itself takes of the computer is asked here too (usage).

#![forbid(unsafe_code)]

pub mod usage;

use base::child::{output, Ended};
use base::layout::Layout;
use base::{env, wait, About, Failed, Result};
use rustix::fs::{mknodat, FileType, Mode, CWD};
use rustix::process::{getppid, pidfd_open, PidfdFlags};
use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::Read;
use std::os::fd::{AsFd, BorrowedFd};
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

/// Below: limited
const MEMORY_GB: u64 = 4;
const DISK_GB: u64 = 5;
/// The version of Landlock with all that isolated processes are confined with (SEAL_LANDLOCK_FULL, broker/jni/seal.h)
pub const LANDLOCK: u32 = 10;
/// ... and that with which an app that shares the network is kept from the desktop as one without is (seal.h: seal_sys_view)
const LANDLOCK_SCOPES: u32 = 6;

/// What the start asks too: what is missing, in its words, or that nothing is.
pub trait Host {
    /// the C library, with its version
    fn libc(&self) -> std::result::Result<String, String>;
    fn programs(&self) -> std::result::Result<(), String>;
    fn user_namespaces(&self) -> std::result::Result<(), String>;
    fn fuse(&self) -> std::result::Result<(), String>;
    fn vulkan(&self) -> std::result::Result<(), String>;
    /// Keeps AppArmor AHL's bwrap from its sandboxes?
    fn sandbox_closed(&self) -> bool;
    /// The drivers the environment names that the world sees, as VK_DRIVER_FILES has them.
    fn vulkan_named(&self) -> Option<std::ffi::OsString>;
    /// `ahl sandbox driver` in the world's view, as the render server finds the driver.
    fn driver_inside(&self) -> Option<Command>;
    /// The devices a graphics driver gets in the sandbox, those the user names too.
    fn gpu_devices(&self) -> Vec<PathBuf>;
    /// May the user name PATH as a graphics driver's device?
    fn gpu_device(&self, path: &Path) -> bool;
    /// Lines of the user's gpu-devices without effect.
    fn gpu_ignored(&self) -> String;
    /// PulseAudio or PipeWire, whichever the world gets.
    fn sound(&self) -> Option<&'static str>;
}

pub struct Checks<'a> {
    pub host: &'a dyn Host,
    /// the directory of AHL's programs
    pub programs: &'a Path,
    pub home: &'a Path,
    pub version: &'a str,
    /// each app has a network namespace of its own (appnet)
    pub own_network: bool,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum State {
    Good,
    Limited,
    Missing,
}
use State::{Good, Limited, Missing};

/// What a point says: its state, the case's name, what is told in it, the sentence.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct Said {
    pub state: State,
    pub point: &'static str,
    pub case: &'static str,
    pub arg: String,
    pub text: String,
}

impl State {
    fn word(self) -> &'static str {
        match self {
            Good => "good",
            Limited => "limited",
            Missing => "missing",
        }
    }
}

impl Said {
    fn line(&self) -> String {
        let clean = |s: &str| s.replace(['\t', '\n'], " "); // (a driver's name is its own)
        format!("{}\t{}\t{}\t{}\t{}\n", self.state.word(), self.point, self.case, clean(&self.arg), clean(&self.text))
    }
}

type Case = (State, &'static str, String, String);

fn case(state: State, name: &'static str, arg: impl Into<String>, text: impl Into<String>) -> Case {
    (state, name, arg.into(), text.into())
}

/// The start's own words.
fn none(missing: &str) -> Case {
    let mut c = missing.chars();
    let first = c.next().map(|c| c.to_ascii_uppercase());
    case(Missing, "none", "", format!("{}{}.", first.map(String::from).unwrap_or_default(), c.as_str()))
}

/// What one point found out for those after it.
#[derive(Default)]
struct Known {
    /// no sandbox runs here
    no_box: bool,
    /// only the processor draws
    processor: bool,
    /// ahl_check kernel
    kernel: String,
}

type Point = fn(&Checks, &mut Known) -> Option<Case>;

const POINTS: [(&str, &str, Point); 15] = [
    ("libc", "C library", |c, k| c.libc(k)),
    ("programs", "Programs", |c, k| c.installed(k)),
    ("userns", "User namespaces", |c, k| c.user_namespaces(k)),
    ("sandbox", "Sandboxes", |c, k| c.sandbox(k)),
    ("fuse", "FUSE", |c, k| c.fuse(k)),
    ("vulkan", "Graphics", |c, k| c.vulkan(k)),
    ("devices", "Graphics devices", |c, k| c.devices(k)),
    ("wayland", "Windows", |c, k| c.wayland(k)),
    ("gc", "Memory management", |c, k| c.collector(k)),
    ("pressure", "Memory pressure", |c, k| c.pressure(k)),
    ("landlock", "Landlock", |c, k| c.landlock(k)),
    ("sound", "Sound", |c, k| c.sound(k)),
    ("portals", "Desktop portals", |c, k| c.portals(k)),
    ("memory", "Memory", |c, k| c.memory(k)),
    ("disk", "Free space", |c, k| c.disk(k)),
];

/// Who asked only reads its answer: it goes once it is older than AGE.
fn old_answers(dir: &Path, age: Duration) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let name = e.file_name();
        let answer = name.to_str().and_then(|n| n.strip_prefix("check.")).is_some_and(|n| n.starts_with(|c: char| c.is_ascii_digit()));
        let old = || e.metadata().and_then(|m| m.modified()).is_ok_and(|m| m.elapsed().is_ok_and(|a| a >= age));
        if answer && old() {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

impl Checks<'_> {
    pub fn all(&self) -> Vec<Said> {
        let mut known = Known { kernel: self.ask("kernel").1, ..Known::default() };
        let said = |p: &(&'static str, &str, Point)| (p.2)(self, &mut known).map(|(state, case, arg, text)| Said { state, point: p.0, case, arg, text });
        POINTS.iter().filter_map(said).collect()
    }

    /// For the terminal; false: something is missing.
    pub fn print(&self) -> bool {
        println!("{}", self.head());
        let all = self.all();
        for s in &all {
            let name = POINTS.iter().find(|p| p.0 == s.point).map_or("", |p| p.1);
            println!("{:<8} {name:<18} {}", s.state.word(), s.text);
        }
        all.iter().all(|s| s.state != Missing)
    }

    fn head(&self) -> String {
        let u = rustix::system::uname();
        let release = u.release().to_string_lossy();
        let number = &release[..release.find(|c: char| !c.is_ascii_digit() && c != '.').unwrap_or(release.len())];
        let system = std::fs::read_to_string("/etc/os-release").ok().and_then(|t| pretty_name(&t)).unwrap_or("unknown system".into());
        format!("AHL {}, Linux {number} {}, {system}", self.version, u.machine().to_string_lossy())
    }

    /// Beside the broker, whose sandbox does not see the machine: a request at outside/check.fifo is a number N, or N, the world's pid namespace and the apps' processes
    /// (usage), the answer the file outside/check.N (ahl.ComputerCheck). Until STOP has
    /// something to read or the process that started this one ends.
    pub fn serve(&self, at: &Layout, stop: BorrowedFd) -> Result<()> {
        let fifo = at.outside.join("check.fifo");
        let _ = std::fs::remove_file(&fifo);
        old_answers(&at.outside, Duration::ZERO);
        let above = pidfd_open(getppid().ok_or_else(|| Failed::new("no process above"))?, PidfdFlags::empty()).about("the process above")?;
        mknodat(CWD, &fifo, FileType::Fifo, Mode::from_raw_mode(0o600), 0).about(fifo.display())?;
        // (to write too: so it has no end)
        let mut from = File::options().read(true).write(true).custom_flags(rustix::fs::OFlags::NONBLOCK.bits() as i32).open(&fifo).about(fifo.display())?;
        let mut begun = Vec::new();
        let mut usage = usage::Usage::default();
        loop {
            let ready = wait::any(&[stop, above.as_fd(), from.as_fd()], None).about("waiting for requests")?;
            if ready[0].input || ready[1].input {
                let _ = std::fs::remove_file(&fifo);
                return Ok(());
            }
            let mut buffer = [0; 4096];
            let n = from.read(&mut buffer).unwrap_or(0);
            for c in &buffer[..n] {
                match c {
                    b'\n' => self.answer(&at.outside, &String::from_utf8_lossy(&std::mem::take(&mut begun)), &mut usage),
                    c if begun.len() < 4096 => begun.push(*c), // (as much as a pipe takes in one piece)
                    _ => begun = b"too long".to_vec(),
                }
            }
        }
    }

    fn answer(&self, run: &Path, request: &str, usage: &mut usage::Usage) {
        let mut words = request.split(' ');
        let Some(number) = words.next().filter(|n| !n.is_empty() && n.len() < 20 && n.bytes().all(|c| c.is_ascii_digit())) else { return };
        let text = match words.next().map(str::parse) {
            None => std::iter::once(self.head() + "\n").chain(self.all().iter().map(Said::line)).collect(),
            Some(Ok(world)) => usage.answer(world, &words.filter_map(|p| p.parse().ok()).collect()).unwrap_or_default(),
            Some(Err(_)) => return,
        };
        old_answers(run, Duration::from_secs(60));
        let new = run.join("check.new");
        let _ = std::fs::write(&new, text).and_then(|()| std::fs::rename(&new, run.join(format!("check.{number}"))));
    }

    /// What C says within 10 s, and whether it ended well: a graphics driver may crash after its answer.
    fn said(mut c: Command) -> (bool, String) {
        let (how, said) = output(c.stderr(Stdio::null()), Duration::from_secs(10), None).unwrap_or((Ended::TooLate, vec![]));
        (how == Ended::Status(0), String::from_utf8_lossy(&said).into_owned())
    }

    fn ask(&self, what: &str) -> (bool, String) {
        let mut c = Command::new(self.programs.join("ahl_check"));
        c.arg(what);
        Self::said(c)
    }

    /// ... with the driver the render server would take
    fn ask_driver(&self, what: &str) -> String {
        let mut c = Command::new(self.programs.join("ahl_check"));
        c.arg(what);
        self.drivers(&mut c);
        Self::said(c).1
    }

    fn drivers(&self, c: &mut Command) {
        // Mesa makes its cache in the user's directory as soon as a driver is asked
        c.env_remove("VK_ICD_FILENAMES").env_remove("VK_DRIVER_FILES").env("MESA_SHADER_CACHE_DISABLE", "true");
        if let Some(named) = self.host.vulkan_named() {
            c.env("VK_DRIVER_FILES", named);
        }
    }

    fn libc(&self, _: &mut Known) -> Option<Case> {
        Some(self.host.libc().map_or_else(|m| none(&m), |v| case(Good, "good", v.clone(), format!("{v}."))))
    }

    fn installed(&self, known: &mut Known) -> Option<Case> {
        let has = self.host.programs();
        known.no_box |= has.is_err();
        Some(has.map_or_else(|m| none(&m), |()| case(Good, "good", "", "All programs that AHL needs are installed.")))
    }

    fn user_namespaces(&self, known: &mut Known) -> Option<Case> {
        let has = self.host.user_namespaces();
        known.no_box |= has.is_err();
        Some(has.map_or_else(|m| none(&m), |()| case(Good, "good", "", "The kernel lets AHL make its sandboxes.")))
    }

    fn sandbox(&self, known: &mut Known) -> Option<Case> {
        let yes = std::fs::read_to_string("/sys/module/apparmor/parameters/enabled").is_ok_and(|t| t.trim() == "Y");
        let guard = if yes { Some("AppArmor") } else { Path::new("/sys/fs/selinux/enforce").exists().then_some("SELinux") };
        if !in_path("bwrap") {
            return Some(case(Missing, "none", "", "bubblewrap is not installed."));
        }
        if self.host.sandbox_closed() {
            known.no_box = true;
            return Some(case(Missing, "closed", "", "AppArmor keeps AHL from its sandboxes. Run once: ahl --setup-sandbox (it asks for your password)."));
        }
        let text = format!("The system's protection ({}) lets AHL work.", guard.unwrap_or("neither AppArmor nor SELinux"));
        Some(case(Good, "good", guard.unwrap_or("–"), text))
    }

    fn fuse(&self, _: &mut Known) -> Option<Case> {
        Some(self.host.fuse().map_or_else(|m| none(&m), |()| case(Good, "good", "", "The apps' shared storage works.")))
    }

    fn vulkan(&self, known: &mut Known) -> Option<Case> {
        if let Err(m) = self.host.vulkan() {
            return Some(none(&m));
        }
        let mut found = self.ask_driver("vulkan");
        // what counts is what the render server finds; not asked where no sandbox runs, which has a point of its own
        if has_card(&found) && !known.no_box {
            found = self.host.driver_inside().map(|c| Self::said(c).1).unwrap_or_default();
            if !has_card(&found) {
                if let Some((lacks, text)) = self.closed() {
                    return Some(case(Missing, "closed", lacks, text));
                }
            }
        }
        Some(if has_card(&found) {
            let cards: Vec<&str> = found.lines().filter_map(|l| l.strip_prefix("gpu ")).collect();
            let cards = cards.join("; ");
            case(Good, "good", cards.clone(), cards + ".")
        } else if !found.trim().is_empty() {
            known.processor = true;
            let cpu = found.lines().map(|l| l.strip_prefix("cpu ").unwrap_or(l)).collect::<Vec<_>>().join("; ");
            let text = format!("Only the processor draws ({cpu}), games are slow. Install your graphics card's Vulkan driver.");
            case(Limited, "cpu", cpu, text)
        } else {
            case(Missing, "dead", "", "A Vulkan driver is installed but finds no graphics card. Install the one for your graphics card.")
        })
    }

    /// The driver finds a graphics card, but (asked by the caller) not in the render server's sandbox: the device files that it opens out here and AHL does not know, and
    /// what to do. None: it finds none out here either.
    pub fn closed(&self) -> Option<(String, String)> {
        if !has_card(&self.ask_driver("vulkan")) {
            return None;
        }
        let mut known = self.host.gpu_devices();
        // (every sandbox's, and one that Mesa's do without)
        known.extend(["null", "zero", "full", "random", "urandom", "tty", "ptmx", "pts", "udmabuf"].map(|n| Path::new("/dev").join(n)));
        let opened: BTreeSet<String> = self.ask_driver("devices").lines().filter_map(|l| l.strip_prefix("device ")).map(String::from).collect();
        let lacks = |d: &&String| self.host.gpu_device(Path::new(d)) && !known.iter().any(|k| Path::new(d).starts_with(k));
        let lacks: Vec<&str> = opened.iter().filter(lacks).map(String::as_str).collect();
        let lacks = if lacks.is_empty() { "/dev/…".into() } else { lacks.join(", ") };
        let text = format!(
            "The driver finds your graphics card, but not in AHL's sandbox: it lacks a device file ({lacks}). Write it into ~/.config/ahl/gpu-devices, one a line, and start AHL again."
        );
        Some((lacks, text))
    }

    /// (only where the user has written something that has no effect)
    fn devices(&self, _: &mut Known) -> Option<Case> {
        let lines = self.host.gpu_ignored();
        let text = format!(
            "Lines of ~/.config/ahl/gpu-devices without effect: {lines}. Only character devices below /dev that exist, no input devices, cameras or sound cards."
        );
        (!lines.is_empty()).then(|| case(Limited, "ignored", lines, text))
    }

    /// What the composer HAL needs, and what a window lacks without the others (WaylandFrameComposer.cpp); a processor's buffers go by wl_shm.
    fn wayland(&self, known: &mut Known) -> Option<Case> {
        const NEEDED: [&str; 6] = ["wl_compositor", "wl_subcompositor", "wl_shm", "xdg_wm_base", "wp_viewporter", "zwp_linux_dmabuf_v1"];
        const USED: [&str; 5] =
            ["xdg_activation_v1", "zwp_text_input_manager_v3", "zwp_pointer_constraints_v1", "zwp_relative_pointer_manager_v1", "wl_data_device_manager"];
        let (true, has) = self.ask("wayland") else {
            let text = "There is no Wayland session here. Log in to a Wayland session of your desktop; AHL has no windows under X11.";
            return Some(case(Missing, "none", "", text));
        };
        let has: BTreeMap<&str, u32> = has
            .lines()
            .filter_map(|l| l.strip_prefix("global "))
            .map(|l| l.split_once(' ').map_or((l, 0), |(name, v)| (name, v.parse().unwrap_or(0))))
            .collect();
        let without = |all: &[&'static str]| all.iter().filter(|p| !has.contains_key(**p)).copied().collect::<Vec<_>>();
        let no = without(&NEEDED[..if known.processor { 5 } else { 6 }]).join(" ");
        let mut less: Vec<&str> = without(&USED);
        // xdg_toplevel.state.suspended (Pause hidden apps) was added in xdg_wm_base version 6.
        if has.get("xdg_wm_base").is_some_and(|&v| (1..6).contains(&v)) {
            less.push("xdg_wm_base v6");
        }
        let less = less.join(" ");
        Some(if !no.is_empty() {
            let text = format!("The desktop's compositor is too old for AHL, it lacks {no}. Update the desktop.");
            case(Missing, "lacks", no, text)
        } else if !less.is_empty() {
            let text = format!(
                "Windows work, but the compositor lacks {less}: some of keyboard input methods, mouse capture, drag and drop, focus or pausing hidden apps do not work. A newer desktop may help."
            );
            case(Limited, "less", less, text)
        } else {
            let desktop = env("XDG_CURRENT_DESKTOP").map_or("Wayland".into(), |d| d.to_string_lossy().replace(':', ", "));
            let text = format!("{desktop} has everything AHL's windows use.");
            case(Good, "good", desktop, text)
        })
    }

    /// Android for x86-64 is compiled for ART's collector on userfaultfd (aosp/vendor/ahl/product/ahl_arm64.mk: arm64's is not).
    fn collector(&self, known: &mut Known) -> Option<Case> {
        let good = cfg!(target_arch = "aarch64") || known.kernel.lines().any(|l| l == "userfaultfd yes");
        Some(if good {
            case(Good, "good", "", "The kernel has what Android's memory management uses.")
        } else {
            let text =
                "The kernel does not offer userfaultfd: Android compiles its own code once at the first start, and its memory management is an older one. \
                        A kernel with CONFIG_USERFAULTFD has neither.";
            case(Limited, "none", "", text)
        })
    }

    /// (as ahl world asks for lmkd)
    fn pressure(&self, _: &mut Known) -> Option<Case> {
        Some(if std::fs::read("/proc/pressure/memory").is_ok_and(|t| !t.is_empty()) {
            case(Good, "good", "", "Android sees when the computer's memory gets short.")
        } else {
            let text = "The kernel does not tell when memory gets short: Android then does not end apps in the background early. Start the kernel with the parameter psi=1.";
            case(Limited, "none", "", text)
        })
    }

    fn landlock(&self, known: &mut Known) -> Option<Case> {
        let n: u32 = known.kernel.lines().find_map(|l| l.strip_prefix("landlock ")).and_then(|n| n.parse().ok()).unwrap_or(0);
        // apps are kept from the computer's services and abstract sockets by appnet; that no app gets round it is Landlock's part: TCP from 4, UDP from 10
        if self.own_network && n < LANDLOCK {
            let text = format!(
                "Apps are kept away from what this computer offers to itself alone. On this kernel an app made to do harm can still reach some of it (Landlock version {n}); web \
                 pages are protected a little less too. All else works. A newer kernel closes the gap."
            );
            return Some(case(Limited, "around", n.to_string(), text));
        }
        let text = match n {
            ..LANDLOCK_SCOPES => format!(
                "On this kernel, apps with internet access are separated from the desktop less well (Landlock version {n}); isolated processes, such as web pages, \
                 are protected less too. All else works. A kernel from Linux 6.12 on with Landlock closes the gap."
            ),
            LANDLOCK.. => return Some(case(Good, "good", "", format!("The additional protection of isolated processes is complete (version {n})."))),
            _ => format!(
                "The additional protection of isolated processes, such as web pages, is reduced (version {n} of {LANDLOCK}); all else works. A newer kernel brings it."
            ),
        };
        Some(case(Limited, if n < LANDLOCK_SCOPES { "open" } else { "less" }, n.to_string(), text))
    }

    fn sound(&self, _: &mut Known) -> Option<Case> {
        Some(self.host.sound().map_or_else(
            || case(Limited, "none", "", "No PipeWire and no PulseAudio runs: apps are silent. Install and start PipeWire."),
            |s| case(Good, "good", s, format!("{s}.")),
        ))
    }

    fn portals(&self, _: &mut Known) -> Option<Case> {
        const ALL: [&str; 8] = ["FileChooser", "OpenURI", "ScreenCast", "Camera", "Location", "Print", "Settings", "Usb"];
        let mut c = Command::new(self.programs.join("ahl_desktop"));
        c.args(["ask", "5", "portal"]).args(ALL);
        let (good, has) = Self::said(c);
        let has = if good { has } else { String::new() };
        let has: BTreeSet<&str> = has.lines().filter_map(|l| l.split_once(' ')).map(|l| l.0).collect();
        let no: Vec<&str> = ALL.iter().filter(|p| !has.contains(**p)).copied().collect();
        let list = no.join(", ");
        Some(match no[..] {
            [] => case(Good, "good", "", "Files, links, screen sharing, camera, location and printing go through the desktop."),
            ["FileChooser", "OpenURI", ..] => {
                let text = "The desktop's portal does not answer: no file dialog, no links to the browser, no screen sharing. \
                            Install xdg-desktop-portal and the part for your desktop.";
                case(Limited, "none", "", text)
            }
            _ => {
                let text = format!("The desktop's portal has no {list}: apps do without. The part of xdg-desktop-portal for your desktop may add it.");
                case(Limited, "less", list, text)
            }
        })
    }

    /// (a machine of 4 GB shows a little less)
    fn memory(&self, _: &mut Known) -> Option<Case> {
        let text = std::fs::read_to_string("/proc/meminfo").unwrap_or_default();
        let kb = text.lines().find_map(|l| l.strip_prefix("MemTotal:")).and_then(|l| l.trim().strip_suffix(" kB")?.parse::<u64>().ok());
        let gb = (kb.unwrap_or(0) + (1 << 19)) >> 20;
        Some(if gb >= MEMORY_GB {
            case(Good, "good", format!("{gb} GB"), format!("{gb} GB."))
        } else {
            case(Limited, "low", format!("{gb} GB"), format!("{gb} GB: enough for small apps, large ones may end. {MEMORY_GB} GB are better."))
        })
    }

    fn disk(&self, _: &mut Known) -> Option<Case> {
        let at = self.home.ancestors().find(|d| d.is_dir()).unwrap_or(Path::new("/"));
        let gb = rustix::fs::statvfs(at).map_or(0, |s| s.f_bavail.saturating_mul(s.f_frsize) >> 30);
        Some(if gb >= DISK_GB {
            case(Good, "good", format!("{gb} GB"), format!("{gb} GB where AHL keeps its data."))
        } else {
            case(Limited, "low", format!("{gb} GB"), format!("{gb} GB where AHL keeps its data: too little for large apps. Free some space."))
        })
    }
}

fn has_card(found: &str) -> bool {
    found.lines().any(|l| l.starts_with("gpu "))
}

fn in_path(program: &str) -> bool {
    let path = env("PATH").unwrap_or_default();
    let mut dirs = std::env::split_paths(&path);
    dirs.any(|d| rustix::fs::access(d.join(program), rustix::fs::Access::EXEC_OK).is_ok())
}

/// PRETTY_NAME of os-release: a shell's assignment, in quotes or not.
fn pretty_name(text: &str) -> Option<String> {
    let v = text.lines().filter_map(|l| l.trim().strip_prefix("PRETTY_NAME=")).next_back()?;
    let plain = v.strip_prefix('\'').and_then(|v| v.strip_suffix('\''));
    let quoted = v.strip_prefix('"').and_then(|v| v.strip_suffix('"')).unwrap_or(v);
    let mut name = String::new();
    let mut rest = quoted.chars();
    while let (None, Some(c)) = (plain, rest.next()) {
        name.extend(if c == '\\' { rest.next() } else { Some(c) });
    }
    let name = plain.map_or(name, String::from);
    (!name.is_empty()).then_some(name)
}

#[cfg(test)]
mod tests;
