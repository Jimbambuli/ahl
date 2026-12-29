//! The file into an empty directory: only what AHL itself writes. The file may be anybody's; this runs in the sandbox of lib.rs, which has nothing but that
//! directory. An app's files are the app's, whose sandbox alone follows their links; everywhere else AHL opens and binds paths, so a link there is one that AHL
//! makes, or it is left out, as devices are. No program is set-user-id, and a file with another name in another app's directory or in AHL's own becomes two.

use crate::files;
use crate::rules::{self, Place};
use crate::tar::{Content, Entry, Kind, Reader, Time};
use base::{About, Failed, Result};
use rustix::fs::{AtFlags, FileType, Mode};
use rustix::io::Errno;
use std::io::Read;
use std::os::fd::OwnedFd;
use std::path::Path;

/// PARTS of the file FROM into the directory AT, for the data directory HOME. What was left out, by its name.
pub fn unpack(from: impl Read, at: &Path, home: &[u8], parts: &[String]) -> Result<Vec<Vec<u8>>> {
    files::many_open();
    let mut u = Unpack { top: files::top(at)?, open: Vec::new(), home, directories: Vec::new(), left: Vec::new() };
    let mut from = Reader::new(from);
    let mut found = vec![false; parts.len()];
    while let Some(e) = from.entry()? {
        let of = parts.iter().position(|p| e.path.strip_prefix(p.as_bytes()).is_some_and(|rest| rest.is_empty() || rest[0] == b'/'));
        let Some(part) = of else { continue };
        found[part] = true;
        if !rules::never(&e.path) {
            u.entry(&e, &mut from).about(e.path.escape_ascii())?;
        }
    }
    if let Some(missing) = found.iter().position(|f| !f) {
        return Err(Failed::new(format!("{} is not in it", parts[missing])));
    }
    u.finish()?;
    for p in parts {
        let first = p.split('/').next().unwrap_or(p);
        files::directory(&u.top, first.as_bytes()).map_err(|_| Failed::new(format!("{p} is no directory")))?;
    }
    Ok(u.left)
}

struct Unpack<'a> {
    top: OwnedFd,
    /// the directories down to that of the last entry
    open: Vec<(Vec<u8>, OwnedFd)>,
    home: &'a [u8],
    /// they get their modes and times last: what is put in one changes the time, and a mode may close it
    directories: Vec<(Vec<u8>, u32, Time)>,
    left: Vec<Vec<u8>>,
}

fn split(path: &[u8]) -> (&[u8], &[u8]) {
    let at = path.iter().rposition(|c| *c == b'/');
    at.map_or((&[], path), |i| (&path[..i], &path[i + 1..]))
}

impl Unpack<'_> {
    /// The directory PATH; MAKE: with what is missing of it.
    fn directory(&mut self, path: &[u8], make: bool) -> Result<&OwnedFd> {
        let names: Vec<&[u8]> = if path.is_empty() { vec![] } else { path.split(|c| *c == b'/').collect() };
        let same = self.open.iter().zip(&names).take_while(|(o, n)| o.0 == **n).count();
        self.open.truncate(same);
        for n in &names[same..] {
            let above = self.open.last().map_or(&self.top, |o| &o.1);
            let dir = match files::directory(above, n) {
                Err(Errno::NOENT) if make => rustix::fs::mkdirat(above, *n, Mode::from_raw_mode(0o777)).and_then(|()| files::directory(above, n)),
                d => d,
            };
            self.open.push((n.to_vec(), dir.about(format_args!("its directory {}", n.escape_ascii()))?));
        }
        Ok(self.open.last().map_or(&self.top, |o| &o.1))
    }

    fn entry(&mut self, e: &Entry, from: &mut Reader<impl Read>) -> Result<()> {
        let (up, name) = split(&e.path);
        match &e.kind {
            Kind::Directory => {
                let above = self.directory(up, true)?;
                match rustix::fs::mkdirat(above, name, Mode::from_raw_mode(0o700)) {
                    Err(Errno::EXIST) if files::directory(above, name).is_ok() => {}
                    made => made.about("a directory")?,
                }
                self.directories.push((e.path.clone(), e.mode, e.time));
                Ok(())
            }
            Kind::File(content) => {
                let file = files::create(self.directory(up, true)?, name).about("a file")?;
                fill(&file, content, |data| from.data(data))?;
                finish_file(&file, content.size, e.mode, e.time)
            }
            Kind::Symlink(target) => self.symlink(&e.path, target, e.time),
            Kind::Hardlink(first) => self.hardlink(&e.path, first),
            Kind::Fifo if rules::place(&e.path) == Place::App => {
                let above = self.directory(up, true)?;
                rustix::fs::mknodat(above, name, FileType::Fifo, Mode::from_raw_mode(e.mode & 0o777), 0).about("a pipe")?;
                rustix::fs::utimensat(above, name, &files::times(e.time), AtFlags::SYMLINK_NOFOLLOW).about("a pipe's time")
            }
            Kind::Fifo | Kind::Device => {
                self.left.push(e.path.clone());
                Ok(())
            }
        }
    }

    fn symlink(&mut self, path: &[u8], target: &[u8], time: Time) -> Result<()> {
        let target = target.strip_prefix(rules::HOME).map_or(target.to_vec(), |t| [self.home, b"/", t].concat());
        if rules::place(path) == Place::Ahl && !rules::own_link(path, &target, self.home) {
            self.left.push(path.into());
            return Ok(());
        }
        let (up, name) = split(path);
        let above = self.directory(up, true)?;
        rustix::fs::symlinkat(&target[..], above, name).about("a link")?;
        rustix::fs::utimensat(above, name, &files::times(time), AtFlags::SYMLINK_NOFOLLOW).about("a link's time")
    }

    /// PATH is to be the file FIRST by another name.
    fn hardlink(&mut self, path: &[u8], first: &[u8]) -> Result<()> {
        let (up, name) = split(first);
        let found = self.directory(up, false).and_then(|d| Ok((d.try_clone().about("a descriptor")?, files::look(d, name).about("the file")?)));
        let Ok((from, s)) = found else {
            self.left.push(path.into()); // (left out itself, or never there)
            return Ok(());
        };
        match files::kind(&s) {
            FileType::RegularFile => {}
            // (tar writes a link's second name so)
            FileType::Symlink => {
                let target = rustix::fs::readlinkat(&from, name, Vec::new()).about("a link")?.into_bytes();
                return self.symlink(path, &target, files::time(&s));
            }
            _ => {
                self.left.push(path.into());
                return Ok(());
            }
        }
        let (up, new) = split(path);
        if rules::zone(path) == rules::zone(first) {
            let above = self.directory(up, true)?;
            return rustix::fs::linkat(&from, name, above, new, AtFlags::empty()).about("a second name");
        }
        self.left.push(path.into());
        let old = files::read(&from, name).about("the file")?;
        let content = files::content(&old, &s).about("the file")?;
        let file = files::create(self.directory(up, true)?, new).about("a file")?;
        let mut at = content.pieces.iter().flat_map(|(at, n)| parts(*at, *n)).map(|p| p.0);
        fill(&file, &content, |data| files::read_at(&old, data, at.next().unwrap_or(0)).about("the file"))?;
        finish_file(&file, content.size, s.st_mode, files::time(&s))
    }

    fn finish(&mut self) -> Result<()> {
        for (path, mode, time) in std::mem::take(&mut self.directories).iter().rev() {
            // (a directory in it was closed already where the same one came twice)
            let dir = self.directory(path, false)?;
            rustix::fs::fchmod(dir, Mode::from_raw_mode(*mode)).and_then(|()| rustix::fs::futimens(dir, &files::times(*time))).about(path.escape_ascii())?;
        }
        rustix::fs::syncfs(&self.top).about("writing")
    }
}

const PART: u64 = 1 << 18;

/// N bytes from AT, in parts of a buffer's length
fn parts(at: u64, n: u64) -> impl Iterator<Item = (u64, usize)> {
    (0..n.div_ceil(PART)).map(move |i| (at + i * PART, PART.min(n - i * PART) as usize))
}

/// CONTENT's pieces into FILE, whose data NEXT has, part after part.
fn fill(file: &OwnedFd, content: &Content, mut next: impl FnMut(&mut [u8]) -> Result<()>) -> Result<()> {
    let mut buffer = vec![0; content.pieces.iter().map(|p| p.1.min(PART)).max().unwrap_or(0) as usize];
    for (at, n) in content.pieces.iter().flat_map(|(at, n)| parts(*at, *n)) {
        next(&mut buffer[..n])?;
        files::write_at(file, &buffer[..n], at).about("writing")?;
    }
    Ok(())
}

fn finish_file(file: &OwnedFd, size: u64, mode: u32, time: Time) -> Result<()> {
    rustix::fs::ftruncate(file, size).about("writing")?;
    rustix::fs::fchmod(file, Mode::from_raw_mode(mode & 0o1777)).about("its mode")?;
    rustix::fs::futimens(file, &files::times(time)).about("its time")
}
