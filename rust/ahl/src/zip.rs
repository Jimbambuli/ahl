//! ZIP archives: is a file an APK, and the APKs in a bundle (.apks, .xapk, .apkm). The files are anybody's: every number in them is checked against
//! the file before it is used, and a member's name is only compared.

use base::{About, Failed, Result};
use miniz_oxide::inflate::stream::{inflate, InflateState};
use miniz_oxide::{DataFormat, MZError, MZFlush, MZStatus};
use std::fs::File;
use std::io::{BufWriter, Write};
use std::os::unix::fs::FileExt;

pub struct Archive {
    file: File,
    members: Vec<Member>,
}

pub struct Member {
    pub name: Vec<u8>,
    method: u16,
    crc: u32,
    packed: u64,
    size: u64,
    /// of its local header
    at: u64,
}

const STORED: u16 = 0;
const DEFLATED: u16 = 8;
/// The most of a directory that is read: an app of 300000 files.
const DIRECTORY: u64 = 64 << 20;

fn bad() -> Failed {
    Failed::new("not a ZIP archive")
}

/// Little-endian numbers of a part of the file.
struct Bytes<'a>(&'a [u8]);

impl<'a> Bytes<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8]> {
        let (part, rest) = self.0.split_at_checked(n).ok_or_else(bad)?;
        self.0 = rest;
        Ok(part)
    }
    fn number(&mut self, n: usize) -> Result<u64> {
        Ok(self.take(n)?.iter().rev().fold(0, |all, b| (all << 8) | u64::from(*b)))
    }
    fn u16(&mut self) -> Result<u16> {
        Ok(self.number(2)? as u16)
    }
    fn signature(&mut self, is: &[u8; 4]) -> Result<()> {
        (self.take(4)? == is).then_some(()).ok_or_else(bad)
    }
}

impl Archive {
    pub fn open(file: File) -> Result<Archive> {
        let length = file.metadata().about("the file")?.len();
        let read = |at: u64, n: u64| {
            if at.checked_add(n).is_none_or(|end| end > length) {
                return Err(bad());
            }
            let mut part = vec![0; n as usize];
            file.read_exact_at(&mut part, at).map_err(|_| bad())?;
            Ok(part)
        };
        // the directory's end, before a comment of at most 64 KiB
        let tail_at = length.saturating_sub(22 + 0xffff);
        let tail = read(tail_at, length - tail_at)?;
        let end = tail.windows(4).rposition(|w| w == b"PK\x05\x06").ok_or_else(bad)?;
        let mut e = Bytes(&tail[end..]);
        e.take(10)?;
        let (mut count, mut size, mut at) = (e.number(2)?, e.number(4)?, e.number(4)?);
        if count == 0xffff || size == 0xffff_ffff || at == 0xffff_ffff {
            // ZIP64: its end is named right before
            let locator = (tail_at + end as u64).checked_sub(20).ok_or_else(bad)?;
            let l = read(locator, 20)?;
            let mut l = Bytes(&l);
            if l.signature(b"PK\x06\x07").is_ok() {
                l.take(4)?;
                let big = read(l.number(8)?, 56)?;
                let mut b = Bytes(&big);
                b.signature(b"PK\x06\x06")?;
                b.take(28)?;
                (count, size, at) = (b.number(8)?, b.number(8)?, b.number(8)?);
            }
        }
        if size > DIRECTORY || count > size / 46 {
            return Err(bad());
        }
        let directory = read(at, size)?;
        let mut d = Bytes(&directory);
        let members = (0..count).map(|_| Member::read(&mut d)).collect::<Result<_>>()?;
        Ok(Archive { file, members })
    }

    pub fn has(&self, name: &str) -> bool {
        self.members.iter().any(|m| m.name == name.as_bytes())
    }

    /// The APKs in it, wherever.
    pub fn apks(&self) -> impl Iterator<Item = &Member> {
        self.members.iter().filter(|m| m.name.ends_with(b".apk"))
    }

    /// MEMBER's content to OUT: all of it, as its size and checksum say, or an error.
    pub fn unpack(&self, m: &Member, out: &mut File) -> Result<u64> {
        let mut local = [0; 30];
        self.file.read_exact_at(&mut local, m.at).map_err(|_| bad())?;
        let mut l = Bytes(&local);
        l.signature(b"PK\x03\x04")?;
        l.take(22)?;
        let content = m.at + 30 + u64::from(l.u16()?) + u64::from(l.u16()?);
        let end = content.checked_add(m.packed).ok_or_else(bad)?;
        let mut out = Checked { out: BufWriter::new(out), crc: !0, size: 0, limit: m.size };
        let mut part = vec![0; 1 << 16];
        let mut at = content;
        let mut next = |part: &mut [u8]| {
            let n = part.len().min((end - at) as usize);
            self.file.read_exact_at(&mut part[..n], at).map_err(|_| bad())?;
            at += n as u64;
            Ok::<usize, Failed>(n)
        };
        match m.method {
            STORED => loop {
                match next(&mut part)? {
                    0 => break,
                    n => out.write(&part[..n])?,
                }
            },
            DEFLATED => {
                let mut state = InflateState::new_boxed(DataFormat::Raw);
                let mut plain = vec![0; 1 << 16];
                'all: loop {
                    let n = next(&mut part)?;
                    let mut input = &part[..n];
                    loop {
                        let r = inflate(&mut state, input, &mut plain, MZFlush::None);
                        input = &input[r.bytes_consumed..];
                        out.write(&plain[..r.bytes_written])?;
                        match r.status {
                            Ok(MZStatus::StreamEnd) => break 'all,
                            Ok(_) | Err(MZError::Buf) if r.bytes_consumed > 0 || r.bytes_written > 0 => {}
                            Ok(_) | Err(MZError::Buf) if n > 0 && input.is_empty() => break, // (it needs more)
                            _ => return Err(bad()),
                        }
                    }
                }
            }
            _ => return Err(bad()),
        }
        out.end(m.crc)
    }
}

impl Member {
    fn read(d: &mut Bytes) -> Result<Member> {
        d.signature(b"PK\x01\x02")?;
        d.take(6)?;
        let method = d.u16()?;
        d.take(4)?;
        let (crc, mut packed, mut size) = (d.number(4)? as u32, d.number(4)?, d.number(4)?);
        let (name, extra, comment) = (d.u16()?, d.u16()?, d.u16()?);
        d.take(8)?;
        let mut at = d.number(4)?;
        let name = d.take(name.into())?.to_vec();
        let mut extra = Bytes(d.take(extra.into())?);
        // ZIP64: those of the numbers that did not fit, in this order
        while let (Ok(kind), Ok(length)) = (extra.u16(), extra.u16()) {
            let Ok(field) = extra.take(length.into()) else { break };
            if kind == 1 {
                let mut field = Bytes(field);
                for n in [&mut size, &mut packed, &mut at] {
                    if *n == 0xffff_ffff {
                        *n = field.number(8)?;
                    }
                }
            }
        }
        d.take(comment.into())?;
        Ok(Member { name, method, crc, packed, size, at })
    }
}

/// What is written, no more than was announced.
struct Checked<W: Write> {
    out: BufWriter<W>,
    crc: u32,
    size: u64,
    limit: u64,
}

impl<W: Write> Checked<W> {
    fn write(&mut self, part: &[u8]) -> Result<()> {
        self.size += part.len() as u64;
        if self.size > self.limit {
            return Err(bad());
        }
        for b in part {
            self.crc = (self.crc >> 8) ^ CRC[usize::from(self.crc as u8 ^ b)];
        }
        self.out.write_all(part).about("the app's file")
    }
    fn end(mut self, crc: u32) -> Result<u64> {
        self.out.flush().about("the app's file")?;
        (!self.crc == crc && self.size == self.limit).then_some(self.size).ok_or_else(bad)
    }
}

const CRC: [u32; 256] = {
    let mut table = [0; 256];
    let mut i = 0;
    while i < 256 {
        let (mut c, mut bit) = (i as u32, 0);
        while bit < 8 {
            c = if c & 1 == 1 { (c >> 1) ^ 0xedb8_8320 } else { c >> 1 };
            bit += 1;
        }
        table[i] = c;
        i += 1;
    }
    table
};

#[cfg(test)]
mod tests {
    use super::*;
    use miniz_oxide::deflate::compress_to_vec;

    fn number(n: usize, bytes: usize) -> Vec<u8> {
        (0..bytes).map(|i| if i < 8 { n.to_le_bytes()[i] } else { 0 }).collect()
    }

    /// An archive of these members, deflated or stored.
    fn archive(members: &[(&str, &[u8], bool)]) -> Vec<u8> {
        let (mut all, mut directory) = (vec![], vec![]);
        for (name, content, deflated) in members {
            let packed = if *deflated { compress_to_vec(content, 6) } else { content.to_vec() };
            let crc = !content.iter().fold(!0u32, |c, b| (c >> 8) ^ CRC[usize::from(c as u8 ^ b)]);
            let common = [
                number(if *deflated { 8 } else { 0 }, 2),
                number(0, 4),
                number(crc as usize, 4),
                number(packed.len(), 4),
                number(content.len(), 4),
                number(name.len(), 2),
                number(0, 2),
            ]
            .concat();
            directory.extend([b"PK\x01\x02".to_vec(), number(0, 6), common.clone(), number(0, 10), number(all.len(), 4), name.as_bytes().to_vec()].concat());
            all.extend([b"PK\x03\x04".to_vec(), number(0, 4), common, name.as_bytes().to_vec(), packed].concat());
        }
        let end = [
            b"PK\x05\x06".to_vec(),
            number(0, 4),
            number(members.len(), 2),
            number(members.len(), 2),
            number(directory.len(), 4),
            number(all.len(), 4),
            number(0, 2),
        ]
        .concat();
        [all, directory, end].concat()
    }

    fn file(content: &[u8]) -> File {
        let mut f = temporary();
        f.write_all(content).unwrap();
        f
    }
    fn temporary() -> File {
        rustix::fs::memfd_create("zip", rustix::fs::MemfdFlags::CLOEXEC).unwrap().into()
    }
    fn unpacked(content: &[u8]) -> Vec<Result<Vec<u8>>> {
        let Ok(a) = Archive::open(file(content)) else { return vec![] };
        let one = |m| {
            let mut out = temporary();
            let n = a.unpack(m, &mut out)?;
            let mut all = vec![0; n as usize];
            out.read_exact_at(&mut all, 0).unwrap();
            Ok(all)
        };
        a.apks().map(one).collect()
    }

    #[test]
    fn a_bundle() {
        let big: Vec<u8> = (0..300_000u32).flat_map(|i| i.wrapping_mul(i).to_le_bytes()).collect();
        let zip = archive(&[("info.json", b"{}", true), ("base.apk", &big, true), ("splits/de.apk", b"small", false), ("empty.apk", b"", true)]);
        let a = Archive::open(file(&zip)).unwrap();
        assert!(a.has("info.json") && !a.has("AndroidManifest.xml"));
        let all: Vec<Vec<u8>> = unpacked(&zip).into_iter().map(|m| m.unwrap()).collect();
        assert_eq!(all, [big, b"small".to_vec(), vec![]]);
        assert!(Archive::open(file(b"no archive")).is_err() && Archive::open(file(b"")).is_err());
    }

    /// Damaged files end with an error or with what the checksum says, never with a panic or without an end.
    #[test]
    fn damaged_ones() {
        let content: Vec<u8> = (0..4000u32).map(|i| (i / 7) as u8).collect();
        let good = archive(&[("a.apk", &content, true), ("b.apk", &content[..99], false)]);
        let mut random = 1u64;
        let mut next = |below: usize| {
            random = random.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            (random >> 33) as usize % below
        };
        for _ in 0..20_000 {
            let mut zip = good.clone();
            for _ in 0..=next(4) {
                let at = next(zip.len());
                zip[at] = [0, 0xff, next(256) as u8][next(3)];
            }
            zip.truncate(zip.len() - next(3) * next(40));
            for m in unpacked(&zip).into_iter().flatten() {
                assert!(content.starts_with(&m));
            }
        }
    }
}
