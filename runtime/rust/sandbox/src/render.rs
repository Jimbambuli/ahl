//! The Android world's GPU: its processes have no /dev/dri; their Vulkan (Mesa's Venus, ro.hardware.vulkan=virtio) goes over vtest to a
//! render server of their own (virglrenderer, components/venus.sh), a process of the desktop's side and the only one with the GPU, at
//! /dev/socket/venus (debug.mesa.vtest.socket.name). Each has a shader cache of its own: what one writes, no other reads.
//! Venus only (--no-virgl): GLES is ANGLE on Vulkan, so virglrenderer's GL renderer is never needed.

use crate::bwrap::{exec, real, Args};
use crate::filter::render;
use crate::gpu::{self, given};
use crate::{mkdir, World};
use base::wait::{self, until_there, Came};
use base::{conversions, env, About, Failed, Result};
use rustix::process::{pidfd_open, pidfd_send_signal, Pid, PidfdFlags, Signal};
use std::ffi::{OsStr, OsString};
use std::fs::File;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// The card this command's render server draws with (gpu::CARD).
pub fn card() -> Option<String> {
    env(gpu::CARD).and_then(|c| c.into_string().ok())
}

/// What a render server sees and has as its environment. CARD: a card's id, none: every card.
fn server_sandbox(w: &World, cache: &Path, card: Option<&str>) -> Result<(Args, PathBuf)> {
    let venus = real(&w.tree.join("venus"))?;
    let mut a = Args::new();
    // no network, nothing of the user or the world
    a.options("--die-with-parent --new-session --unshare-all --cap-drop ALL");
    // the system's libraries, its Vulkan driver among them, and the GPU
    a.ro("/usr", "/usr");
    a.try_ro("/etc", "/etc");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    // (the driver the session names: host/src/world.rs)
    let named = env("VK_DRIVER_FILES");
    let given = given(card, named.as_ref().map(|d| d.to_str().unwrap_or("?")));
    given.devices.iter().for_each(|d| a.add(&[&"--dev-bind-try", d, d]));
    let calls = a.data(&render(given.measured))?;
    a.add(&[&"--seccomp", &calls]);
    a.ro("/sys", "/sys");
    a.ro(&venus, &venus);
    a.options("--clearenv");
    a.set("LD_LIBRARY_PATH", venus.join("lib"));
    a.set("RENDER_SERVER_EXEC_PATH", venus.join("libexec/virgl_render_server"));
    a.set("XDG_CACHE_HOME", cache);
    for (option, value) in conversions() {
        a.set(option, value);
    }
    if let Some(drivers) = named.or(given.drivers.map(Into::into)) {
        a.set("VK_DRIVER_FILES", drivers);
    }
    Ok((a, venus))
}

/// Whose server it is. The composer's alone also makes DRM syncobjs, for the desktop's explicit synchronization: every command more
/// of a server is one more that an app reaches.
#[derive(Clone, Copy, PartialEq)]
pub enum Of {
    Composer,
    Other,
}

/// The server with its socket DIR/vtest and its cache in CACHE; both made here, DIR anew.
fn server(w: &World, dir: &Path, cache: &Path, of: Of, card: Option<&str>) -> Result<Args> {
    match std::fs::remove_dir_all(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e).about(dir.display()),
        _ => {}
    }
    mkdir(dir)?;
    mkdir(cache)?;
    let (mut a, venus) = server_sandbox(w, cache, card)?;
    a.rw(dir, dir);
    a.rw(cache, cache);
    a.add(&[&"--chdir", &dir, &venus.join("bin/virgl_test_server")]);
    a.options("--venus --no-virgl --socket-path=vtest");
    if of == Of::Composer {
        a.options("--sync-objects");
    }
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
    pub fn start(w: &World, dir: PathBuf, cache: &Path, of: Of) -> Result<Server> {
        Server::start_on(w, dir, cache, of, card().as_deref())
    }

    pub fn start_on(w: &World, dir: PathBuf, cache: &Path, of: Of, card: Option<&str>) -> Result<Server> {
        Server::begin(dir.clone(), server(w, &dir, cache, of, card)?)
    }

    /// An app's, whose sandbox gets its cache later: what bwrap says of it (--info-fd) in INFO, which the sandbox does not have.
    pub fn start_neutral(w: &World, dir: PathBuf, cache: &Path, info: &Path) -> Result<Server> {
        let mut a = server(w, &dir, cache, Of::Other, card().as_deref())?;
        let fd = a.inherit(File::create(info).about(info.display())?)?;
        a.first(&[&"--info-fd", &fd]);
        Server::begin(dir, a)
    }

    fn begin(dir: PathBuf, args: Args) -> Result<Server> {
        let (args, _held) = args.into_list();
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
    let (mut a, _) = server_sandbox(w, Path::new(""), card().as_deref())?;
    let native = real(&w.native)?;
    a.ro(&native, &native);
    a.add(&[&native.join("bin/ahl_check"), &"vulkan"]);
    exec(None, a, false)
}

/// The cards an app may draw with, a line each: ID and gpu::Name. Nothing where there is no choice; one without a Vulkan driver of its own is none.
pub fn cards(w: &World) -> Result<()> {
    let all = gpu::cards();
    let mut asked = vec![];
    for c in all.iter().filter(|_| all.len() > 1) {
        let mut ask = w.command(&w.helper("ahl"));
        ask.args(["sandbox", "driver"]).env(gpu::CARD, &c.id).stdin(Stdio::null()).stdout(Stdio::piped());
        asked.push((c, ask.spawn().about("ahl sandbox driver")?));
    }
    let mut named = vec![];
    for (c, answer) in asked {
        let said = answer.wait_with_output().about("ahl sandbox driver")?;
        named.extend(gpu::name(&String::from_utf8_lossy(&said.stdout)).map(|n| (&c.id, n)));
    }
    if named.len() > 1 {
        named.iter().for_each(|(id, name)| println!("{id} {name}"));
    }
    Ok(())
}

/// The name of this command's card (gpu::Name); nothing if its driver has none. Asks the driver, which wakes a card that sleeps.
pub fn name(w: &World) -> Result<()> {
    let said = w.command(&w.helper("ahl")).args(["sandbox", "driver"]).stdin(Stdio::null()).output().about("ahl sandbox driver")?;
    if let Some(name) = gpu::name(&String::from_utf8_lossy(&said.stdout)) {
        println!("{name}");
    }
    Ok(())
}

/// The card CHOSEN names, by its id now; nothing if it is not there or the world's own.
pub fn chosen(chosen: &str) {
    let all = gpu::cards();
    let world = card().and_then(|w| gpu::find(&all, &w));
    if let Some(c) = gpu::find(&all, chosen).filter(|c| all.len() > 1 && world != Some(*c)) {
        println!("{}", c.id);
    }
}

/// The VA-API helper's codec process (rust/vaapi_codec), which reads the videos of apps and web pages: the GPU, the system's libraries and
/// the socket that is its standard input, no file of the user's or the world's, no network, and of the system calls what an app has. ASK: it says what it decodes and ends;
/// that is asked without a world too, which makes the filter.
pub fn codec(w: &World, ask: bool) -> Result<()> {
    let native = real(&w.native)?;
    let mut a = Args::new();
    a.options("--die-with-parent --unshare-all --cap-drop ALL");
    if !ask {
        let filter = a.inherit(app_filter(w)?)?;
        a.add(&[&"--seccomp", &filter]);
    }
    a.ro("/usr", "/usr");
    a.try_ro("/etc", "/etc");
    a.system_dirs();
    a.options("--proc /proc --dev /dev");
    // (the world's card: Android has one list of codecs for all apps)
    given(card().as_deref(), None).devices.iter().for_each(|d| a.add(&[&"--dev-bind-try", d, d]));
    a.ro("/sys", "/sys");
    a.ro(&native, &native);
    a.options("--chdir / --clearenv");
    // the variables by which a user picks or sets his driver
    let mut vars: Vec<(OsString, OsString)> = std::env::vars_os().filter(|(n, _)| n.to_str().is_some_and(driver_variable)).collect();
    vars.sort();
    vars.iter().for_each(|(n, v)| a.set(n, v));
    let program = codec_program(&native.join("bin"), Path::new("/"));
    if ask && program.is_err() {
        println!("no ffmpeg");
    }
    a.add(&[&program?]);
    if ask {
        a.options("--ask");
    }
    exec(None, a, false)
}

fn is_64_bit(library: &Path) -> bool {
    use std::io::Read;
    let mut head = [0; 5];
    File::open(library).and_then(|mut f| f.read_exact(&mut head)).is_ok() && head == *b"\x7fELF\x02"
}

/// The codec process of PROGRAMS for the FFmpeg of the system at ROOT: an AppImage's has its own in it; the packages have one for each major version,
/// ahl_vaapi_codec-N for libavcodec.so.N, and the newest whose library is there is it.
fn codec_program(programs: &Path, root: &Path) -> Result<PathBuf> {
    const NAME: &str = "ahl_vaapi_codec";
    let one = programs.join(NAME);
    if one.exists() {
        return Ok(one);
    }
    let names = std::fs::read_dir(programs).about(programs.display())?.filter_map(|f| f.ok()?.file_name().into_string().ok());
    let mut versions: Vec<u32> = names.filter_map(|n| n.strip_prefix(NAME)?.strip_prefix('-')?.parse().ok()).collect();
    versions.sort_by(|a, b| b.cmp(a));
    // where the loader looks: glibc's list of all libraries (a name is not apart there, it is the end of its path), musl's directories
    let list = std::fs::read(root.join("etc/ld.so.cache")).unwrap_or_default();
    let listed: Vec<PathBuf> = list.split(|b| *b == 0).filter_map(|p| Some(root.join(OsStr::from_bytes(p.strip_prefix(b"/")?)))).collect();
    let there = |n: &u32| {
        let library = format!("libavcodec.so.{n}");
        listed.iter().any(|p| p.ends_with(&library) && is_64_bit(p))
            || ["lib", "usr/lib", "usr/local/lib"].iter().any(|d| is_64_bit(&root.join(d).join(&library)))
    };
    match versions.iter().find(|n| there(n)) {
        Some(n) => Ok(programs.join(format!("{NAME}-{n}"))),
        None => Err(Failed::new(format!("no FFmpeg that AHL has a codec process for: libavcodec.so of {versions:?}"))),
    }
}

fn driver_variable(name: &str) -> bool {
    ["LIBVA_", "MESA_", "__NV", "__GL", "NVD_"].iter().any(|p| name.starts_with(p)) || name == "DRI_PRIME" || name == "LANG"
}

/// The system calls of an app's sandbox (ahl world).
pub fn app_filter(w: &World) -> Result<File> {
    filter(w, "app")
}

/// All calls, but malloc() leaves errno alone on every kernel (ahl world): the sandboxes of the device's other programs.
pub fn other_filter(w: &World) -> Result<File> {
    filter(w, "other")
}

fn filter(w: &World, name: &str) -> Result<File> {
    let f = w.made.join(format!("{name}-seccomp.bpf"));
    File::open(&f).about(f.display())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_codec_process_is_that_of_the_systems_ffmpeg() {
        let root = std::env::temp_dir().join(format!("ahl-codec-{}", std::process::id()));
        let programs = root.join("bin");
        std::fs::create_dir_all(root.join("etc")).unwrap();
        std::fs::create_dir_all(root.join("usr/lib")).unwrap();
        std::fs::create_dir(&programs).unwrap();
        for n in ["61", "62", "100", "x"] {
            std::fs::write(programs.join(format!("ahl_vaapi_codec-{n}")), "").unwrap();
        }
        let chosen = || codec_program(&programs, &root).map(|p| p.file_name().unwrap().to_str().unwrap().to_owned());
        assert!(chosen().unwrap_err().text.ends_with("[100, 62, 61]"));
        // as ldconfig writes it: paths alone
        std::fs::write(root.join("etc/ld.so.cache"), "glibc\0/usr/lib64/libavcodec.so.61\0/usr/lib64/libavcodec.so.620\0/usr/lib32/libavcodec.so.62\0")
            .unwrap();
        for (dir, n, class) in [("usr/lib64", 61, 2), ("usr/lib32", 62, 1)] {
            std::fs::create_dir(root.join(dir)).unwrap();
            std::fs::write(root.join(dir).join(format!("libavcodec.so.{n}")), [0x7f, b'E', b'L', b'F', class]).unwrap();
        }
        assert_eq!(chosen().unwrap(), "ahl_vaapi_codec-61");
        std::fs::write(root.join("usr/lib/libavcodec.so.62"), b"\x7fELF\x02").unwrap();
        assert_eq!(chosen().unwrap(), "ahl_vaapi_codec-62");
        std::fs::write(programs.join("ahl_vaapi_codec"), "").unwrap();
        assert_eq!(chosen().unwrap(), "ahl_vaapi_codec");
        std::fs::remove_dir_all(root).unwrap();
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
