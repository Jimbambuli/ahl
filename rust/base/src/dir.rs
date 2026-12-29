//! Directories held by their descriptor. What an app can change is looked at and changed only through one, a name after the other and
//! never through a symbolic link, so that nothing the app does meanwhile leads the start elsewhere.

use crate::{About, Result};
use rustix::fs::{self, AtFlags, FileType, Mode, OFlags, ResolveFlags};
use rustix::io::Errno;
use std::ffi::OsStr;
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

pub struct Dir {
    fd: OwnedFd,
    /// where it was opened: for messages and for bwrap
    pub path: PathBuf,
}

const OPEN: OFlags = OFlags::PATH.union(OFlags::DIRECTORY).union(OFlags::CLOEXEC);

impl Dir {
    /// PATH, one of AHL's own, made with the directories above it where it is missing (as the umask says).
    pub fn at(path: &Path) -> Result<Dir> {
        std::fs::create_dir_all(path).about(path.display())?;
        let fd = fs::open(path, OPEN, Mode::empty()).about(path.display())?;
        Ok(Dir { fd, path: path.into() })
    }

    fn open(&self, name: &Path) -> rustix::io::Result<Dir> {
        let how = ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS;
        let fd = fs::openat2(&self.fd, name, OPEN, Mode::empty(), how)?;
        Ok(Dir { fd, path: self.path.join(name) })
    }

    /// The content of the plain file NAME (a path below this one), whatever else is there by that name or as a link on the way is none; LIMIT bytes at most.
    pub fn read(&self, name: &str, limit: u64) -> Option<Vec<u8>> {
        use std::io::Read;
        let how = ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS;
        let flags = OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOCTTY | OFlags::CLOEXEC; // (a pipe in its place does not hold it up)
        let file = std::fs::File::from(fs::openat2(&self.fd, name, flags, Mode::empty(), how).ok()?);
        if !file.metadata().ok()?.is_file() {
            return None;
        }
        let mut all = vec![];
        file.take(limit + 1).read_to_end(&mut all).ok()?;
        (all.len() as u64 <= limit).then_some(all)
    }

    /// The directory NAME (a path below this one), none where there is none; a link in its place or on the way is an error.
    pub fn below(&self, name: &str) -> Result<Option<Dir>> {
        match self.open(Path::new(name)) {
            Err(Errno::NOENT) => Ok(None),
            d => d.map(Some).about(self.path.join(name).display()),
        }
    }

    /// The directory NAME (a path below this one), each missing one made with MODE less the umask.
    pub fn make(&self, name: &str, mode: u32) -> Result<Dir> {
        let mut dir: Option<Dir> = None;
        for n in name.split('/') {
            let above = dir.as_ref().unwrap_or(self);
            match fs::mkdirat(&above.fd, n, Mode::from_raw_mode(mode)) {
                Ok(()) | Err(Errno::EXIST) => {}
                Err(e) => return Err(e).about(above.path.join(n).display()),
            }
            let next = above.open(Path::new(n)).about(above.path.join(n).display())?;
            dir = Some(next);
        }
        dir.ok_or(Errno::INVAL).about(self.path.display())
    }

    /// What NAME is, itself where it is a link; none where it or a directory above it is missing.
    pub fn kind(&self, name: &str) -> Result<Option<FileType>> {
        let (above, last) = match name.rsplit_once('/') {
            Some((up, last)) => (Some(self.open(Path::new(up))), last),
            None => (None, name),
        };
        let above = match above {
            Some(Ok(d)) => Some(d),
            Some(Err(Errno::NOENT | Errno::NOTDIR)) => return Ok(None),
            Some(Err(e)) => return Err(e).about(self.path.join(name).display()),
            None => None,
        };
        match fs::statat(&above.as_ref().unwrap_or(self).fd, last, AtFlags::SYMLINK_NOFOLLOW) {
            Ok(s) => Ok(Some(FileType::from_raw_mode(s.st_mode))),
            Err(Errno::NOENT) => Ok(None),
            Err(e) => Err(e).about(self.path.join(name).display()),
        }
    }

    pub fn is_link(&self, name: &str) -> Result<bool> {
        Ok(self.kind(name)? == Some(FileType::Symlink))
    }

    /// Removes NAME where it is a symbolic link.
    pub fn no_link(&self, name: &str) -> Result<()> {
        if !self.is_link(name)? {
            return Ok(());
        }
        let (above, last) = self.above(name)?;
        fs::unlinkat(&above.as_ref().unwrap_or(self).fd, last, AtFlags::empty()).about(self.path.join(name).display())
    }

    /// Makes NAME a symbolic link to TARGET.
    pub fn link(&self, target: &str, name: &str) -> Result<()> {
        let (above, last) = self.above(name)?;
        fs::symlinkat(target, &above.as_ref().unwrap_or(self).fd, last).about(self.path.join(name).display())
    }

    /// Renames FROM to TO of the directory TARGET; an empty directory there is replaced.
    pub fn rename(&self, from: &str, target: &Dir, to: &str) -> Result<()> {
        let (above, last) = self.above(from)?;
        fs::renameat(&above.as_ref().unwrap_or(self).fd, last, &target.fd, to).about(self.path.join(from).display())
    }

    fn above<'a>(&self, name: &'a str) -> Result<(Option<Dir>, &'a str)> {
        match name.rsplit_once('/') {
            Some((up, last)) => Ok((Some(self.open(Path::new(up)).about(self.path.join(up).display())?), last)),
            None => Ok((None, name)),
        }
    }

    pub fn chmod(&self, mode: u32) -> Result<()> {
        // (by /proc: a descriptor of O_PATH takes no fchmod, and one to read needs the right the mode may lack)
        fs::chmod(format!("/proc/self/fd/{}", self.fd.as_raw_fd()), Mode::from_raw_mode(mode)).about(self.path.display())
    }

    pub fn mode(&self) -> Result<u32> {
        Ok(fs::fstat(&self.fd).about(self.path.display())?.st_mode & 0o7777)
    }

    /// Makes the empty file NAME, or sets its time.
    pub fn touch(&self, name: &str) -> Result<()> {
        let flags = OFlags::WRONLY | OFlags::CREATE | OFlags::NOFOLLOW | OFlags::CLOEXEC;
        let about = || self.path.join(name);
        let f = fs::openat(&self.fd, name, flags, Mode::from_raw_mode(0o666)).about(about().display())?;
        std::fs::File::from(f).set_modified(std::time::SystemTime::now()).about(about().display())
    }

    /// Removes NAME with all that is in it, where it is; nothing beyond a mount point.
    pub fn remove(&self, name: &str) -> Result<()> {
        let about = || self.path.join(name).display().to_string();
        let kind = match fs::statat(&self.fd, name, AtFlags::SYMLINK_NOFOLLOW) {
            Ok(s) => FileType::from_raw_mode(s.st_mode),
            Err(Errno::NOENT) => return Ok(()),
            Err(e) => return Err(e).about(about()),
        };
        if kind != FileType::Directory {
            return fs::unlinkat(&self.fd, name, AtFlags::empty()).about(about());
        }
        let how = ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_XDEV;
        let fd = fs::openat2(&self.fd, name, OPEN, Mode::empty(), how).about(about())?;
        let dir = Dir { fd, path: self.path.join(name) };
        let mode = dir.mode()?;
        if mode & 0o700 != 0o700 {
            dir.chmod(mode | 0o700)?;
        }
        dir.each(&mut |d, n, _| d.remove(n.to_str().ok_or(Errno::ILSEQ).about(d.path.join(n).display())?))?;
        fs::unlinkat(&self.fd, name, AtFlags::REMOVEDIR).about(about())
    }

    /// Removes what is no file and no directory (links, pipes, sockets) in every directory below this one.
    pub fn remove_special_below(&self) -> Result<()> {
        self.each(&mut |dir, name, kind| {
            if kind == FileType::Directory {
                dir.open(name).about(dir.path.join(name).display())?.remove_special()
            } else {
                Ok(())
            }
        })
    }

    fn remove_special(&self) -> Result<()> {
        self.each(&mut |dir, name, kind| match kind {
            FileType::Directory => dir.open(name).about(dir.path.join(name).display())?.remove_special(),
            FileType::Symlink | FileType::Fifo | FileType::Socket => fs::unlinkat(&dir.fd, name, AtFlags::empty()).about(dir.path.join(name).display()),
            _ => Ok(()),
        })
    }

    fn each(&self, f: &mut dyn FnMut(&Dir, &Path, FileType) -> Result<()>) -> Result<()> {
        let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC;
        let list = fs::openat(&self.fd, ".", flags, Mode::empty()).about(self.path.display())?;
        for e in fs::Dir::new(list).about(self.path.display())? {
            let e = e.about(self.path.display())?;
            let name = Path::new(OsStr::from_bytes(e.file_name().to_bytes()));
            if name == Path::new(".") || name == Path::new("..") {
                continue;
            }
            let mut kind = e.file_type();
            if kind == FileType::Unknown {
                let s = fs::statat(&self.fd, name, AtFlags::SYMLINK_NOFOLLOW).about(self.path.join(name).display())?;
                kind = FileType::from_raw_mode(s.st_mode);
            }
            f(self, name, kind)?;
        }
        Ok(())
    }
}

impl From<Dir> for OwnedFd {
    fn from(d: Dir) -> OwnedFd {
        d.fd
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_leads_nowhere() {
        let at = std::env::temp_dir().join(format!("ahl-dir-{}", std::process::id()));
        let d = Dir::at(&at.join("root")).unwrap();
        std::fs::create_dir(at.join("other")).unwrap();
        d.link("../other", "a").unwrap();
        d.link("/", "b").unwrap();
        for name in ["a/x", "a", "b/tmp/x"] {
            assert!(d.make(name, 0o777).is_err(), "{name}");
        }
        assert!(d.kind("a/x").is_err() && d.touch("a").is_err() && !at.join("other/x").exists());
        assert!(d.below("a").is_err() && d.below("none").unwrap().is_none());
        assert!(d.is_link("a").unwrap() && !d.is_link("none/there").unwrap());
        d.no_link("a").unwrap();
        d.make("a/x/y", 0o777).unwrap();
        d.link("/", "a/x/y/link").unwrap();
        d.link("/", "a/link").unwrap();
        d.remove_special_below().unwrap();
        assert!(d.make("a/closed", 0).is_ok() && std::fs::write(at.join("other/file"), "").is_ok());
        d.link("../../other", "a/x/out").unwrap();
        assert!(d.kind("a/x/y/link").unwrap().is_none() && d.kind("a/link").unwrap().is_none() && d.is_link("b").unwrap());
        d.remove("a").unwrap();
        d.remove("a").unwrap();
        assert!(d.kind("a").unwrap().is_none() && at.join("other/file").exists());
        std::fs::remove_dir_all(at).unwrap();
    }
}
