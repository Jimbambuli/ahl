//! The file's format: POSIX tar with extended headers, sparse files as GNU tar writes them (its format 1.0), what `tar --format=pax --sparse`
//! makes and reads. Of tar's other forms nothing is taken: the reader's file may be anybody's, and what it does not know ends it.

use base::{About, Failed, Result};
use std::collections::HashMap;
use std::io::{Read, Write};

pub const BLOCK: u64 = 512;
/// tar writes whole records
const RECORD: u64 = 20 * BLOCK;
/// An extended header has a path, a link's target and numbers.
const LONGEST_HEADER: u64 = 1 << 20;
/// Pieces of a sparse file; one with more is written as a whole
pub const MOST_PIECES: usize = 1 << 20;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Entry {
    /// below the archive's top: names with a / between, none empty, none . or ..
    pub path: Vec<u8>,
    pub mode: u32,
    pub time: Time,
    pub kind: Kind,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Kind {
    File(Content),
    Directory,
    Symlink(Vec<u8>),
    /// another name of the file of that path
    Hardlink(Vec<u8>),
    Fifo,
    Device,
}

/// What a file has: its data follow the entry, piece after piece.
#[derive(Clone, Debug, PartialEq, Eq, Default)]
pub struct Content {
    pub size: u64,
    /// where there are data, and how many bytes; in their order, between them holes
    pub pieces: Vec<(u64, u64)>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Time {
    pub seconds: i64,
    pub nanos: u32,
}

impl Content {
    pub fn whole(size: u64) -> Content {
        Content { size, pieces: if size == 0 { vec![] } else { vec![(0, size)] } }
    }

    fn is_whole(&self) -> bool {
        *self == Content::whole(self.size)
    }

    fn data(&self) -> u64 {
        self.pieces.iter().map(|p| p.1).sum()
    }
}

fn wrong<T>(what: &str) -> Result<T> {
    Err(Failed::new(what))
}

/// PATH as an entry's: without the / a directory's name ends with. None: it leads elsewhere, or is no path.
fn path(p: &[u8], directory: bool) -> Option<Vec<u8>> {
    let p = if directory { p.strip_suffix(b"/").unwrap_or(p) } else { p };
    let good = |n: &[u8]| !n.is_empty() && n != b"." && n != b".." && !n.contains(&0);
    p.split(|c| *c == b'/').all(good).then(|| p.to_vec())
}

pub struct Reader<R> {
    from: R,
    /// of the entry's data: what has not been read yet, and the zeros behind them
    left: u64,
    pad: u64,
}

impl<R: Read> Reader<R> {
    pub fn new(from: R) -> Reader<R> {
        Reader { from, left: 0, pad: 0 }
    }

    fn block(&mut self) -> Result<[u8; BLOCK as usize]> {
        let mut b = [0; BLOCK as usize];
        self.from.read_exact(&mut b).about("it ends too early")?;
        Ok(b)
    }

    /// The next entry; what was not read of the last one's data is passed over. None: the end.
    pub fn entry(&mut self) -> Result<Option<Entry>> {
        self.pass()?;
        let mut more = HashMap::new();
        loop {
            let b = self.block()?;
            if b.iter().all(|c| *c == 0) {
                return if more.is_empty() && self.block()?.iter().all(|c| *c == 0) { Ok(None) } else { wrong("its end is damaged") };
            }
            let h = Header(&b);
            h.check()?;
            let size = number(h.field(124, 12)).ok_or_else(|| Failed::new("a size is no number"))?;
            match h.0[156] {
                b'x' if more.is_empty() => {
                    more = records(&self.text(size)?).ok_or_else(|| Failed::new("an extended header is damaged"))?;
                }
                b'g' => drop(self.text(size)?), // (for all entries: nothing AHL needs)
                kind => return self.read(&h, kind, size, &more).map(Some),
            }
        }
    }

    fn read(&mut self, h: &Header, kind: u8, size: u64, more: &HashMap<Vec<u8>, Vec<u8>>) -> Result<Entry> {
        let said = |key: &str| more.get(key.as_bytes()).map(Vec::as_slice);
        let sparse = more.keys().any(|k| k.starts_with(b"GNU.sparse."));
        let size = match said("size") {
            Some(v) => decimal(v).ok_or_else(|| Failed::new("a size is no number"))?,
            None => size,
        };
        let name = h.name();
        let name = if sparse { said("GNU.sparse.name") } else { said("path") }.unwrap_or(&name);
        let Some(path) = path(name, kind == b'5') else { return wrong(&format!("a name in it is none: {}", name.escape_ascii())) };
        let target = || said("linkpath").unwrap_or(h.text(157, 100)).to_vec();
        self.left = size;
        self.pad = (BLOCK - size % BLOCK) % BLOCK;
        let of = |k: Kind| if size == 0 && !sparse { Ok(k) } else { wrong("an entry that is no file has data") };
        let kind = match kind {
            b'0' | 0 if sparse => {
                if said("GNU.sparse.major") != Some(b"1") || said("GNU.sparse.minor") != Some(b"0") {
                    return wrong("a sparse file of another format");
                }
                let real = said("GNU.sparse.realsize").and_then(decimal).ok_or_else(|| Failed::new("a sparse file without a size"))?;
                Kind::File(self.map(real)?)
            }
            b'0' | 0 => Kind::File(Content::whole(size)),
            b'1' => match crate::tar::path(&target(), false) {
                Some(t) => of(Kind::Hardlink(t))?,
                None => return wrong("a link to a name that is none"),
            },
            b'2' => match target() {
                t if t.is_empty() || t.contains(&0) => return wrong("a link to nothing"),
                t => of(Kind::Symlink(t))?,
            },
            b'3' | b'4' => of(Kind::Device)?,
            b'5' => of(Kind::Directory)?,
            b'6' => of(Kind::Fifo)?,
            _ => return wrong("an entry of an unknown kind"),
        };
        let mode = number(h.field(100, 8)).ok_or_else(|| Failed::new("a mode is no number"))? as u32 & 0o7777;
        let time = match said("mtime") {
            Some(t) => time(t).ok_or_else(|| Failed::new("a time is none"))?,
            None => Time { seconds: number(h.field(136, 12)).unwrap_or(0) as i64, nanos: 0 },
        };
        Ok(Entry { path, mode, time, kind })
    }

    /// The pieces of a sparse file, which its data begin with: numbers, a line each, in whole blocks.
    fn map(&mut self, size: u64) -> Result<Content> {
        const BAD: &str = "a sparse file's map is damaged";
        let mut text = Text { from: self, block: [0; BLOCK as usize], at: BLOCK as usize };
        let count = text.number()?.filter(|n| *n <= MOST_PIECES as u64 + 1).ok_or_else(|| Failed::new(BAD))?;
        let (mut pieces, mut end, mut data) = (Vec::new(), 0u64, 0u64);
        for _ in 0..count {
            let (Some(at), Some(n)) = (text.number()?, text.number()?) else { return wrong(BAD) };
            let Some(next) = at.checked_add(n).filter(|e| at >= end && *e <= size) else { return wrong(BAD) };
            (end, data) = (next, data + n); // (no more than SIZE)
            if n > 0 {
                pieces.push((at, n));
            }
        }
        if data != self.left {
            return wrong(BAD);
        }
        Ok(Content { size, pieces })
    }

    fn text(&mut self, size: u64) -> Result<Vec<u8>> {
        if size > LONGEST_HEADER {
            return wrong("an extended header is too long");
        }
        (self.left, self.pad) = (size, (BLOCK - size % BLOCK) % BLOCK);
        let mut text = vec![0; size as usize];
        self.data(&mut text)?;
        self.pass()?;
        Ok(text)
    }

    /// Fills BUFFER with the entry's next data.
    pub fn data(&mut self, buffer: &mut [u8]) -> Result<()> {
        let Some(left) = self.left.checked_sub(buffer.len() as u64) else { return wrong("an entry has less data than it says") };
        self.from.read_exact(buffer).about("it ends too early")?;
        self.left = left;
        Ok(())
    }

    fn pass(&mut self) -> Result<()> {
        let n = u128::from(self.left) + u128::from(self.pad);
        let mut left = n;
        let mut buffer = [0; 8192];
        while left > 0 {
            let part = left.min(buffer.len() as u128) as usize;
            self.from.read_exact(&mut buffer[..part]).about("it ends too early")?;
            left -= part as u128;
        }
        (self.left, self.pad) = (0, 0);
        Ok(())
    }
}

/// The lines of a sparse file's map.
struct Text<'a, R> {
    from: &'a mut Reader<R>,
    block: [u8; BLOCK as usize],
    at: usize,
}

impl<R: Read> Text<'_, R> {
    fn number(&mut self) -> Result<Option<u64>> {
        let mut digits = Vec::new();
        loop {
            if self.at == self.block.len() {
                self.from.data(&mut self.block)?;
                self.at = 0;
            }
            let c = self.block[self.at];
            self.at += 1;
            match c {
                b'\n' => return Ok(decimal(&digits)),
                _ if digits.len() == 20 => return Ok(None),
                c => digits.push(c),
            }
        }
    }
}

struct Header<'a>(&'a [u8; BLOCK as usize]);

impl Header<'_> {
    fn field(&self, at: usize, n: usize) -> &[u8] {
        &self.0[at..at + n]
    }

    /// ... up to its first zero
    fn text(&self, at: usize, n: usize) -> &[u8] {
        self.field(at, n).split(|c| *c == 0).next().unwrap_or_default()
    }

    fn name(&self) -> Vec<u8> {
        match self.text(345, 155) {
            b"" => self.text(0, 100).to_vec(),
            prefix => [prefix, b"/", self.text(0, 100)].concat(),
        }
    }

    fn check(&self) -> Result<()> {
        if self.field(257, 8) != b"ustar\x0000" {
            return wrong("it is no tar file of the kind AHL writes");
        }
        if number(self.field(148, 8)) != Some(sum(self.0)) {
            return wrong("a header is damaged");
        }
        Ok(())
    }
}

/// A header's sum, that of its own field as if of spaces.
fn sum(b: &[u8; BLOCK as usize]) -> u64 {
    b.iter().enumerate().map(|(i, c)| if (148..156).contains(&i) { 32 } else { u64::from(*c) }).sum()
}

/// A header's number: octal digits, spaces before them, a space or a zero behind.
fn number(field: &[u8]) -> Option<u64> {
    let f = &field[field.iter().position(|c| *c != b' ')?..];
    let (digits, rest) = f.split_at(f.iter().position(|c| !(b'0'..=b'7').contains(c)).unwrap_or(f.len()));
    let end = rest.iter().all(|c| *c == 0 || *c == b' ');
    (!digits.is_empty() && end).then(|| digits.iter().fold(0, |n, c| n * 8 + u64::from(c - b'0')))
    // (12 digits at most)
}

fn decimal(text: &[u8]) -> Option<u64> {
    let digits = !text.is_empty() && text.iter().all(u8::is_ascii_digit);
    digits.then(|| std::str::from_utf8(text).ok()?.parse().ok())?
}

/// Seconds since 1970 with a fraction; before it, -1.25 is 1.25 s before.
fn time(text: &[u8]) -> Option<Time> {
    let (minus, text) = text.strip_prefix(b"-").map_or((false, text), |t| (true, t));
    let mut parts = text.splitn(2, |c| *c == b'.');
    let seconds = i64::try_from(decimal(parts.next()?)?).ok()?;
    let nanos = match parts.next() {
        None => 0,
        Some(f) => {
            decimal(&f[..f.len().min(9)])?;
            f.iter().all(u8::is_ascii_digit).then_some(())?;
            f.iter().chain(&[b'0'; 9]).take(9).fold(0, |n, c| n * 10 + u32::from(c - b'0'))
        }
    };
    Some(match (minus, nanos) {
        (false, _) => Time { seconds, nanos },
        (true, 0) => Time { seconds: -seconds, nanos },
        (true, _) => Time { seconds: -seconds - 1, nanos: 1_000_000_000 - nanos },
    })
}

/// An extended header: "LENGTH KEY=VALUE\n" each, the length of all of it.
fn records(mut text: &[u8]) -> Option<HashMap<Vec<u8>, Vec<u8>>> {
    let mut all = HashMap::new();
    while !text.is_empty() {
        let digits = text.iter().take(8).position(|c| *c == b' ')?;
        let n = usize::try_from(decimal(&text[..digits])?).ok()?;
        let record = text.get(digits + 1..n)?.strip_suffix(b"\n")?;
        let key = record.iter().position(|c| *c == b'=')?;
        all.insert(record[..key].to_vec(), record[key + 1..].to_vec());
        text = &text[n..];
    }
    Some(all)
}

fn record(to: &mut Vec<u8>, key: &str, value: &[u8]) {
    let rest = key.len() + value.len() + 3;
    let mut n = rest + 1;
    while rest + n.to_string().len() != n {
        n = rest + n.to_string().len();
    }
    to.extend_from_slice(format!("{n} {key}=").as_bytes());
    to.extend_from_slice(value);
    to.push(b'\n');
}

/// Without a file (None) it only counts: how large it will be.
pub struct Writer<W> {
    to: Option<W>,
    pub written: u64,
}

impl<W: Write> Writer<W> {
    pub fn new(to: Option<W>) -> Writer<W> {
        Writer { to, written: 0 }
    }

    pub fn counts(&self) -> bool {
        self.to.is_none()
    }

    /// The entry's data, all of its pieces', then end_data.
    pub fn data(&mut self, data: &[u8]) -> Result<()> {
        if let Some(to) = &mut self.to {
            to.write_all(data).about("writing")?;
        }
        self.written += data.len() as u64;
        Ok(())
    }

    /// N bytes of data that are only counted.
    pub fn count(&mut self, n: u64) {
        self.written += n;
    }

    pub fn end_data(&mut self) -> Result<()> {
        self.fill(BLOCK)
    }

    fn fill(&mut self, unit: u64) -> Result<()> {
        let n = (unit - self.written % unit) % unit;
        self.data(&vec![0; n as usize])
    }

    pub fn entry(&mut self, e: &Entry) -> Result<()> {
        let mut more = Vec::new();
        let mut name = e.path.clone();
        let (mut size, mut map, mut link) = (0, Vec::new(), &[][..]);
        let kind = match &e.kind {
            Kind::File(c) if c.is_whole() => {
                size = c.size;
                b'0'
            }
            Kind::File(c) => {
                // (GNU tar takes the last piece's end for the file's: a hole there ends with an empty one)
                let hole = c.pieces.last().is_none_or(|(at, n)| at + n < c.size).then_some((c.size, 0));
                let pieces = || c.pieces.iter().copied().chain(hole);
                map = format!("{}\n", pieces().count()).into_bytes();
                pieces().for_each(|(at, n)| map.extend_from_slice(format!("{at}\n{n}\n").as_bytes()));
                map.resize(map.len().next_multiple_of(BLOCK as usize), 0);
                size = map.len() as u64 + c.data();
                for (k, v) in [("major", b"1".to_vec()), ("minor", b"0".to_vec()), ("name", std::mem::take(&mut name)), ("realsize", c.size.to_string().into())]
                {
                    record(&mut more, &format!("GNU.sparse.{k}"), &v);
                }
                // (for a program that does not know them)
                name = [b"GNUSparseFile.0/", e.path.rsplit(|c| *c == b'/').next().unwrap_or_default()].concat();
                name.truncate(100);
                b'0'
            }
            Kind::Directory => {
                name.push(b'/');
                b'5'
            }
            Kind::Symlink(to) => {
                link = to;
                b'2'
            }
            Kind::Hardlink(to) => {
                link = to;
                b'1'
            }
            Kind::Fifo => b'6',
            Kind::Device => return wrong("a device is no part of a backup"),
        };
        if name.len() > 100 {
            record(&mut more, "path", &name);
        }
        if link.len() > 100 {
            record(&mut more, "linkpath", link);
        }
        if size >= 1 << 33 {
            record(&mut more, "size", size.to_string().as_bytes());
        }
        let Time { seconds, nanos } = e.time;
        if nanos != 0 || !(0..1 << 33).contains(&seconds) {
            let t = match (seconds < 0, nanos) {
                (_, 0) => seconds.to_string(),
                (false, _) => format!("{seconds}.{nanos:09}"),
                (true, _) => format!("-{}.{:09}", -(seconds + 1), 1_000_000_000 - nanos),
            };
            record(&mut more, "mtime", t.as_bytes());
        }
        if !more.is_empty() {
            if more.len() as u64 > LONGEST_HEADER {
                return wrong(&format!("the name is too long: {}...", e.path[..200].escape_ascii()));
            }
            let about = [b"PaxHeaders/", e.path.rsplit(|c| *c == b'/').next().unwrap_or_default()].concat();
            self.header(&about, b'x', 0o644, more.len() as u64, 0, b"")?;
            self.data(&more)?;
            self.end_data()?;
        }
        self.header(&name, kind, e.mode, size, seconds, link)?;
        self.data(&map)
    }

    fn header(&mut self, name: &[u8], kind: u8, mode: u32, size: u64, seconds: i64, link: &[u8]) -> Result<()> {
        let mut b = [0; BLOCK as usize];
        let mut put = |at: usize, n: usize, v: &[u8]| {
            let n = n.min(v.len());
            b[at..at + n].copy_from_slice(&v[..n]);
        };
        put(0, 100, name);
        put(100, 8, format!("{:07o}", mode & 0o7777).as_bytes());
        put(108, 8, b"0000000");
        put(116, 8, b"0000000");
        put(124, 12, format!("{:011o}", if size < 1 << 33 { size } else { 0 }).as_bytes());
        put(136, 12, format!("{:011o}", if (0..1 << 33).contains(&seconds) { seconds } else { 0 }).as_bytes());
        put(156, 1, &[kind]);
        put(157, 100, link);
        put(257, 8, b"ustar\x0000");
        let sum = format!("{:06o}\0 ", sum(&b));
        b[148..156].copy_from_slice(sum.as_bytes());
        self.data(&b)
    }

    /// The end: how large the file is.
    pub fn finish(mut self) -> Result<u64> {
        self.data(&[0; 2 * BLOCK as usize])?;
        self.fill(RECORD)?;
        if let Some(to) = &mut self.to {
            to.flush().about("writing")?;
        }
        Ok(self.written)
    }
}
