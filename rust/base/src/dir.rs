//! Directories held by their descriptor. What an app or the Android world can change is looked at and changed only through one, a name after
//! the other and never through a symbolic link, so that nothing it does before or meanwhile leads the start elsewhere.

use crate::{About, Result};
use rustix::fs::{self, AtFlags, FileType, Mode, OFlags, ResolveFlags};
use rustix::io::Errno;
use std::ffi::{CString, OsStr, OsString};
use std::fs::File;
use std::io::{Read, Write};
use std::os::fd::{AsFd, AsRawFd, BorrowedFd, OwnedFd};
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::path::{Path, PathBuf};

pub struct Dir {
    fd: OwnedFd,
    /// where it was opened: for messages and for bwrap
    pub path: PathBuf,
}

const OPEN: OFlags = OFlags::PATH.union(OFlags::DIRECTORY).union(OFlags::CLOEXEC);
const LIST: OFlags = OFlags::RDONLY.union(OFlags::DIRECTORY).union(OFlags::NOFOLLOW).union(OFlags::CLOEXEC);
/// (a pipe in a file's place does not hold it up)
const FILE: OFlags = OFlags::NONBLOCK.union(OFlags::NOCTTY).union(OFlags::CLOEXEC);
const WITHIN: ResolveFlags = ResolveFlags::BENEATH.union(ResolveFlags::NO_SYMLINKS).union(ResolveFlags::NO_MAGICLINKS);
/// As deep as directories are held open while they are removed.
const DEEP: usize = 64;

impl Dir {
    /// PATH, where a tree begins that is AHL's: whoever may change the tree cannot change the way to it, whose links are the user's. Made with the directories
    /// above it where it is missing (as the umask says). What is below has no other way than from here.
    pub fn top(path: &Path) -> Result<Dir> {
        std::fs::create_dir_all(path).about(path.display())?;
        let fd = fs::open(path, OPEN, Mode::empty()).about(path.display())?;
        Ok(Dir { fd, path: path.into() })
    }

    fn open(&self, name: &Path) -> rustix::io::Result<Dir> {
        let fd = fs::openat2(&self.fd, name, OPEN, Mode::empty(), WITHIN)?;
        Ok(Dir { fd, path: self.path.join(name) })
    }

    /// The plain file NAME (a path below this one); none: it is not there, or it is something else.
    fn plain(&self, name: &str, how: OFlags) -> rustix::io::Result<Option<File>> {
        match fs::openat2(&self.fd, name, how | FILE, if how.contains(OFlags::CREATE) { Mode::from_raw_mode(0o666) } else { Mode::empty() }, WITHIN) {
            Ok(f) => Ok(Some(File::from(f)).filter(|f| f.metadata().is_ok_and(|m| m.is_file()))),
            Err(Errno::NOENT | Errno::LOOP | Errno::NOTDIR | Errno::ISDIR | Errno::NXIO) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// The content of the plain file NAME (a path below this one), whatever else is there by that name or as a link on the way is none; LIMIT bytes at most.
    pub fn read(&self, name: &str, limit: u64) -> Option<Vec<u8>> {
        let mut all = vec![];
        self.plain(name, OFlags::RDONLY).ok()??.take(limit + 1).read_to_end(&mut all).ok()?;
        (all.len() as u64 <= limit).then_some(all)
    }

    /// The last LIMIT bytes of the plain file NAME.
    pub fn end_of(&self, name: &str, limit: u64) -> Option<Vec<u8>> {
        use std::io::Seek;
        let mut file = self.plain(name, OFlags::RDONLY).ok()??;
        let from = file.metadata().ok()?.len().saturating_sub(limit);
        file.seek(std::io::SeekFrom::Start(from)).ok()?;
        let mut all = vec![];
        file.take(limit).read_to_end(&mut all).ok()?;
        Some(all)
    }

    /// The plain file NAME of this directory to lock; made where it is not there, and what else has its name goes.
    pub fn lockable(&self, name: &str) -> Result<File> {
        let about = || self.path.join(name).display().to_string();
        for _ in 0..3 {
            if let Some(f) = self.plain(name, OFlags::RDWR | OFlags::CREATE).about(about())? {
                return Ok(f);
            }
            self.remove(name)?;
        }
        Err(Errno::LOOP).about(about())
    }

    /// The plain file NAME of this directory, new and empty, whatever was there by that name.
    pub fn create(&self, name: &str) -> Result<File> {
        self.remove(name)?;
        let flags = OFlags::RDWR | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::APPEND | OFlags::CLOEXEC;
        fs::openat(&self.fd, name, flags, Mode::from_raw_mode(0o666)).map(File::from).about(self.path.join(name).display())
    }

    /// The plain file NAME of this directory with CONTENT, at once: whoever reads it has this one or the one before, whose mode it keeps.
    pub fn put(&self, name: &str, content: &[u8]) -> Result<()> {
        let new = format!("{name}.new");
        let mut file = self.create(&new)?;
        let before = self.stat(name.as_ref()).map(|s| (FileType::from_raw_mode(s.st_mode), s.st_mode & 0o777));
        if let Some((FileType::RegularFile, mode)) = before {
            fs::fchmod(&file, Mode::from_raw_mode(mode)).about(self.path.join(&new).display())?;
        }
        file.write_all(content).about(self.path.join(&new).display())?;
        if before.is_some_and(|b| b.0 == FileType::Directory) {
            self.remove(name)?;
        }
        self.rename(&new, self, name)
    }

    /// All that was written in this directory's file system is on the disk.
    pub fn sync(&self) -> Result<()> {
        File::open(self.held()).and_then(|d| Ok(fs::syncfs(d)?)).about(self.path.display())
    }

    /// The directory NAME of this one, which is AHL's: made where it is missing, and what else has its name (no AHL makes a link there) goes.
    pub fn own(&self, name: &str, mode: u32) -> Result<Dir> {
        if self.kind(name)?.is_some_and(|k| k != FileType::Directory) {
            self.remove(name)?;
        }
        self.make(name, mode)
    }

    /// The names in this directory, each with what it is (a link itself).
    pub fn names(&self) -> Result<Vec<(OsString, FileType)>> {
        let list = fs::openat(&self.fd, ".", LIST, Mode::empty()).about(self.path.display())?;
        let mut all = vec![];
        for e in fs::Dir::new(list).about(self.path.display())? {
            let e = e.about(self.path.display())?;
            let name = OsStr::from_bytes(e.file_name().to_bytes());
            if name == "." || name == ".." {
                continue;
            }
            let kind = match e.file_type() {
                FileType::Unknown => match fs::statat(&self.fd, name, AtFlags::SYMLINK_NOFOLLOW) {
                    Ok(s) => FileType::from_raw_mode(s.st_mode),
                    Err(_) => continue, // (it went meanwhile)
                },
                kind => kind,
            };
            all.push((name.into(), kind));
        }
        Ok(all)
    }

    /// By which others reach this very directory (an inotify watch, a program's argument), as long as it is held.
    pub fn held(&self) -> PathBuf {
        held(&self.fd)
    }

    /// The socket NAME (a path below this one), held: held(it) is the path to connect to. None: it is not there, or something else is.
    pub fn socket(&self, name: &str) -> Option<OwnedFd> {
        let s = fs::openat2(&self.fd, name, OFlags::PATH | OFlags::CLOEXEC, Mode::empty(), WITHIN).ok()?;
        let is = fs::fstat(&s).is_ok_and(|s| FileType::from_raw_mode(s.st_mode) == FileType::Socket);
        is.then_some(s)
    }

    /// What identifies NAME, itself where it is a link.
    pub fn stat(&self, name: &OsStr) -> Option<fs::Stat> {
        fs::statat(&self.fd, name, AtFlags::SYMLINK_NOFOLLOW).ok()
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

    /// NAME of this directory goes where it is empty, else it gets a name of its own, NAME.earlier-N.
    pub fn put_aside(&self, name: &str) -> Result<()> {
        let about = || self.path.join(name).display().to_string();
        match fs::unlinkat(&self.fd, name, AtFlags::REMOVEDIR) {
            Ok(()) | Err(Errno::NOENT) => return Ok(()),
            Err(Errno::NOTEMPTY | Errno::EXIST | Errno::NOTDIR) => {}
            Err(e) => return Err(e).about(about()),
        }
        let mut n = 1u32;
        loop {
            match fs::renameat_with(&self.fd, name, &self.fd, format!("{name}.earlier-{n}"), fs::RenameFlags::NOREPLACE) {
                Err(Errno::EXIST) => n += 1,
                done => return done.about(about()),
            }
        }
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

    /// Removes NAME, a name of this directory, with all that is in it, where it is; nothing beyond a mount point. What cannot go stays and the rest goes: the
    /// first error is returned.
    pub fn remove(&self, name: impl AsRef<OsStr>) -> Result<()> {
        let name = name.as_ref();
        remove(self.fd.as_fd(), name).about(self.path.join(name).display())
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
        self.names()?.iter().try_for_each(|(name, kind)| f(self, Path::new(name), *kind))
    }
}

/// The path of what FD holds, for this process and those that inherit it.
pub fn held(fd: &impl AsRawFd) -> PathBuf {
    format!("/proc/self/fd/{}", fd.as_raw_fd()).into()
}

struct Open {
    name: OsString,
    dir: OwnedFd,
    rest: Vec<OsString>,
}

/// Dir::remove. Names are bytes; however deep the tree is, DEEP descriptors are enough: what is below goes up into the first directory and waits there.
fn remove(at: BorrowedFd, name: &OsStr) -> rustix::io::Result<()> {
    let (mut failed, mut moved) = (Ok(()), 0u32);
    let mut all: Vec<Open> = vec![];
    all.extend(opened(at, name)?);
    while let Some(last) = all.last_mut() {
        let done = match last.rest.pop() {
            Some(n) if all.len() < DEEP => opened(all[all.len() - 1].dir.as_fd(), &n).map(|o| all.extend(o)),
            Some(n) => to_first(&mut all, &n, &mut moved),
            None => match all.pop() {
                Some(o) => fs::unlinkat(all.last().map_or(at, |up| up.dir.as_fd()), &o.name, AtFlags::REMOVEDIR),
                None => Ok(()),
            },
        };
        failed = failed.and(done);
    }
    failed
}

/// NAME goes, or is a directory: opened, for its owner may have closed it.
fn opened(at: BorrowedFd, name: &OsStr) -> rustix::io::Result<Option<Open>> {
    let s = match fs::statat(at, name, AtFlags::SYMLINK_NOFOLLOW) {
        Err(Errno::NOENT) => return Ok(None),
        s => s?,
    };
    if FileType::from_raw_mode(s.st_mode) != FileType::Directory {
        return fs::unlinkat(at, name, AtFlags::empty()).map(|()| None);
    }
    let held_ = fs::openat2(at, name, OPEN | OFlags::NOFOLLOW, Mode::empty(), WITHIN | ResolveFlags::NO_XDEV)?;
    if s.st_mode & 0o700 != 0o700 {
        fs::chmod(held(&held_), Mode::from_raw_mode(s.st_mode & 0o7777 | 0o700))?;
    }
    let dir = fs::openat(&held_, ".", LIST, Mode::empty())?;
    let mut rest = vec![];
    for e in fs::Dir::read_from(&dir)? {
        let n: CString = e?.file_name().into();
        if n.as_bytes() != b"." && n.as_bytes() != b".." {
            rest.push(OsString::from_vec(n.into_bytes()));
        }
    }
    Ok(Some(Open { name: name.into(), dir, rest }))
}

fn to_first(all: &mut [Open], name: &OsStr, moved: &mut u32) -> rustix::io::Result<()> {
    let [first, .., last] = all else { return Err(Errno::INVAL) };
    match fs::unlinkat(&last.dir, name, AtFlags::empty()) {
        Err(Errno::ISDIR | Errno::PERM) => {}
        gone => return gone,
    }
    if let Ok(d) = fs::openat2(&last.dir, name, OPEN | OFlags::NOFOLLOW, Mode::empty(), WITHIN | ResolveFlags::NO_XDEV) {
        fs::chmod(held(&d), Mode::from_raw_mode(0o700))?; // (one that is closed is not moved)
    }
    loop {
        *moved += 1;
        let to = OsString::from(format!(".removed-{moved}"));
        match fs::renameat_with(&last.dir, name, &first.dir, &to, fs::RenameFlags::NOREPLACE) {
            Err(Errno::EXIST) => {}
            done => {
                done?;
                first.rest.push(to);
                return Ok(());
            }
        }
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
        let d = Dir::top(&at.join("root")).unwrap();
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

    /// Whatever has the name of a file or a directory of AHL's, nothing beyond it changes.
    #[test]
    fn what_has_the_place_of_a_file() {
        let at = std::env::temp_dir().join(format!("ahl-places-{}", std::process::id()));
        let d = Dir::top(&at.join("root")).unwrap();
        let other = at.join("other");
        std::fs::create_dir(&other).unwrap();
        std::fs::write(other.join("file"), "mine").unwrap();
        let places: [&dyn Fn(); 5] = [
            &|| d.link("../other/file", "x").unwrap(),
            &|| d.link("../other", "x").unwrap(),
            &|| d.link("../other/new", "x").unwrap(),
            &|| fs::mknodat(&d.fd, "x", FileType::Fifo, Mode::from_raw_mode(0o600), 0).unwrap(),
            &|| std::fs::create_dir_all(at.join("root/x/y")).unwrap(),
        ];
        for (i, place) in places.iter().enumerate() {
            let make = |what: &dyn Fn()| {
                d.remove("x").unwrap();
                place();
                what();
                assert_eq!(std::fs::read(other.join("file")).unwrap(), b"mine", "{i}");
                assert_eq!(std::fs::read_dir(&other).unwrap().count(), 1, "{i}");
            };
            make(&|| assert!(d.read("x", 9).is_none() && d.end_of("x", 9).is_none() && d.socket("x").is_none(), "{i}"));
            make(&|| {
                d.put("x", b"new").unwrap();
                assert_eq!(d.read("x", 3).unwrap(), b"new");
            });
            make(&|| d.create("x").unwrap().write_all(b"a").unwrap());
            make(&|| drop(d.lockable("x").unwrap()));
            make(&|| {
                d.own("x", 0o700).unwrap().put("in", b"").unwrap();
                assert!(d.read("x/in", 0).is_some());
            });
        }
        assert!(d.read("x/in", 0).is_some() && d.names().unwrap() == [("x".into(), FileType::Directory)]);
        d.put("long", b"abcdef").unwrap();
        assert_eq!((d.read("long", 5), d.end_of("long", 2).unwrap()), (None, b"ef".to_vec()));
        std::fs::remove_dir_all(at).unwrap();
    }

    /// Names that are no UTF-8, directories closed to their owner, and more of them in each other than there are descriptors.
    #[test]
    fn all_of_a_tree_goes() {
        let at = std::env::temp_dir().join(format!("ahl-tree-{}", std::process::id()));
        let d = Dir::top(&at).unwrap();
        let odd = OsStr::from_bytes(b"\xff\xfe");
        let mut deep = d.make("a", 0o777).unwrap();
        std::fs::write(at.join("a").join(odd), "").unwrap();
        for i in 0..900 {
            deep = deep.make(if i % 7 == 0 { ".removed-1" } else { "d" }, 0o777).unwrap();
            if i % 100 == 0 {
                deep.create("f").unwrap();
                deep.link("/", "l").unwrap();
            }
        }
        d.make("a/closed/in", 0o777).unwrap();
        d.below("a/closed").unwrap().unwrap().chmod(0).unwrap();
        d.create("b").unwrap();
        let before = std::fs::read_dir("/proc/self/fd").unwrap().count();
        d.remove("a").unwrap();
        assert!(std::fs::read_dir("/proc/self/fd").unwrap().count() <= before);
        d.remove(odd).unwrap();
        assert_eq!(d.names().unwrap(), [("b".into(), FileType::RegularFile)]);
        std::fs::remove_dir_all(at).unwrap();
    }
}
