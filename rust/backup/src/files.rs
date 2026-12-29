//! Files by their directory's descriptor and one name, never through a link: an app may have made both.

use base::{About, Result};
use rustix::fs::{self, AtFlags, FileType, Mode, OFlags, SeekFrom, Stat, Timespec, Timestamps};
use rustix::io::Errno;
use std::ffi::{CStr, CString};
use std::os::fd::{AsFd, OwnedFd};

use crate::tar::{Content, Time, MOST_PIECES};

pub type Io<T> = rustix::io::Result<T>;

const DIRECTORY: OFlags = OFlags::RDONLY.union(OFlags::DIRECTORY).union(OFlags::NOFOLLOW).union(OFlags::CLOEXEC);

/// How deep an app's directories may be: each is held open.
pub fn many_open() {
    use rustix::process::{getrlimit, setrlimit, Resource, Rlimit};
    let r = getrlimit(Resource::Nofile);
    let _ = setrlimit(Resource::Nofile, Rlimit { current: r.maximum, maximum: r.maximum });
}

pub fn top(path: &std::path::Path) -> Result<OwnedFd> {
    fs::open(path, DIRECTORY - OFlags::NOFOLLOW, Mode::empty()).about(path.display())
}

pub fn directory(at: impl AsFd, name: &[u8]) -> Io<OwnedFd> {
    fs::openat(at, name, DIRECTORY, Mode::empty())
}

pub fn look(at: impl AsFd, name: &[u8]) -> Io<Stat> {
    fs::statat(at, name, AtFlags::SYMLINK_NOFOLLOW)
}

pub fn kind(s: &Stat) -> FileType {
    FileType::from_raw_mode(s.st_mode)
}

pub fn time(s: &Stat) -> Time {
    Time { seconds: s.st_mtime, nanos: s.st_mtime_nsec as u32 }
}

/// The names in DIR, in their order.
pub fn names(dir: impl AsFd) -> Io<Vec<CString>> {
    let mut all = Vec::new();
    for e in fs::Dir::read_from(dir)? {
        let e = e?;
        let name: &CStr = e.file_name();
        if name != c"." && name != c".." {
            all.push(name.to_owned());
        }
    }
    all.sort();
    Ok(all)
}

pub fn read(at: impl AsFd, name: &[u8]) -> Io<OwnedFd> {
    // (no waiting for the writer of a pipe that took the file's place)
    fs::openat(at, name, OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC, Mode::empty())
}

/// A new file, for its owner alone.
pub fn create(at: impl AsFd, name: &[u8]) -> Io<OwnedFd> {
    fs::openat(at, name, OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC, Mode::from_raw_mode(0o600))
}

pub fn times(t: Time) -> Timestamps {
    let t = Timespec { tv_sec: t.seconds, tv_nsec: t.nanos.into() };
    Timestamps { last_access: t, last_modification: t }
}

/// What the file has where; as a whole where its file system knows no holes.
pub fn content(file: impl AsFd, s: &Stat) -> Io<Content> {
    let size = s.st_size as u64;
    if s.st_blocks as u64 * 512 >= size {
        return Ok(Content::whole(size));
    }
    let (mut pieces, mut at) = (Vec::new(), 0);
    while at < size {
        let from = match fs::seek(&file, SeekFrom::Data(at)) {
            Err(Errno::NXIO) => break, // (a hole up to the end)
            Err(Errno::INVAL) => return Ok(Content::whole(size)),
            from => from?.min(size),
        };
        let to = fs::seek(&file, SeekFrom::Hole(from))?.min(size);
        if to > from {
            pieces.push((from, to - from));
        }
        if to <= at || pieces.len() > MOST_PIECES {
            return Ok(Content::whole(size));
        }
        at = to;
    }
    Ok(Content { size, pieces })
}

/// Reads all of BUFFER from the file's place AT.
pub fn read_at(file: impl AsFd, mut buffer: &mut [u8], mut at: u64) -> Io<()> {
    while !buffer.is_empty() {
        match rustix::io::pread(&file, &mut *buffer, at) {
            Ok(0) => return Err(Errno::IO), // (it became shorter)
            Ok(n) => (buffer, at) = (&mut buffer[n..], at + n as u64),
            Err(Errno::INTR) => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

pub fn write_at(file: impl AsFd, mut data: &[u8], mut at: u64) -> Io<()> {
    while !data.is_empty() {
        match rustix::io::pwrite(&file, data, at) {
            Ok(n) => (data, at) = (&data[n..], at + n as u64),
            Err(Errno::INTR) => {}
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// Removes NAME with all below it; nothing of another file system. As its owner alone: a directory may be closed to it.
pub fn remove(at: &OwnedFd, name: &[u8]) -> Io<()> {
    struct Open {
        name: Vec<u8>,
        dir: OwnedFd,
        rest: std::vec::IntoIter<CString>,
    }
    let device = fs::fstat(at)?.st_dev;
    let open = |at: &OwnedFd, name: &[u8]| -> Io<Option<Open>> {
        let s = match look(at, name) {
            Err(Errno::NOENT) => return Ok(None),
            s => s?,
        };
        if kind(&s) != FileType::Directory {
            return fs::unlinkat(at, name, AtFlags::empty()).map(|()| None);
        }
        if s.st_dev != device {
            return Err(Errno::XDEV);
        }
        if s.st_mode & 0o700 != 0o700 {
            use std::os::fd::AsRawFd;
            let held = fs::openat(at, name, OFlags::PATH | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC, Mode::empty())?;
            fs::chmod(format!("/proc/self/fd/{}", held.as_raw_fd()), Mode::from_raw_mode(0o700))?;
        }
        let dir = directory(at, name)?;
        let rest = names(&dir)?.into_iter();
        Ok(Some(Open { name: name.into(), dir, rest }))
    };
    let mut all = Vec::from_iter(open(at, name)?);
    while let Some(last) = all.last_mut() {
        if let Some(n) = last.rest.next() {
            let below = open(&last.dir, n.as_bytes())?;
            all.extend(below);
        } else if let Some(done) = all.pop() {
            fs::unlinkat(all.last().map_or(at, |o| &o.dir), &done.name[..], AtFlags::REMOVEDIR)?;
        }
    }
    Ok(())
}
