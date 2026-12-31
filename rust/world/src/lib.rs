//! ahl world: the Android world and its broker, as ahl starts it, in a sandbox whose root and /dev are a writable tmpfs; AHL has init's role
//! there. The device world (components/device.sh) is read only at AHL_TREE/device, its fixed paths become symlinks in this sandbox's root
//! and /dev. Then init's steps (start.rs), and the broker in the device build's ART (broker.rs). The sandbox ends with the broker.

#![forbid(unsafe_code)]

mod broker;
mod data;
mod desktop;
mod events;
mod folders;
mod graphics;
mod linker;
mod props;
mod start;

use base::dir::Dir;
use base::layout::Layout;
use base::{env, About, Failed, Result};
use rustix::process::{setrlimit, Resource, Rlimit};
use sandbox::World;
use std::ffi::OsString;
use std::os::unix::fs::{symlink, PermissionsExt};
use std::path::{Path, PathBuf};

pub fn log(text: &str) {
    eprintln!("device-world: {text}");
}
macro_rules! log_line {
    ($($x:tt)*) => { $crate::log(&format!($($x)*)) };
}
pub(crate) use log_line;

/// Where the world's things are.
pub struct Paths {
    pub w: World,
    /// what is made here for the world and is nobody else's: the sockets, the desktop's answers
    pub v: PathBuf,
}

/// What it ends with is said as all of its lines: ahl looks for some of them.
pub fn run() -> Result<()> {
    init().map_err(|e| {
        log(&e.text);
        Failed { text: String::new(), ..e }
    })
}

fn init() -> Result<()> {
    let numbers = broker::Numbers::reserve()?; // (first of all, before another descriptor or thread)
    let w = World::new()?;
    limits()?;
    let p = Paths { v: w.made.clone(), w };
    p.anew()?;
    start::world(&p, numbers)
}

/// No core files, as on a device: a crash is reported by debuggerd, not to the desktop's crash reporting (a HAL crash loop flooded it).
fn limits() -> Result<()> {
    sandbox::open_files()?;
    setrlimit(Resource::Core, Rlimit { current: Some(0), maximum: Some(0) }).about("the limit of core files")
}

impl Paths {
    /// The views are of this start alone, and the sockets. The last one's views stay aside until the next start: a command begun with them may still be
    /// starting, finds no broker by its socket and begins again; without the properties it would wait for ever or end with nothing said. With them goes what an
    /// app has of code copies of versions that are removed.
    fn anew(&self) -> Result<()> {
        let home = &self.w.at.home;
        // (of one that crashed: a command took them for this one's)
        for s in [self.w.at.run.join("sock/shell.sock"), self.w.at.run.join("sock/ahl.sock"), self.w.at.shell.join("broker.sock")] {
            let _ = std::fs::remove_file(s);
        }
        let mut gone = vec![(home.join("venus-cache"), "mesa_shader_cache".to_string())];
        gone.extend(beginning(&self.w.at.dir(home)?, "old-")?.into_iter().map(|n| (home.clone(), n)));
        new_logs(&self.w.at.dir(&self.w.at.log)?)?;
        let old = home.join(format!("old-{}-{}", std::process::id(), std::time::UNIX_EPOCH.elapsed().unwrap_or_default().as_nanos()));
        std::fs::create_dir_all(&old).about(old.display())?;
        for e in std::fs::read_dir(home).about(home.display())?.flatten().filter(|e| e.file_name().to_string_lossy().starts_with("run-")) {
            std::fs::rename(e.path(), old.join(e.file_name())).about(e.path().display())?;
        }
        if self.v.exists() {
            std::fs::rename(&self.v, old.join("device")).about(self.v.display())?;
        }
        code_copies(&self.w);
        // (a thread of its own, which nothing waits for: thousands of files)
        let at = self.w.at.clone();
        std::thread::spawn(move || {
            for (dir, name) in gone {
                remove_like(&at, &dir, &name);
            }
        });
        for d in ["socket", "home", "propviews"]
            .map(|d| self.v.join(d))
            .iter()
            .chain(&["props", "desktop", "pub/linkerconfig", "pub/product"].map(|d| self.w.at.view(d)))
        {
            std::fs::create_dir_all(d).about(d.display())?;
        }
        std::fs::set_permissions(&self.v, PermissionsExt::from_mode(0o700)).about(self.v.display())?;
        for (view, name) in [("pub", "pub"), ("props", "props"), ("desktop", "socket/desktop")] {
            relink(&self.w.at.view(view), &self.v.join(name))?;
        }
        Ok(())
    }

    /// What every sandbox reads as one read-only view.
    pub fn public(&self, name: &str) -> PathBuf {
        self.w.public.join(name)
    }

    /// Declares FEATURES in the world's /product, the file by NAME.
    pub fn feature(&self, name: &str, features: &[&str]) -> Result<()> {
        self.permissions(name, features.iter().map(|f| format!("name=\"{f}\"")))
    }
    pub fn permissions(&self, name: &str, features: impl Iterator<Item = String>) -> Result<()> {
        let f = self.public("product/etc/permissions").join(format!("{name}.xml"));
        let lines: String = features.map(|a| format!("    <feature {a} />\n")).collect();
        std::fs::write(&f, format!("<permissions>\n{lines}</permissions>\n")).about(f.display())
    }
}

/// The apps' code copies of earlier versions, which keep removed versions' files (below a shared user id's directory only its packages', whose
/// names have a dot: root/ there is the /data its apps change).
fn code_copies(w: &World) {
    let dirs = |d: &Path| std::fs::read_dir(d).into_iter().flatten().flatten().map(|e| e.path()).collect::<Vec<_>>();
    for a in dirs(&w.at.apps) {
        let shared = a.file_name().is_some_and(|n| n.to_string_lossy().starts_with("uid-"));
        let packages = dirs(&a).into_iter().filter(|p| shared && p.file_name().is_some_and(|n| n.to_string_lossy().contains('.')));
        for d in packages.chain([a.clone()]).map(|d| d.join("root")).filter(|d| d.join("app").symlink_metadata().is_ok()) {
            if let Err(e) = w.at.dir(&d).and_then(|d| d.remove("app")) {
                log(&e.text);
            }
        }
    }
}

/// The names in D that begin with NAME.
fn beginning(d: &Dir, name: &str) -> Result<Vec<String>> {
    Ok(d.names()?.into_iter().filter_map(|(n, _)| n.into_string().ok()).filter(|n| n.starts_with(name)).collect())
}

/// Removes what is in DIR and begins with NAME.
fn remove_like(at: &Layout, dir: &Path, name: &str) {
    let removed = at.dir(dir).and_then(|d| beginning(&d, name)?.iter().map(|n| d.remove(n)).fold(Ok(()), Result::and));
    if let Err(e) = removed {
        log(&e.text);
    }
}

/// The apps' logs (PKG.log: a name with a dot) begin anew; the run before stays as NAME.log.1.
fn new_logs(logs: &Dir) -> Result<()> {
    let is = |n: &str| n.strip_suffix(".log").is_some_and(|n| n.contains('.'));
    for name in logs.names()?.iter().filter_map(|(n, _)| n.to_str()).filter(|n| is(n)) {
        if logs.stat(name.as_ref()).is_some_and(|s| s.st_size > 0) {
            logs.rename(name, logs, &format!("{name}.1"))?;
            logs.remove(format!("{name}.2"))?;
        }
    }
    Ok(())
}

/// AT as a symbolic link to TARGET, as `ln -sfn` makes it, with the directories above it; what is there and no directory goes.
pub fn relink(target: &Path, at: &Path) -> Result<()> {
    if at.read_link().is_ok_and(|t| t == target) {
        return Ok(());
    }
    if let Some(up) = at.parent() {
        std::fs::create_dir_all(up).about(at.display())?;
    }
    if at.symlink_metadata().is_ok_and(|m| !m.is_dir()) {
        std::fs::remove_file(at).about(at.display())?;
    }
    symlink(target, at).about(at.display())
}

/// AHL Settings' switches (ahl.AppConfig).
pub fn own_settings(sys: &Path) -> PathBuf {
    sys.join("system/app-config")
}
pub fn exists_line(file: &Path, line: &str) -> bool {
    std::fs::read_to_string(file).is_ok_and(|all| all.lines().any(|l| l == line))
}

/// The links in the root and /dev of this sandbox, each a mount point on a device: the broker's AHL_PATHS (jni/ahlpath.c) names them all.
#[derive(Default)]
pub struct MountPoints(OsString);

impl MountPoints {
    pub fn link(&mut self, target: &Path, at: &str) -> Result<()> {
        relink(target, Path::new(at)).map_err(|_| Failed { status: 2, text: format!("cannot make {at}: the root or /dev of this sandbox is not writable") })?;
        self.add(at, &target.canonicalize().about(target.display())?);
        Ok(())
    }
    pub fn add(&mut self, at: &str, real: &Path) {
        self.append(format!("{at}=").as_ref());
        self.0.push(real);
    }
    /// further ones as AHL_FOLDERS has them
    pub fn append(&mut self, list: &std::ffi::OsStr) {
        if !list.is_empty() {
            if !self.0.is_empty() {
                self.0.push(":");
            }
            self.0.push(list);
        }
    }
    pub fn list(&self) -> &std::ffi::OsStr {
        &self.0
    }
}

/// The WebView library's reservation in every zygote (frameworks/base webview-address-of-the-world): one address for all as on a device, below
/// the libraries.
fn webview_address() -> Result<Option<String>> {
    if std::env::consts::ARCH != "x86_64" {
        return Ok(None);
    }
    let mut random = [0; 4];
    rustix::rand::getrandom(&mut random, rustix::rand::GetRandomFlags::empty()).about("a random number")?;
    let slot = u64::from(u32::from_ne_bytes(random) % 0x10_0000);
    Ok(Some(format!("{:x}", 0x2000_0000_0000 + slot * 0x20_0000)))
}

fn starter(p: &Paths) -> Option<PathBuf> {
    let apk = env("AHL_STARTER_APK").map_or_else(|| p.w.tree.join("starter/ahl-settings.apk"), PathBuf::from);
    apk.is_file().then_some(apk)
}
