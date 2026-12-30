//! The sandboxes of the Android world's processes, each a bwrap sandbox with the device's layout: ahl sandbox ROLE ARG...
//!   hal SOCK UID PROGRAM ARG...   a native process of the Android world (ahl.Hals)
//!   neutral NAME                  a sandbox with AOSP's zygote before its app is known (ahl.SystemZygote)
//!   appzygote PACKAGE UID SOCK    makes such a one the app's (AHL_APP_INTO)
//!   am [cmd] COMMAND...           the shell client (ahl.Shell), uid 2000, only the shell's socket
//!   adbd                          AOSP's adbd in the shell's sandbox, only in a CTS test world
//!   reader SOCK                   read-only views of the storage and the apps' data
//!   driver                        what the graphics driver says (ahl_check vulkan), asked in a render server's sandbox
//!   cards                         the graphics cards an app may draw with, "ID NAME" a line, where there is a choice (ahl.Cards)
//!   card ID                       the id of the card a choice names, if it is there and not the world's
//!   connect SOCKET                beside a helper's sandbox: its connections to a service of the desktop
//!   helper NAME [ARG...]         a helper of a HAL that has a sandbox of its own: what the desktop has for it
//!   codec                         the VA-API helper's codec process (rust/vaapi)
//!   logdw DIR                     logd's socket at DIR/logdw with init.rc's queue length, handed over on the standard input
//! Environment: AHL_TREE (the tree; default: the one this program is in), AHL_B and AHL_N (its broker and native parts), AHL_RUN or
//! AHL_HOME (the data directory, base::layout), and what each role names.

#![forbid(unsafe_code)]

mod app;
pub mod bwrap;
mod connect;
pub mod filter;
pub mod gpu;
mod hal;
pub mod helper;
mod logdw;
mod reader;
pub mod render;
mod shell;

use base::dir::Dir;
use base::layout::Layout;
use base::{env, About, Failed, Result};
use bwrap::Args;
use rustix::process::{getrlimit, setrlimit, Resource, Rlimit};
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process::Command;

pub fn run(args: Vec<OsString>) -> Result<()> {
    let usage = |what: &str| Failed { status: 2, text: format!("usage: ahl sandbox {what}") };
    let Some((role, args)) = args.split_first() else { return Err(usage("ROLE ARG...")) };
    if role == "logdw-inside" && args.is_empty() {
        return logdw::inside(); // (in its sandbox, which has none of the world's paths)
    }
    let w = World::of_environment()?;
    match (role.to_str().unwrap_or(""), args) {
        ("hal", [sock, uid, program @ ..]) if !program.is_empty() => hal::run(&w, Path::new(sock), uid, program),
        ("appzygote", [package, uid, sock]) => app::assign(&w, package, uid, Path::new(sock)),
        ("neutral", [name]) => app::neutral(&w, name),
        ("am", command) => shell::run(&w, command, false),
        ("adbd", []) => shell::run(&w, &[], true),
        ("reader", [sock]) => reader::run(&w, Path::new(sock)),
        ("driver", []) => render::driver(&w),
        ("cards", []) => render::cards(&w),
        ("card", [id]) => {
            render::chosen(id.to_str().unwrap_or(""));
            Ok(())
        }
        ("connect", [socket]) => connect::run(Path::new(socket)),
        ("helper", [name, args @ ..]) => helper::run(&w, name, args),
        ("codec", []) => render::codec(&w),
        ("logdw", [dir]) => logdw::run(&w, Path::new(dir)),
        (role, _) => Err(usage(&format!("ROLE ARG...: no role {role} with these arguments"))),
    }
}

/// How many files an app may have open, init.rc's nofile.
const FILES: u64 = 32768;

/// Every process inherits it: a desktop session's soft limit of 1024 makes the bionic linker answer EMFILE with "library ... not found" (hwui's EGL wrapper, the broker
/// aborts); the broker also holds every session's descriptors. And the kernel refuses a sender (ETOOMANYREFS: Binder calls fail) while the user's programs, all of them
/// together, have more descriptors under way than his own limit: twice an app's (app_files), for apps alone cannot come that far.
pub fn open_files() -> Result<()> {
    let files = getrlimit(Resource::Nofile);
    let most = Some(files.maximum.map_or(2 * FILES, |m| m.min(2 * FILES)));
    setrlimit(Resource::Nofile, Rlimit { current: most, ..files }).about("the limit of open files")
}

/// An app's: hard as init's, it cannot raise it.
pub fn app_files() -> Result<()> {
    let most = Some(getrlimit(Resource::Nofile).maximum.map_or(FILES, |m| m.min(FILES)));
    setrlimit(Resource::Nofile, Rlimit { current: most, maximum: most }).about("an app's limit of open files")
}

/// Where everything is.
pub struct World {
    pub tree: PathBuf,
    /// the tree's parts broker and native (its helpers), and the device build
    pub broker: PathBuf,
    pub native: PathBuf,
    pub device: PathBuf,
    pub at: Layout,
    /// the real path of the data directory
    pub real: PathBuf,
    /// what ahl world made: sockets and the seccomp filter of the apps
    pub made: PathBuf,
    /// what every sandbox reads as one read-only view (ahl world), beside the property area
    pub public: PathBuf,
    pub props: PathBuf,
}

impl World {
    pub fn of_environment() -> Result<World> {
        let tree = match env("AHL_TREE") {
            Some(t) => t.into(),
            None => {
                // TREE/own/bin/ahl, by the name it was called by: the store it is in has no tree
                let me = std::env::args_os().next().unwrap_or_default();
                let me = std::path::absolute(me).about("this program's path")?;
                me.ancestors().nth(3).ok_or_else(|| Failed::new("no tree around this program"))?.to_path_buf()
            }
        };
        let (broker, native) = (env("AHL_B").map(PathBuf::from), env("AHL_N").map(PathBuf::from));
        World::of(tree, Layout::of_environment(), broker, native)
    }

    /// Of AHL_TREE and AHL_HOME alone, whatever else an environment names: a world that begins.
    pub fn new() -> Result<World> {
        let named = |name: &str| env(name).map(PathBuf::from).ok_or_else(|| Failed::new(format!("{name} is not set")));
        let tree = named("AHL_TREE")?;
        let (broker, native) = (tree.join("broker"), tree.join("own"));
        World::of(tree, Layout::at(named("AHL_HOME")?, None), Some(broker), Some(native))
    }

    fn of(tree: PathBuf, at: Layout, broker: Option<PathBuf>, native: Option<PathBuf>) -> Result<World> {
        let real = env("AHL_REAL").map(PathBuf::from).filter(|r| same(r, &at.home));
        let (public, props) = (at.view("pub"), at.view("props"));
        let part = |named: Option<PathBuf>, name: &str| named.map_or_else(|| bwrap::real(&tree.join(name)), Ok);
        Ok(World {
            broker: part(broker, "broker")?,
            native: part(native, "own")?,
            device: bwrap::real(&tree.join("device"))?,
            // (ahl check asks the driver where it is not to be seen)
            real: real.unwrap_or_else(|| bwrap::real(&at.home).unwrap_or_else(|_| at.home.clone())),
            made: at.run.join("device"),
            tree,
            at,
            public,
            props,
        })
    }

    pub fn helper(&self, name: &str) -> PathBuf {
        self.native.join("bin").join(name)
    }

    /// A program of AHL's, outside the sandbox it starts: with the paths in its environment.
    pub fn command(&self, program: &Path) -> Command {
        let mut c = Command::new(program);
        c.envs(self.at.environment()).env("AHL_B", &self.broker).env("AHL_N", &self.native).env("AHL_REAL", &self.real);
        c
    }

    /// The program that starts a sandbox with the shared storage of the Android uid USER mounted at DIR (storagemount); PACKAGES
    /// have directories of their own mounted within.
    pub fn storage_mount<'a>(&self, user: &str, dir: &Path, packages: impl Iterator<Item = &'a String>) -> Command {
        let mut c = self.command(&self.helper("storagemount"));
        c.arg(self.at.view("fuse").join("sock")).arg(user).arg(dir).args(packages).arg("--");
        c
    }

    /// PATH of the data directory, by its path or its real one, held; made where it is missing, never through a link.
    pub fn dir(&self, path: &Path) -> Result<Dir> {
        match path.strip_prefix(&self.real) {
            Ok(below) => self.at.dir(&self.at.home.join(below)),
            Err(_) => self.at.dir(path),
        }
    }

    /// aconfigd's flag storage, read only in every process as on a device, else an app reads no flag of the new storage.
    pub fn flags(&self, a: &mut Args) {
        for d in ["maps", "boot"] {
            a.try_ro(self.public.join("aconfig").join(d), format!("/metadata/aconfig/{d}"));
        }
    }

    pub fn socket(&self, a: &mut Args, name: &str) {
        self.socket_as(a, name, name);
    }
    /// A socket of the world at its place in /dev/socket, where there is one.
    pub fn socket_as(&self, a: &mut Args, name: &str, at: &str) {
        a.try_rw(self.made.join("socket").join(name), format!("/dev/socket/{at}"));
    }

    /// Where a /data directory of the world is: some are directly in the data directory.
    pub fn data(&self, path: &str) -> PathBuf {
        let name = path.trim_start_matches("/data/");
        match base::layout::SHARED.contains(&name) {
            true => self.real.join(name.rsplit('/').next().unwrap_or(name)),
            false => self.at.sys.join(name),
        }
    }

    /// The desktop's folders in the shared storage by their desktop paths (AHL_FOLDERS: ANDROID=DESKTOP:...).
    pub fn folders(&self) -> Vec<PathBuf> {
        let all = env("AHL_FOLDERS").unwrap_or_default();
        let folders = all.as_bytes().split(|b| *b == b':').filter(|f| !f.is_empty());
        folders.map(|f| PathBuf::from(pair(OsStr::from_bytes(f)).1)).collect()
    }
}

pub fn same(a: &Path, b: &Path) -> bool {
    matches!((a.metadata(), b.metadata()), (Ok(a), Ok(b)) if (a.dev(), a.ino()) == (b.dev(), b.ino()))
}

fn lines(path: &Path) -> Result<Vec<OsString>> {
    let all = std::fs::read(path).about(path.display())?;
    let all = all.strip_suffix(b"\n").unwrap_or(&all);
    if all.is_empty() {
        return Ok(vec![]);
    }
    Ok(all.split(|b| *b == b'\n').map(|l| OsString::from_vec(l.to_vec())).collect())
}

/// NAME=VALUE; without a =: both the whole.
fn pair(s: &OsStr) -> (OsString, OsString) {
    let b = s.as_bytes();
    let (name, value) = b.iter().position(|c| *c == b'=').map_or((b, b), |i| (&b[..i], &b[i + 1..]));
    (OsString::from_vec(name.to_vec()), OsString::from_vec(value.to_vec()))
}

pub fn is_socket(path: &Path) -> bool {
    use std::os::unix::fs::FileTypeExt;
    path.metadata().is_ok_and(|m| m.file_type().is_socket())
}

fn mkdir(path: &Path) -> Result<()> {
    std::fs::create_dir_all(path).about(path.display())
}

/// The socket of a D-Bus address: unix:path=SOCKET,...;...
pub fn bus_socket(address: &OsStr) -> Option<PathBuf> {
    let first = address.to_str()?.split(';').next()?.strip_prefix("unix:")?;
    first.split(',').find_map(|p| p.strip_prefix("path=")).map(PathBuf::from)
}

/// The bus for HELPER: the filter with its services alone (host/src/buses.rs), where the world has one; a test's world has the environment's, VARIABLE.
fn bus_address(w: &World, helper: &str, variable: &str) -> OsString {
    let own = w.at.outside.join("bus").join(helper);
    if !is_socket(&own) {
        // (the libraries look for a system bus at its place, for a session's in more than one)
        let none = if variable.contains("SYSTEM") { "unix:path=/run/dbus/system_bus_socket" } else { "disabled:" };
        return env(variable).unwrap_or(none.into());
    }
    let mut address = OsString::from("unix:path=");
    address.push(own);
    address
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bus_addresses() {
        let socket = |a: &str| bus_socket(OsStr::new(a));
        assert_eq!(socket("unix:path=/run/bus"), Some("/run/bus".into()));
        assert_eq!(socket("unix:guid=1,path=/run/bus,x=y;unix:path=/other"), Some("/run/bus".into()));
        assert_eq!((socket("unix:abstract=/x"), socket("tcp:host=a,path=/x"), socket("")), (None, None, None));
    }
}
