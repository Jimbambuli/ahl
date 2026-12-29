//! The arguments of a sandbox, in the order bwrap applies them.

use crate::World;
use base::{env, About, Failed, Result};
use rustix::io::{fcntl_dupfd_cloexec, fcntl_setfd, FdFlags};
use std::ffi::{OsStr, OsString};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// init's PATH on a device; /bin links to /system/bin there, as bionic's popen and system run /bin/sh where it exists.
pub const DEVICE_PATH: &str = "/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:\
    /system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin";

#[derive(Default)]
pub struct Args {
    list: Vec<OsString>,
    /// what the sandbox inherits, open until its bwrap runs
    held: Vec<OwnedFd>,
}

type Str<'a> = &'a dyn AsRef<OsStr>;

impl Args {
    pub fn new() -> Args {
        Args::default()
    }

    pub fn add(&mut self, args: &[Str]) {
        self.list.extend(args.iter().map(|a| a.as_ref().to_owned()));
    }

    /// Before all others.
    pub fn first(&mut self, args: &[Str]) {
        self.list.splice(..0, args.iter().map(|a| a.as_ref().to_owned()));
    }

    /// Bare options, as they are written.
    pub fn options(&mut self, words: &str) {
        self.list.extend(words.split_whitespace().map(OsString::from));
    }

    pub fn all(&mut self, args: impl IntoIterator<Item = OsString>) {
        self.list.extend(args);
    }

    pub fn ro(&mut self, from: impl AsRef<OsStr>, to: impl AsRef<OsStr>) {
        self.add(&[&"--ro-bind", &from, &to]);
    }
    pub fn rw(&mut self, from: impl AsRef<OsStr>, to: impl AsRef<OsStr>) {
        self.add(&[&"--bind", &from, &to]);
    }
    /// only where it is there
    pub fn try_ro(&mut self, from: impl AsRef<OsStr>, to: impl AsRef<OsStr>) {
        self.add(&[&"--ro-bind-try", &from, &to]);
    }
    pub fn try_rw(&mut self, from: impl AsRef<OsStr>, to: impl AsRef<OsStr>) {
        self.add(&[&"--bind-try", &from, &to]);
    }
    pub fn link(&mut self, target: &str, at: &str) {
        self.add(&[&"--symlink", &target, &at]);
    }
    pub fn set(&mut self, name: impl AsRef<OsStr>, value: impl AsRef<OsStr>) {
        self.add(&[&"--setenv", &name, &value]);
    }

    /// FILE for the sandbox to inherit: its number there, above those with a meaning (a HAL's socket is 9, helper::beside).
    pub fn inherit(&mut self, file: impl Into<OwnedFd>) -> Result<String> {
        let fd = fcntl_dupfd_cloexec(file.into(), 10).about("a descriptor for the sandbox")?;
        fcntl_setfd(&fd, FdFlags::empty()).about("a descriptor for the sandbox")?;
        let number = fd.as_raw_fd().to_string();
        self.held.push(fd);
        Ok(number)
    }

    /// CONTENT, small, for the sandbox to read: the number of its descriptor there, which is none of the low ones that programs have for their own.
    pub fn data(&mut self, content: &[u8]) -> Result<String> {
        let (read, write) = rustix::pipe::pipe_with(rustix::pipe::PipeFlags::CLOEXEC).about("a pipe")?;
        let read = fcntl_dupfd_cloexec(&read, 10).about("a pipe")?;
        if content.len() > 4096 {
            return Err(Failed::new("too much for a pipe"));
        }
        std::io::Write::write_all(&mut std::fs::File::from(write), content).about("a pipe")?;
        self.inherit(read)
    }

    /// The system's /usr with what is beside it: links into it, or the directory where the distribution still has one (Alpine).
    pub fn system_dirs(&mut self) {
        self.system_dir(&["lib", "lib64", "bin"]);
    }
    pub fn system_dir(&mut self, names: &[&str]) {
        for d in names {
            let (at, usr) = (format!("/{d}"), format!("usr/{d}"));
            if Path::new(&at).is_dir() && !Path::new(&at).is_symlink() {
                self.ro(&at, &at)
            } else {
                self.link(&usr, &at)
            }
        }
    }

    /// The files of the machine's names in /proc, which SELinux closes to apps and the shell (proc_hostname): files nobody may read.
    pub fn no_names(&mut self) -> Result<()> {
        for f in ["hostname", "domainname"] {
            let empty = std::fs::File::open("/dev/null").about("/dev/null")?;
            let fd = self.inherit(empty)?;
            self.add(&[&"--perms", &"0000", &"--ro-bind-data", &fd, &format!("/proc/sys/kernel/{f}")]);
        }
        Ok(())
    }

    /// No link leads a sandbox out of the data directory, whoever made it: where each path below it that is mounted really is (or in the
    /// device tree: /product's).
    pub fn inside(&self, w: &World) -> Result<()> {
        const BINDS: [&str; 6] = ["--bind", "--ro-bind", "--bind-try", "--ro-bind-try", "--replace", "--cache"];
        let mut args = self.list.iter();
        while let Some(option) = args.next() {
            if !BINDS.iter().any(|b| option == b) {
                continue;
            }
            let (Some(from), _) = (args.next().map(Path::new), args.next()) else { break };
            let data = [&w.at.home, &w.real];
            if !data.iter().any(|d| from.starts_with(d) && from != d.as_path()) || !from.exists() {
                continue;
            }
            let is = from.canonicalize().about(from.display())?;
            if !is.starts_with(&w.real) && !is.starts_with(&w.device) {
                return Err(stray(from, Some(&is)));
            }
        }
        Ok(())
    }

    pub fn into_list(self) -> (Vec<OsString>, Vec<OwnedFd>) {
        (self.list, self.held)
    }
}

pub fn stray(path: &Path, to: Option<&Path>) -> Failed {
    let to = to.map_or("nowhere".into(), |t| t.display().to_string());
    Failed::new(format!("{} leads to {to}: not started", path.display()))
}

/// The real path of PATH, whose last name may be missing.
pub fn real(path: &Path) -> Result<PathBuf> {
    if let Ok(p) = path.canonicalize() {
        return Ok(p);
    }
    let (Some(up), Some(name)) = (path.parent(), path.file_name()) else { return Err(Failed::new(format!("{}: no such path", path.display()))) };
    Ok(up.canonicalize().about(path.display())?.join(name))
}

/// Goes on as COMMAND, whose further arguments are the sandbox's command, or as the sandbox: no return but for a failure. quiet: with no
/// input and no output; what goes wrong until the sandbox runs is said, what runs in it closes the standard error itself (jni/appzygote_device.c).
pub fn exec(command: Option<Command>, args: Args, quiet: bool) -> Result<()> {
    let (list, _held) = args.into_list();
    let mut c = match command {
        Some(mut c) => {
            c.arg("bwrap");
            c
        }
        None => Command::new("bwrap"),
    };
    c.args(list);
    if env("AHL_BOX_TRACE").is_some() {
        eprintln!("ahl: {c:?}"); // every sandbox into its log (debugging)
    }
    if quiet {
        c.stdin(Stdio::null()).stdout(Stdio::null());
    }
    let e = c.exec();
    Err(Failed { status: 127, text: format!("{}: {e}", c.get_program().to_string_lossy()) })
}
