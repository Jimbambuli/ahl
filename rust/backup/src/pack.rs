//! The data directory into the file. In the sandbox of lib.rs, where the directory can only be read.

use crate::files;
use crate::rules;
use crate::tar::{Entry, Kind, Writer};
use base::{About, Failed, Result};
use rustix::fs::{FileType, Stat};
use std::collections::{HashMap, HashSet};
use std::ffi::CString;
use std::io::Write;
use std::os::fd::{AsFd, OwnedFd};
use std::path::Path;

/// ABOUT, the first entry's text, and PARTS of the directory AT, which has the paths HOMES outside: how large the file is.
pub fn pack(to: Option<impl Write>, at: &Path, homes: &[&[u8]], about: &[u8], parts: &[String]) -> Result<u64> {
    files::many_open();
    let top = files::top(at)?;
    let mut p = Pack { to: Writer::new(to), homes, emptied: caches(&top)?, linked: HashMap::new() };
    let now = std::time::UNIX_EPOCH.elapsed().map_or(0, |t| t.as_secs() as i64);
    let time = crate::tar::Time { seconds: now, nanos: 0 };
    p.to.entry(&Entry { path: crate::ABOUT.into(), mode: 0o600, time, kind: Kind::File(crate::tar::Content::whole(about.len() as u64)) })?;
    p.to.data(about)?;
    p.to.end_data()?;
    for part in parts {
        let (up, name) = part.rsplit_once('/').map_or((None, &part[..]), |(up, name)| (Some(up), name));
        let above = up.map(|u| files::directory(&top, u.as_bytes()).about(u)).transpose()?;
        p.tree(above.as_ref().unwrap_or(&top), name.as_bytes(), part.as_bytes())?;
    }
    p.to.finish()
}

struct Pack<'a, W> {
    to: Writer<W>,
    homes: &'a [&'a [u8]],
    /// directories without what is in them
    emptied: HashSet<Vec<u8>>,
    /// files with more than one name: device and inode, and the name in the file
    linked: HashMap<(u64, u64), Vec<u8>>,
}

/// A directory that is being read: what is still to come of it, and how long its path is.
struct Open {
    dir: OwnedFd,
    rest: std::vec::IntoIter<CString>,
    path: usize,
}

impl<W: Write> Pack<'_, W> {
    /// NAME in ABOVE with all below it. (With a list of its own: an app's directories may be deeper than a stack.)
    fn tree(&mut self, above: &OwnedFd, name: &[u8], path: &[u8]) -> Result<()> {
        let mut path = path.to_vec();
        let mut open: Vec<Open> = Vec::new();
        open.extend(self.one(above, name, &path)?);
        while let Some(last) = open.last_mut() {
            path.truncate(last.path);
            let Some(name) = last.rest.next() else {
                open.pop();
                continue;
            };
            path.push(b'/');
            path.extend_from_slice(name.as_bytes());
            if !rules::never(&path) {
                let below = self.one(&last.dir, name.as_bytes(), &path)?;
                open.extend(below);
            }
        }
        Ok(())
    }

    /// One entry; a directory is returned, with what is to follow.
    fn one(&mut self, dir: &OwnedFd, name: &[u8], path: &[u8]) -> Result<Option<Open>> {
        let about = || path.escape_ascii();
        let s = files::look(dir, name).about(about())?;
        let mut e = Entry { path: path.into(), mode: s.st_mode & 0o7777, time: files::time(&s), kind: Kind::Directory };
        match files::kind(&s) {
            FileType::Directory => {
                self.to.entry(&e)?;
                let dir = files::directory(dir, name).about(about())?;
                let names = if self.emptied.contains(path) { vec![] } else { files::names(&dir).about(about())? };
                return Ok(Some(Open { dir, rest: names.into_iter(), path: path.len() }));
            }
            FileType::RegularFile => {
                if s.st_nlink > 1 {
                    if let Some(first) = self.linked.get(&(s.st_dev, s.st_ino)) {
                        e.kind = Kind::Hardlink(first.clone());
                        return self.to.entry(&e).map(|_| None);
                    }
                    self.linked.insert((s.st_dev, s.st_ino), path.into());
                }
                self.file(files::read(dir, name).about(about())?, &s, e).about(about())?;
            }
            FileType::Symlink => {
                let target = rustix::fs::readlinkat(dir, name, Vec::new()).about(about())?.into_bytes();
                let below = self.homes.iter().find_map(|h| target.strip_prefix(*h)?.strip_prefix(b"/"));
                e.kind = Kind::Symlink(below.map_or(target.clone(), |b| [rules::HOME, b].concat()));
                self.to.entry(&e)?;
            }
            FileType::Fifo => {
                e.kind = Kind::Fifo;
                self.to.entry(&e)?;
            }
            _ => {} // a socket is its process's; there are no devices
        }
        Ok(None)
    }

    fn file(&mut self, file: OwnedFd, was: &Stat, mut e: Entry) -> Result<()> {
        let s = rustix::fs::fstat(&file).about("its size")?;
        if (s.st_dev, s.st_ino) != (was.st_dev, was.st_ino) {
            return Err(Failed::new("it changed meanwhile"));
        }
        let content = files::content(&file, &s).about("reading")?;
        let pieces = content.pieces.clone();
        e.kind = Kind::File(content);
        self.to.entry(&e)?;
        let mut buffer = vec![0; if self.to.counts() { 0 } else { 1 << 18 }];
        for (mut at, mut n) in pieces {
            if self.to.counts() {
                self.to.count(n);
                n = 0;
            }
            while n > 0 {
                let part = n.min(buffer.len() as u64) as usize;
                files::read_at(&file, &mut buffer[..part], at).about("reading")?;
                self.to.data(&buffer[..part])?;
                (at, n) = (at + part as u64, n - part as u64);
            }
        }
        self.to.end_data()
    }
}

/// The apps' cache directories: apps/PKG's ce and de may be links into its root/; past those no link is followed, the app's own may lead anywhere.
fn caches(top: &OwnedFd) -> Result<HashSet<Vec<u8>>> {
    let mut all = HashSet::new();
    let Ok(apps) = files::directory(top, b"apps") else { return Ok(all) };
    for app in files::names(&apps).about("apps")? {
        let Ok(dir) = files::directory(&apps, app.as_bytes()) else { continue };
        for data in [&b"ce"[..], b"de"] {
            let to = rustix::fs::readlinkat(&dir, data, Vec::new()).map_or(data.to_vec(), |t| t.into_bytes());
            for cache in [&b"cache"[..], b"code_cache"] {
                let path = lexical(&[b"apps", app.as_bytes(), &to, cache]);
                if is_directory(top.as_fd().try_clone_to_owned().about("apps")?, &path) {
                    all.insert(path.join(&b'/'));
                }
            }
        }
    }
    Ok(all)
}

/// The names of the path of PARTS, .. taken by its words.
fn lexical(parts: &[&[u8]]) -> Vec<Vec<u8>> {
    let mut path: Vec<Vec<u8>> = Vec::new();
    for name in parts.iter().flat_map(|p| p.split(|c| *c == b'/')) {
        match name {
            b"" | b"." => {}
            b".." => drop(path.pop()),
            n => path.push(n.into()),
        }
    }
    path
}

/// ... without a link on the way
fn is_directory(mut at: OwnedFd, path: &[Vec<u8>]) -> bool {
    path.iter().all(|n| files::directory(&at, n).map(|d| at = d).is_ok())
}
