//! The Android world's GPU: its processes have no /dev/dri; their Vulkan (Mesa's Venus, ro.hardware.vulkan=virtio) goes over vtest to a
//! render server of their own (virglrenderer, components/venus.sh), a process of the desktop's side and the only one with the GPU, at
//! /dev/socket/venus (debug.mesa.vtest.socket.name). Each has a shader cache of its own: what one writes, no other reads.
//! Venus only (--no-virgl): GLES is ANGLE on Vulkan, so virglrenderer's GL renderer is never needed.

use crate::bwrap::{exec, real, Args};
use crate::{mkdir, World};
use base::wait::{self, until_there, Came};
use base::{env, About, Failed, Result};
use rustix::process::{pidfd_open, pidfd_send_signal, Pid, PidfdFlags, Signal};
use std::ffi::OsString;
use std::fs::File;
use std::os::fd::{AsFd, OwnedFd};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

/// What the Vulkan driver of the system opens in the render server's process. Drivers of the kernel's DRM need /dev/dri alone (AMD,
/// Intel, NVK, Turnip, Panfrost, V3D, PowerVR, Asahi); those of a vendor's kernel module have devices of their own.
const GPU_DEVICES: [&str; 10] = [
    "/dev/dri",
    "/dev/nvidiactl",
    "/dev/nvidia-modeset",
    "/dev/nvidia-uvm",
    "/dev/nvidia[0-9]*", // NVIDIA
    "/dev/nvmap",
    "/dev/nvhost-*",
    "/dev/nvgpu", // its Tegra
    "/dev/mali[0-9]*",
    "/dev/pvrsrvkm", // Arm Mali, PowerVR
];
const WSL: &str = "/dev/dxg";
/// Adreno with Qualcomm's kernel: Turnip takes its memory from the heap.
const KGSL: [&str; 3] = ["/dev/kgsl-3d0", "/dev/dma_heap/system", "/dev/ion"];

/// ... that are there, and those the user names (AHL_GPU_DEVICES, host.sh: gpu_file).
fn gpu_devices() -> Vec<PathBuf> {
    let mut names: Vec<&str> = GPU_DEVICES.to_vec();
    names.push(WSL);
    if Path::new(KGSL[0]).exists() {
        names.extend(KGSL);
    }
    let users = env("AHL_GPU_DEVICES").and_then(|v| v.into_string().ok()).unwrap_or_default();
    names.extend(users.split_whitespace());
    names.iter().flat_map(|n| paths_like(n)).filter(|p| p.exists()).collect()
}

/// The paths a pattern of the shell (* ? [a-z]) stands for, in order.
fn paths_like(pattern: &str) -> Vec<PathBuf> {
    let mut found = vec![PathBuf::from("/")];
    for part in pattern.split('/').filter(|p| !p.is_empty()) {
        if !part.contains(['*', '?', '[']) {
            found.iter_mut().for_each(|p| p.push(part));
            continue;
        }
        let mut next = vec![];
        for dir in &found {
            let names = std::fs::read_dir(dir).into_iter().flatten().flatten().filter_map(|e| e.file_name().into_string().ok());
            let mut names: Vec<String> = names.filter(|n| (part.starts_with('.') || !n.starts_with('.')) && like(part.as_bytes(), n.as_bytes())).collect();
            names.sort();
            next.extend(names.iter().map(|n| dir.join(n)));
        }
        found = next;
    }
    found
}

fn like(pattern: &[u8], name: &[u8]) -> bool {
    match (pattern, name) {
        ([], _) => name.is_empty(),
        ([b'*', rest @ ..], _) => (0..=name.len()).any(|i| like(rest, &name[i..])),
        ([b'?', rest @ ..], [_, more @ ..]) => like(rest, more),
        ([b'[', set @ ..], [c, more @ ..]) => match set.iter().skip(1).position(|b| *b == b']') {
            Some(end) => in_set(&set[..end + 1], *c) && like(&set[end + 2..], more),
            None => *c == b'[' && like(set, more),
        },
        ([p, rest @ ..], [c, more @ ..]) => p == c && like(rest, more),
        _ => false,
    }
}

fn in_set(set: &[u8], c: u8) -> bool {
    match set {
        [from, b'-', to, rest @ ..] => (*from..=*to).contains(&c) || in_set(rest, c),
        [one, rest @ ..] => *one == c || in_set(rest, c),
        [] => false,
    }
}

/// What a render server sees and has as its environment.
fn server_sandbox(w: &World, cache: &Path) -> Result<(Args, PathBuf)> {
    let venus = real(&w.tree.join("venus"))?;
    let mut a = Args::new();
    // no network, nothing of the user or the world
    a.options("--die-with-parent --new-session --unshare-all --cap-drop ALL");
    // the system's libraries, its Vulkan driver among them, and the GPU
    a.ro("/usr", "/usr");
    a.try_ro("/etc", "/etc");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    gpu_devices().iter().for_each(|d| a.add(&[&"--dev-bind-try", d, d]));
    a.ro("/sys", "/sys");
    a.ro(&venus, &venus);
    a.options("--clearenv");
    a.set("LD_LIBRARY_PATH", venus.join("lib"));
    a.set("RENDER_SERVER_EXEC_PATH", venus.join("libexec/virgl_render_server"));
    a.set("XDG_CACHE_HOME", cache);
    for v in ["vk_require_etc2", "vk_require_astc"] {
        a.set(v, env(v).unwrap_or("true".into()));
    }
    // the driver the session names (host.sh)
    if let Some(driver) = env("VK_DRIVER_FILES") {
        a.set("VK_DRIVER_FILES", driver);
    }
    Ok((a, venus))
}

/// The server with its socket DIR/vtest and its cache in CACHE; both made here, DIR anew.
fn server(w: &World, dir: &Path, cache: &Path) -> Result<Args> {
    match std::fs::remove_dir_all(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e).about(dir.display()),
        _ => {}
    }
    mkdir(dir)?;
    mkdir(cache)?;
    let (mut a, venus) = server_sandbox(w, cache)?;
    a.rw(dir, dir);
    a.rw(cache, cache);
    a.add(&[&"--chdir", &dir, &venus.join("bin/virgl_test_server")]);
    a.options("--venus --no-virgl --socket-path=vtest");
    Ok(a)
}

fn log(dir: &Path) -> Result<File> {
    File::create(dir.join("server.log")).about(dir.join("server.log").display())
}

/// A render server beside this process, which ends with it (bwrap's --die-with-parent).
pub struct Server {
    dir: PathBuf,
    process: OwnedFd,
}

impl Server {
    pub fn start(w: &World, dir: PathBuf, cache: &Path) -> Result<Server> {
        let (args, _held) = server(w, &dir, cache)?.into_list();
        let log = log(&dir)?;
        let mut c = Command::new("bwrap");
        c.args(args).stderr(log.try_clone().about("server.log")?).stdout(log);
        let child = c.spawn().about("bwrap")?;
        let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).about("the render server")?;
        Ok(Server { dir, process })
    }

    /// Until it has its socket, which a sandbox binds by its path.
    pub fn ready(&self) -> Result<()> {
        match until_there(&[&self.socket()], Some(&self.process), Duration::from_secs(60)).about(self.dir.display())? {
            Came::There(_) => Ok(()),
            Came::Ended | Came::TooLate => Err(self.failed()),
        }
    }

    pub fn socket(&self) -> PathBuf {
        self.dir.join("vtest")
    }

    pub fn ended(&self) -> bool {
        wait::any(&[self.process.as_fd()], Some(Instant::now())).is_ok_and(|r| r[0].input)
    }

    pub fn terminate(&self) {
        let _ = pidfd_send_signal(&self.process, Signal::TERM);
    }

    /// Why it has no socket.
    pub fn failed(&self) -> Failed {
        let said = std::fs::read_to_string(self.dir.join("server.log")).unwrap_or_default();
        let lines: Vec<&str> = said.lines().collect();
        let last = lines[lines.len().saturating_sub(3)..].join("\n");
        Failed::new(format!("render server {}: no socket: {last}", self.dir.display()))
    }
}

/// What check.sh asks of the graphics driver.
pub fn driver(w: &World) -> Result<()> {
    let (mut a, _) = server_sandbox(w, Path::new(""))?;
    let native = real(&w.native)?;
    a.ro(&native, &native);
    a.add(&[&native.join("bin/ahl_check"), &"vulkan"]);
    exec(None, a, false)
}

/// The VA-API helper's codec process (native/vaapi.c), which reads the videos of apps and web pages: the GPU, the system's libraries and
/// the socket it inherits, no file of the user's or the world's, no network, and of the system calls what an app has.
pub fn codec(w: &World, args: &[OsString]) -> Result<()> {
    let native = real(&w.native)?;
    let mut a = Args::new();
    a.options("--die-with-parent --unshare-all --cap-drop ALL");
    let filter = a.inherit(app_filter(w)?)?;
    a.add(&[&"--seccomp", &filter]);
    a.ro("/usr", "/usr");
    a.try_ro("/etc", "/etc");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    gpu_devices().iter().for_each(|d| a.add(&[&"--dev-bind-try", d, d]));
    a.ro("/sys", "/sys");
    a.ro(&native, &native);
    a.options("--chdir / --clearenv");
    // the variables by which a user picks or sets his driver
    let mut vars: Vec<(OsString, OsString)> = std::env::vars_os().filter(|(n, _)| n.to_str().is_some_and(driver_variable)).collect();
    vars.sort();
    vars.iter().for_each(|(n, v)| a.set(n, v));
    a.add(&[&native.join("bin/ahl_vaapi_codec")]);
    a.all(args.iter().cloned());
    exec(None, a, false)
}

fn driver_variable(name: &str) -> bool {
    ["LIBVA_", "MESA_", "__NV", "__GL", "NVD_"].iter().any(|p| name.starts_with(p)) || name == "DRI_PRIME" || name == "LANG"
}

/// The system calls of an app's sandbox (ahl world).
pub fn app_filter(w: &World) -> Result<File> {
    let f = w.made.join("app-seccomp.bpf");
    File::open(&f).about(f.display())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn patterns_as_the_shell_has_them() {
        for (pattern, name, is) in [
            ("nvidia[0-9]*", "nvidia0", true),
            ("nvidia[0-9]*", "nvidia12", true),
            ("nvidia[0-9]*", "nvidiactl", false),
            ("a?c", "abc", true),
            ("a?c", "ac", false),
            ("*", "", true),
            ("[ab-d]x", "cx", true),
            ("[ab-d]x", "ex", false),
            ("a[", "a[", true),
        ] {
            assert_eq!(like(pattern.as_bytes(), name.as_bytes()), is, "{pattern} {name}");
        }
        assert_eq!(paths_like("/dev/nul[l]"), [PathBuf::from("/dev/null")]);
        assert!(paths_like("/dev/no-such-*").is_empty());
    }

    #[test]
    fn a_server_is_waited_for_while_it_lives() {
        let dir = std::env::temp_dir().join(format!("ahl-render-{}", std::process::id()));
        std::fs::create_dir(&dir).unwrap();
        let server = |seconds: &str| {
            let child = Command::new("sleep").arg(seconds).spawn().unwrap();
            let process = pidfd_open(Pid::from_child(&child), PidfdFlags::empty()).unwrap();
            (child, Server { dir: dir.clone(), process })
        };
        let (mut child, s) = server("30");
        let later = s.socket();
        let maker = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            std::fs::write(later, "").unwrap();
        });
        s.ready().unwrap();
        maker.join().unwrap();
        child.kill().unwrap();
        child.wait().unwrap();
        // one that ended is said at once, with its last words
        std::fs::remove_file(s.socket()).unwrap();
        std::fs::write(dir.join("server.log"), "one\ntwo\nthree\ngone\n").unwrap();
        let begun = Instant::now();
        assert!(s.ready().unwrap_err().text.ends_with("no socket: two\nthree\ngone") && begun.elapsed() < Duration::from_secs(5));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
