//! reader SOCK ROOT... : a sandbox of its own whose views of the shared storage and the apps' data are read only. It reopens the file of a
//! descriptor the broker hands it, so that a read-only descriptor given to an app of another uid group stays read only (a mount of this view
//! refuses writing, chmod, utimes, xattr: EROFS). It decides nothing: it opens only below its roots, only the same file (st_dev, st_ino).
//! ROOT: DIR, PREFIX=DIR or PREFIX=DIR=SUB (PREFIX/C/X is DIR/C/SUB/X: /data/data/PKG is DIR/PKG/ce).
//!
//! A message: the flags to open with (0 or O_PATH), the path; beside it the owner's descriptor. The answer: an errno, beside 0 the new descriptor.

#![forbid(unsafe_code)]

use base::{message, wait, About, Failed, Result};
use rustix::fs::{self, FileType, Mode, OFlags, ResolveFlags, StatVfsMountFlags};
use rustix::io::Errno;
use rustix::net::{accept_with, bind, listen, socket_with, AddressFamily, SocketAddrUnix, SocketFlags, SocketType};
use std::ffi::{OsStr, OsString};
use std::os::fd::{AsFd, BorrowedFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use storage::kernel::{lower_file, LowerFile};

const CLIENTS_MAX: usize = 64;
const PATH_LONGEST: usize = 4096;

fn main() -> ExitCode {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let Err(e) = run(&args);
    eprintln!("{}{}", if e.status == 2 { "" } else { "reader: " }, e.text);
    ExitCode::from(e.status)
}

fn run(args: &[OsString]) -> Result<std::convert::Infallible> {
    let [sock, roots @ ..] = args else { return Err(Failed { status: 2, text: "usage: reader SOCK ROOT...".into() }) };
    if roots.is_empty() {
        return Err(Failed { status: 2, text: "usage: reader SOCK ROOT...".into() });
    }
    let (sock, mut views) = (Path::new(sock), vec![]);
    for r in roots {
        match Root::of(r) {
            Ok(v) => views.push(v),
            Err(e) => eprintln!("reader: root {}: {e}", Path::new(r).display()),
        }
    }
    let listener = socket_with(AddressFamily::UNIX, SocketType::SEQPACKET, SocketFlags::CLOEXEC, None).about("a socket")?;
    let _ = std::fs::remove_file(sock);
    bind(&listener, &SocketAddrUnix::new(sock).about(sock.display())?).about(sock.display())?;
    listen(&listener, 16).about(sock.display())?;

    let mut clients: Vec<OwnedFd> = vec![];
    loop {
        let fds: Vec<BorrowedFd> = std::iter::once(listener.as_fd()).chain(clients.iter().map(|c| c.as_fd())).collect();
        let ready = wait::any(&fds, None).about("waiting")?;
        let mut each = ready[1..].iter();
        clients.retain(|c| !each.next().is_some_and(|r| r.input) || serve(&views, c).is_some());
        if ready[0].input {
            if let Ok(c) = accept_with(&listener, SocketFlags::CLOEXEC) {
                if clients.len() < CLIENTS_MAX {
                    clients.push(c);
                }
            }
        }
    }
}

/// One message of the broker's; none: the connection ends.
fn serve(roots: &[Root], client: &OwnedFd) -> Option<()> {
    let mut b = [0; 4 + PATH_LONGEST];
    let result = match message::receive(client, &mut b) {
        Ok(None) => return None,
        Ok(Some((n, fds))) => Asked::read(&b[..n], fds).and_then(|a| open(roots, &a)),
        Err(e) if e.kind() == std::io::ErrorKind::InvalidData => Err(Errno::INVAL),
        Err(_) => return None,
    };
    let (e, fd) = match &result {
        Ok(fd) => (0, vec![fd.as_fd()]),
        Err(e) => (e.raw_os_error(), vec![]),
    };
    // (the kernel may refuse the descriptor for now, too many are under way: the broker hears why, and makes a copy)
    message::send(client, &e.to_ne_bytes(), &fd)
        .or_else(|e| message::send(client, &e.raw_os_error().unwrap_or(Errno::IO.raw_os_error()).to_ne_bytes(), &[]))
        .ok()
}

struct Asked {
    path: Vec<u8>,
    /// a descriptor that only names the file (O_PATH)
    names: bool,
    owner: OwnedFd,
}

impl Asked {
    fn read(b: &[u8], mut fds: Vec<OwnedFd>) -> std::result::Result<Asked, Errno> {
        let (Some((flags, path)), Some(owner), true) = (b.split_first_chunk::<4>(), fds.pop(), fds.is_empty()) else { return Err(Errno::INVAL) };
        let names = match OFlags::from_bits_retain(u32::from_ne_bytes(*flags)) {
            OFlags::RDONLY => false,
            OFlags::PATH => true,
            _ => return Err(Errno::INVAL),
        };
        if path.is_empty() || path.contains(&0) {
            return Err(Errno::INVAL);
        }
        Ok(Asked { path: path.to_vec(), names, owner })
    }
}

/// The file of the owner's descriptor, opened in the first view that has it.
fn open(roots: &[Root], asked: &Asked) -> std::result::Result<OwnedFd, Errno> {
    let s = fs::fstat(&asked.owner)?;
    // open at a storage mount: the lower file (content MediaProvider changes has none: 0, which no file is)
    let file = lower_file(&asked.owner).unwrap_or(LowerFile { dev: s.st_dev, ino: s.st_ino });
    let mut why = Errno::NOENT;
    for r in roots {
        match r.open(asked, &file) {
            Ok(fd) => return Ok(fd),
            Err(Errno::NOENT) => {}
            Err(e) => why = e,
        }
    }
    Err(why)
}

struct Root {
    prefix: Vec<u8>,
    sub: Option<Vec<u8>>,
    dir: OwnedFd,
}

impl Root {
    fn of(arg: &OsStr) -> std::io::Result<Root> {
        let mut parts = arg.as_bytes().splitn(3, |c| *c == b'=');
        let prefix = parts.next().unwrap_or_default();
        let dir = parts.next().unwrap_or(prefix);
        let flags = OFlags::PATH | OFlags::DIRECTORY | OFlags::CLOEXEC;
        Ok(Root { prefix: prefix.to_vec(), sub: parts.next().map(<[u8]>::to_vec), dir: fs::open(OsStr::from_bytes(dir), flags, Mode::empty())? })
    }

    /// PATH below this root's directory; none: it is not below its prefix.
    fn below(&self, path: &[u8]) -> Option<PathBuf> {
        let rest = path.strip_prefix(&self.prefix[..])?.strip_prefix(b"/").filter(|r| !r.is_empty())?;
        let below = match &self.sub {
            None => rest.to_vec(),
            Some(sub) => {
                let (first, last) = rest.split_at(rest.iter().position(|c| *c == b'/')?);
                [first, b"/", sub, last].concat()
            }
        };
        Some(PathBuf::from(OsStr::from_bytes(&below)))
    }

    fn open(&self, asked: &Asked, file: &LowerFile) -> std::result::Result<OwnedFd, Errno> {
        let below = self.below(&asked.path).ok_or(Errno::NOENT)?;
        // (NONBLOCK: no waiting for a pipe's other end, one loop serves all; openat2 takes neither with O_PATH, which waits for nothing)
        let how = if asked.names { OFlags::PATH } else { OFlags::RDONLY | OFlags::NOCTTY | OFlags::NONBLOCK };
        let fd = fs::openat2(&self.dir, &below, how | OFlags::CLOEXEC | OFlags::NOFOLLOW, Mode::empty(), ResolveFlags::BENEATH | ResolveFlags::NO_MAGICLINKS)?;
        let (s, v) = (fs::fstat(&fd)?, fs::fstatvfs(&fd)?);
        if (LowerFile { dev: s.st_dev, ino: s.st_ino }) != *file || FileType::from_raw_mode(s.st_mode) != FileType::RegularFile {
            return Err(Errno::XDEV);
        }
        if !v.f_flag.contains(StatVfsMountFlags::RDONLY) {
            return Err(Errno::PERM); // a writable view would hand on what the owner's does
        }
        if !asked.names {
            fs::fcntl_setfl(&fd, OFlags::empty())?; // as the owner opened it
        }
        Ok(fd)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn asked(flags: u32, path: &[u8], owner: Option<OwnedFd>) -> std::result::Result<Asked, Errno> {
        Asked::read(&[&flags.to_ne_bytes()[..], path].concat(), owner.into_iter().collect())
    }
    fn root(arg: &str) -> Root {
        Root::of(OsStr::new(arg)).unwrap()
    }

    #[test]
    fn names() {
        let below = |r: &Root, p: &str| r.below(p.as_bytes()).map(|p| p.to_str().unwrap().to_owned());
        let (plain, ce) = (root("/usr"), root("/data/data=/usr=ce"));
        assert_eq!(below(&plain, "/usr/a/b").as_deref(), Some("a/b"));
        assert_eq!(below(&ce, "/data/data/org.x/files/f").as_deref(), Some("org.x/ce/files/f"));
        for p in ["/usr", "/usr/", "/usrx/a", "usr/a", ""] {
            assert_eq!(below(&plain, p), None, "{p}");
        }
        assert_eq!(below(&ce, "/data/data/org.x"), None);
        assert!(Root::of(OsStr::new("/none/such")).is_err());
    }

    #[test]
    fn messages() {
        let null = || Some(fs::open("/dev/null", OFlags::RDONLY, Mode::empty()).unwrap());
        assert!(asked(0, b"/a", null()).is_ok_and(|a| !a.names) && asked(OFlags::PATH.bits(), b"/a", null()).is_ok_and(|a| a.names));
        assert!(asked(0, b"/a", None).is_err() && asked(0, b"", null()).is_err() && asked(0, b"/a\0b", null()).is_err());
        assert!(asked(OFlags::RDWR.bits(), b"/a", null()).is_err() && Asked::read(b"abc", null().into_iter().collect()).is_err());
    }

    #[test]
    fn only_the_same_file_and_read_only() {
        let at = std::env::temp_dir().join(format!("ahl-reader-{}", std::process::id()));
        std::fs::create_dir(&at).unwrap();
        let (one, two) = (at.join("one"), at.join("two"));
        std::fs::write(&one, "1").unwrap();
        std::fs::write(&two, "2").unwrap();
        std::os::unix::fs::symlink("one", at.join("link")).unwrap();
        let roots = [root(at.to_str().unwrap())];
        let try_open = |path: &Path, flags: OFlags| {
            let owner = std::fs::File::open(&one).unwrap().into();
            open(&roots, &asked(flags.bits(), path.as_os_str().as_bytes(), Some(owner)).unwrap()).unwrap_err()
        };
        // (this view can be written: refused, but found)
        assert_eq!(try_open(&one, OFlags::empty()), Errno::PERM);
        assert_eq!(try_open(&one, OFlags::PATH), Errno::PERM);
        assert_eq!(try_open(&two, OFlags::empty()), Errno::XDEV);
        assert_eq!(try_open(&at.join("link"), OFlags::empty()), Errno::LOOP);
        assert_eq!(try_open(&at.join("../x"), OFlags::empty()), Errno::XDEV);
        assert_eq!(try_open(&at.join("none"), OFlags::empty()), Errno::NOENT);
        std::fs::remove_dir_all(at).unwrap();
    }
}
