//! FUSE's messages (linux/fuse.h), as far as this program looks into them. It is the file system to the kernel and the kernel to MediaProvider: most
//! of a message goes through as it is, and what is changed is changed in place.

use rustix::io::Errno;
use std::rc::Rc;

/// The most data of one message; with it a message fits a socket's send buffer (212992 bytes).
pub const DATA_MAX: usize = 128 << 10;
pub const MESSAGE_MAX: usize = DATA_MAX + 8192;
pub const IN_HEADER: usize = 40;
pub const OUT_HEADER: usize = 16;
pub const ENTRY: usize = 128;
pub const ATTR_OUT: usize = 104;
pub const OPEN_OUT: usize = 16;
const ATTR: usize = 88;
const DIRENT_NAME: usize = ENTRY + 24;

const S_IFMT: u32 = 0o170000;
const S_IFREG: u32 = 0o100000;
const S_IFDIR: u32 = 0o040000;
const S_IFLNK: u32 = 0o120000;

pub type Name = Rc<[u8]>;

// --- numbers in a message: 0 where it is too short, so ask for its length first
pub fn get<const N: usize>(b: &[u8], at: usize) -> [u8; N] {
    b.get(at..at + N).and_then(|x| x.try_into().ok()).unwrap_or([0; N])
}
pub fn get32(b: &[u8], at: usize) -> u32 {
    u32::from_ne_bytes(get(b, at))
}
pub fn get64(b: &[u8], at: usize) -> u64 {
    u64::from_ne_bytes(get(b, at))
}
pub fn put<const N: usize>(b: &mut [u8], at: usize, value: [u8; N]) {
    if let Some(x) = b.get_mut(at..at + N) {
        x.copy_from_slice(&value);
    }
}
pub fn put32(b: &mut [u8], at: usize, value: u32) {
    put(b, at, value.to_ne_bytes());
}
pub fn put64(b: &mut [u8], at: usize, value: u64) {
    put(b, at, value.to_ne_bytes());
}

macro_rules! operations { ($($name:ident = $number:literal),* $(,)?) => {
    #[derive(Clone, Copy, PartialEq, Eq, Debug)]
    pub enum Op { $($name = $number),* }
    impl Op {
        fn of(number: u32) -> Option<Op> { match number { $($number => Some(Op::$name),)* _ => None } }
    }
} }
operations! {
    Lookup = 1, Forget = 2, GetAttr = 3, SetAttr = 4, MkNod = 8, MkDir = 9, Unlink = 10, RmDir = 11, Rename = 12, Open = 14, Read = 15, Write = 16, StatFs = 17,
    Release = 18, FSync = 20, Flush = 25, Init = 26, OpenDir = 27, ReleaseDir = 29, Access = 34, Create = 35, Interrupt = 36, Destroy = 38, Ioctl = 39,
    BatchForget = 42, FAllocate = 43, ReadDirPlus = 44, Rename2 = 45, LSeek = 46,
}

/// Work on an open file's data, for which its lower file's descriptor is enough.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Data {
    Read {
        offset: u64,
        size: usize,
    },
    /// the bytes are those of the message from WRITTEN on
    Write {
        offset: u64,
        size: usize,
    },
    Sync {
        data_only: bool,
    },
    Allocate {
        mode: u32,
        offset: u64,
        length: u64,
    },
    Seek {
        offset: u64,
        whence: u32,
    },
}
pub const WRITTEN: usize = IN_HEADER + 40;

/// What a request is about, besides its header.
#[derive(PartialEq, Eq, Debug)]
pub enum Body {
    /// nothing this program looks at
    Plain,
    Init(Init),
    /// numbers, and how often the kernel gives each back
    Forget(Vec<(u64, u64)>),
    Interrupt(u64),
    Ioctl {
        handle: u64,
        command: u32,
        room: u32,
    },
    /// an open file by its number, which is at AT in the message
    File {
        at: usize,
        handle: u64,
        data: Option<Data>,
        cut: Option<u64>,
    },
    /// an entry of the directory
    Entry(Name),
    /// ... and its new place; the new directory's number is at IN_HEADER
    Move {
        name: Name,
        to: u64,
        new: Name,
    },
}

#[derive(Debug)]
pub struct Request {
    pub op: Op,
    pub unique: u64,
    pub node: u64,
    /// the calling thread; 0: none that has a number here
    pub thread: u32,
    pub body: Body,
    /// it changes what is in the file
    pub changes: bool,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Init {
    pub minor: u32,
    pub readahead: u32,
    pub flags: u32,
    pub flags2: u32,
}

/// Names of COUNT entries, each with its NUL.
fn names<const COUNT: usize>(b: &[u8], at: usize) -> Result<[Name; COUNT], Errno> {
    let mut each = b.get(at..).ok_or(Errno::IO)?.split(|c| *c == 0);
    let mut r = [const { None }; COUNT];
    for x in &mut r {
        let n = each.next().filter(|n| !n.is_empty() && !n.contains(&b'/')).ok_or(Errno::IO)?;
        if n.len() > 255 {
            return Err(Errno::NAMETOOLONG);
        }
        *x = Some(n.into());
    }
    // (a name whose NUL is missing is the last of the pieces)
    each.next().ok_or(Errno::IO)?;
    Ok(r.map(|x| x.unwrap_or_else(|| Rc::from(&b""[..]))))
}

impl Request {
    /// A message of the kernel's. An error is the answer to it (its number: get64(b, 8)).
    pub fn read(b: &[u8]) -> Result<Request, Errno> {
        let op = Op::of(get32(b, 4)).ok_or(Errno::NOSYS)?;
        let i = IN_HEADER;
        let least = match op {
            Op::GetAttr | Op::FSync | Op::Open | Op::OpenDir | Op::Create | Op::MkNod | Op::Init => {
                16 - if matches!(op, Op::Open | Op::OpenDir) { 8 } else { 0 }
            }
            Op::SetAttr => 88,
            Op::Read | Op::Write | Op::ReadDirPlus => 40,
            Op::FAllocate | Op::Ioctl => 32,
            Op::Release | Op::ReleaseDir | Op::Flush | Op::LSeek => 24,
            Op::Forget | Op::Interrupt | Op::BatchForget => 8,
            _ => 0,
        };
        if b.len() < i + least {
            return Err(Errno::IO);
        }
        let file = |at: usize| Body::File { at, handle: get64(b, at), data: None, cut: None };
        let with = |data: Data| Body::File { at: i, handle: get64(b, i), data: Some(data), cut: None };
        let entry = |at: usize| names::<1>(b, at).map(|[n]| Body::Entry(n));
        let moved = |at: usize| names::<2>(b, at).map(|[name, new]| Body::Move { name, to: get64(b, i), new });
        let mut changes = matches!(op, Op::SetAttr | Op::Write | Op::FAllocate);
        let body = match op {
            Op::Init => {
                let extended = b.len() >= i + 64 && get32(b, i + 12) & INIT_EXT != 0;
                Body::Init(Init {
                    minor: get32(b, i + 4),
                    readahead: get32(b, i + 8),
                    flags: get32(b, i + 12),
                    flags2: if extended { get32(b, i + 16) } else { 0 },
                })
            }
            Op::Forget => Body::Forget(vec![(get64(b, 16), get64(b, i))]),
            Op::BatchForget => {
                let ones = b[i + 8..].chunks_exact(16).take(get32(b, i) as usize);
                Body::Forget(ones.map(|o| (get64(o, 0), get64(o, 8))).collect())
            }
            Op::Interrupt => Body::Interrupt(get64(b, i)),
            Op::Ioctl => Body::Ioctl { handle: get64(b, i), command: get32(b, i + 12), room: get32(b, i + 28) },
            Op::GetAttr if get32(b, i) & 1 != 0 => file(i + 8),
            Op::SetAttr if get32(b, i) & (1 << 6) != 0 => {
                Body::File { at: i + 8, handle: get64(b, i + 8), data: None, cut: (get32(b, i) & (1 << 3) != 0).then(|| get64(b, i + 16)) }
            }
            Op::Read => with(Data::Read { offset: get64(b, i + 8), size: (get32(b, i + 16) as usize).min(DATA_MAX) }),
            Op::Write => {
                let size = get32(b, i + 16) as usize;
                if b.len() < WRITTEN + size {
                    return Err(Errno::IO);
                }
                with(Data::Write { offset: get64(b, i + 8), size })
            }
            Op::FSync => with(Data::Sync { data_only: get32(b, i + 8) & 1 != 0 }),
            Op::FAllocate => with(Data::Allocate { mode: get32(b, i + 24), offset: get64(b, i + 8), length: get64(b, i + 16) }),
            Op::LSeek => with(Data::Seek { offset: get64(b, i + 8), whence: get32(b, i + 16) }),
            Op::Flush | Op::Release | Op::ReleaseDir | Op::ReadDirPlus => file(i),
            Op::Lookup | Op::Unlink | Op::RmDir => entry(i)?,
            Op::MkDir => entry(i + 8)?,
            Op::Create => entry(i + 16)?,
            Op::MkNod if get32(b, i) & S_IFMT != S_IFREG => return Err(Errno::PERM),
            Op::MkNod => entry(i + 16)?,
            Op::Rename => moved(i + 8)?,
            Op::Rename2 => moved(i + 16)?,
            Op::Open => {
                changes = get32(b, i) & 0o1000 != 0; // O_TRUNC
                Body::Plain
            }
            Op::GetAttr | Op::SetAttr | Op::OpenDir | Op::StatFs | Op::Access | Op::Destroy => Body::Plain,
        };
        Ok(Request { op, unique: get64(b, 8), node: get64(b, 16), thread: get32(b, 32), body, changes })
    }
}

/// Who a request goes on for.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Caller {
    pub uid: u32,
    /// its thread's number in its own pid namespace, by which MediaProvider knows its own threads; 0: nobody's
    pub thread: u32,
}

/// The request in B for MediaProvider: its numbers for UNIQUE and the node.
pub fn address(b: &mut [u8], unique: u64, node: u64, caller: Caller) {
    put64(b, 8, unique);
    put64(b, 16, node);
    put32(b, 24, caller.uid);
    put32(b, 28, caller.uid);
    put32(b, 32, caller.thread);
}

/// A request of this program's own to MediaProvider.
pub fn request(op: Op, unique: u64, node: u64, body: &[u8]) -> Vec<u8> {
    let mut b = vec![0; IN_HEADER];
    put32(&mut b, 0, (IN_HEADER + body.len()) as u32);
    put32(&mut b, 4, op as u32);
    put64(&mut b, 8, unique);
    put64(&mut b, 16, node);
    b.extend_from_slice(body);
    b
}

/// The header of an answer to the kernel.
pub fn out_header(unique: u64, error: i32, body: usize) -> [u8; OUT_HEADER] {
    let mut h = [0; OUT_HEADER];
    put32(&mut h, 0, (OUT_HEADER + body) as u32);
    put(&mut h, 4, error.to_ne_bytes());
    put64(&mut h, 8, unique);
    h
}

// --- INIT
const ASYNC_READ: u32 = 1;
const ATOMIC_O_TRUNC: u32 = 1 << 3;
const BIG_WRITES: u32 = 1 << 5;
const AUTO_INVAL_DATA: u32 = 1 << 12;
const DO_READDIRPLUS: u32 = 1 << 13;
const ASYNC_DIO: u32 = 1 << 15;
const PARALLEL_DIROPS: u32 = 1 << 18;
const MAX_PAGES: u32 = 1 << 22;
const INIT_EXT: u32 = 1 << 30;
const REQUEST_TIMEOUT: u32 = 1 << 10; // (flags2)
const ANDROID_PASSTHROUGH: u32 = 1 << 31;

/// The answer to the kernel's INIT; TIMEOUT: the kernel's own limit for a call in seconds, where it has one.
pub fn init_out(i: &Init, timeout: u16) -> [u8; 64] {
    let ours = ASYNC_READ | ATOMIC_O_TRUNC | BIG_WRITES | AUTO_INVAL_DATA | DO_READDIRPLUS | ASYNC_DIO | PARALLEL_DIROPS | MAX_PAGES | INIT_EXT;
    let flags2 = i.flags2 & REQUEST_TIMEOUT;
    let mut b = [0; 64];
    put32(&mut b, 0, 7);
    put32(&mut b, 4, i.minor.min(45));
    put32(&mut b, 8, i.readahead);
    put32(&mut b, 12, i.flags & ours);
    put(&mut b, 16, 64u16.to_ne_bytes()); // max_background
    put(&mut b, 18, 48u16.to_ne_bytes()); // congestion_threshold
    put32(&mut b, 20, DATA_MAX as u32);
    put32(&mut b, 24, 1); // time_gran
    put(&mut b, 28, ((DATA_MAX / 4096) as u16).to_ne_bytes());
    put32(&mut b, 32, flags2);
    put(&mut b, 40, if flags2 != 0 { timeout } else { 0 }.to_ne_bytes());
    b
}

/// The INIT for MediaProvider's session, as an Android kernel's.
pub fn session_init(unique: u64) -> Vec<u8> {
    let mut b = [0; 64];
    put32(&mut b, 0, 7);
    put32(&mut b, 4, 39);
    put32(&mut b, 12, ASYNC_READ | ATOMIC_O_TRUNC | DO_READDIRPLUS | PARALLEL_DIROPS | INIT_EXT);
    put32(&mut b, 16, ANDROID_PASSTHROUGH);
    request(Op::Init, unique, 0, &b)
}

/// Whether MediaProvider's answer to it opens the session.
pub fn session_opened(body: &[u8]) -> bool {
    body.len() >= 24 && get32(body, 0) == 7
}

// --- attributes
/// Whom every file belongs to at the mounts.
#[derive(Clone, Copy)]
pub struct Me {
    pub uid: u32,
    pub gid: u32,
}

/// The attributes in B (struct fuse_attr).
struct Attr<'a>(&'a mut [u8]);

impl Attr<'_> {
    fn inode(&self) -> u64 {
        get64(self.0, 0)
    }
    fn mode(&self) -> u32 {
        get32(self.0, 60)
    }
    fn own(&mut self, me: Me) {
        put32(self.0, 68, me.uid);
        put32(self.0, 72, me.gid);
    }
    /// Another time of change by a nanosecond (Node::nudged).
    fn nudge(&mut self) {
        let t = get32(self.0, 52);
        put32(self.0, 52, t ^ 1);
    }
}

/// How long the kernel may keep an answer: a program of the desktop changes files without a word to its cache. (0: what MediaProvider answers each
/// app differently.)
pub const VALID_S: u64 = 1;

fn valid(b: &mut [u8], seconds: usize, nanoseconds: usize) {
    if get64(b, seconds) >= VALID_S {
        put64(b, seconds, VALID_S);
        put32(b, nanoseconds, 0);
    }
}

/// An entry (struct fuse_entry_out) of MediaProvider's.
pub struct Entry<'a>(&'a mut [u8]);

impl<'a> Entry<'a> {
    /// The one at the start of B and what is behind it.
    pub fn first(b: &'a mut [u8]) -> Option<(Entry<'a>, &'a mut [u8])> {
        b.split_at_mut_checked(ENTRY).map(|(e, rest)| (Entry(e), rest))
    }
    pub fn node(&self) -> u64 {
        get64(self.0, 0)
    }
    pub fn inode(&mut self) -> u64 {
        Attr(&mut self.0[40..]).inode()
    }
    /// A file, a directory or a link: nothing else is at a storage volume.
    pub fn is_usual(&mut self) -> bool {
        matches!(Attr(&mut self.0[40..]).mode() & S_IFMT, S_IFREG | S_IFDIR | S_IFLNK)
    }
    /// For the kernel: the number NODE here.
    pub fn translate(&mut self, node: u64, nudged: bool, me: Me) {
        put64(self.0, 0, node);
        put64(self.0, 8, 0);
        valid(self.0, 16, 32);
        valid(self.0, 24, 36);
        let mut a = Attr(&mut self.0[40..]);
        a.own(me);
        if nudged {
            a.nudge();
        }
    }
    /// No entry: the kernel takes the name alone.
    pub fn clear(&mut self) {
        self.0.fill(0);
    }
}

/// MediaProvider's attributes (struct fuse_attr_out) for the kernel; the inode of the file they are of.
pub fn translate_attributes(b: &mut [u8], nudged: bool, me: Me) -> Option<u64> {
    let b = b.get_mut(..ATTR_OUT)?;
    valid(b, 0, 8);
    let mut a = Attr(&mut b[16..]);
    a.own(me);
    if nudged {
        a.nudge();
    }
    Some(a.inode())
}

/// The attributes of a directory that is this program's, whatever is below.
fn directory(node: u64, me: Me) -> [u8; ATTR] {
    let mut b = [0; ATTR];
    put64(&mut b, 0, node);
    put32(&mut b, 60, S_IFDIR | 0o771);
    put32(&mut b, 64, 2);
    put32(&mut b, 80, 4096);
    Attr(&mut b).own(me);
    b
}

pub fn directory_attributes(node: u64, valid_s: u64, me: Me) -> [u8; ATTR_OUT] {
    let mut b = [0; ATTR_OUT];
    put64(&mut b, 0, valid_s);
    b[16..].copy_from_slice(&directory(node, me));
    b
}

pub fn directory_entry(node: u64, valid_s: u64, me: Me) -> [u8; ENTRY] {
    let mut b = [0; ENTRY];
    put64(&mut b, 0, node);
    put64(&mut b, 16, VALID_S);
    put64(&mut b, 24, valid_s);
    b[40..].copy_from_slice(&directory(node, me));
    b
}

/// The attributes of the lower file itself.
pub fn file_attributes(s: &rustix::fs::Stat, me: Me) -> [u8; ATTR_OUT] {
    let mut b = [0; ATTR_OUT];
    put64(&mut b, 0, VALID_S);
    let a = &mut b[16..];
    for (i, n) in [s.st_ino, s.st_size as u64, s.st_blocks as u64, s.st_atime as u64, s.st_mtime as u64, s.st_ctime as u64].into_iter().enumerate() {
        put64(a, 8 * i, n);
    }
    for (i, n) in [s.st_atime_nsec as u32, s.st_mtime_nsec as u32, s.st_ctime_nsec as u32, S_IFREG | 0o660, 1].into_iter().enumerate() {
        put32(a, 48 + 4 * i, n);
    }
    put32(a, 80, s.st_blksize as u32);
    Attr(a).own(me);
    b
}

// --- an open file (struct fuse_open_out)
const DIRECT_IO: u32 = 1;
const KEEP_CACHE: u32 = 1 << 1;
const PASSTHROUGH: u32 = 1 << 7;

pub fn opened_handle(b: &[u8]) -> Option<u64> {
    (b.len() >= OPEN_OUT).then(|| get64(b, 0))
}

/// For the kernel: the number HANDLE here; UNCACHED: past its page cache.
pub fn translate_opened(b: &mut [u8], handle: u64, uncached: bool) {
    let flags = get32(b, 8) & !(PASSTHROUGH | KEEP_CACHE);
    put64(b, 0, handle);
    put32(b, 8, if uncached { flags | DIRECT_IO } else { flags });
    put32(b, 12, 0);
}

// --- a directory's entries (struct fuse_direntplus)
/// The length of the entry at the start of B with its name's; none: there is no whole one.
fn listed(b: &[u8]) -> Option<(usize, usize)> {
    let name = get32(b, ENTRY + 16) as usize;
    let len = (DIRENT_NAME + name + 7) & !7;
    (b.len() >= DIRENT_NAME && name <= 255 && b.len() >= len).then_some((len, name))
}

/// Each entry with its name for LOOK, which says whether it stays; the length of those that do, which are moved together.
pub fn each_listed(b: &mut [u8], mut look: impl FnMut(&[u8], &mut Entry) -> bool) -> usize {
    let (mut from, mut to) = (0, 0);
    while let Some((len, name)) = listed(&b[from..]) {
        let (entry, rest) = b[from..from + len].split_at_mut(ENTRY);
        let stays = look(&rest[24..24 + name], &mut Entry(entry));
        if stays {
            b.copy_within(from..from + len, to);
            to += len;
        }
        from += len;
    }
    to
}

// --- word without a question
/// To the kernel: what it knows of the node's attributes is no longer so. Its pages stay: dropping them would wait for a read that waits for us.
pub fn attributes_changed(node: u64) -> [u8; OUT_HEADER + 24] {
    let mut b = [0; OUT_HEADER + 24];
    b[..OUT_HEADER].copy_from_slice(&out_header(0, 2, 24));
    put64(&mut b, OUT_HEADER, node);
    put64(&mut b, OUT_HEADER + 8, -1i64 as u64);
    b
}

/// What MediaProvider tells.
#[derive(PartialEq, Eq, Debug)]
pub enum Notice {
    Changed(u64),
    Gone { directory: u64, name: Name },
}

pub fn notice(code: i32, b: &[u8]) -> Option<Notice> {
    let name = |at: usize| names::<1>(b, at).ok().map(|[name]| Notice::Gone { directory: get64(b, 0), name });
    match code {
        2 if b.len() >= 8 => Some(Notice::Changed(get64(b, 0))),
        3 => name(16),
        6 => name(24),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn message(op: u32, body: &[u8]) -> Vec<u8> {
        let mut b = request(Op::Lookup, 77, 5, body);
        put32(&mut b, 4, op);
        put32(&mut b, 32, 1234);
        b
    }
    fn body(op: u32, b: &[u8]) -> Result<Body, Errno> {
        Request::read(&message(op, b)).map(|r| r.body)
    }

    #[test]
    fn requests() {
        let r = Request::read(&message(1, b"a.txt\0")).unwrap();
        assert_eq!((r.op, r.unique, r.node, r.thread, r.changes), (Op::Lookup, 77, 5, 1234, false));
        assert_eq!(r.body, Body::Entry(b"a.txt"[..].into()));
        let mut rename = [0; 16].to_vec();
        put64(&mut rename, 0, 9);
        rename.extend_from_slice(b"x\0yy\0");
        assert_eq!(body(45, &rename), Ok(Body::Move { name: b"x"[..].into(), to: 9, new: b"yy"[..].into() }));
        let mut write = [0; 40].to_vec();
        put64(&mut write, 0, 3);
        put64(&mut write, 8, 100);
        put32(&mut write, 16, 4);
        write.extend_from_slice(b"data");
        assert_eq!(body(16, &write), Ok(Body::File { at: 40, handle: 3, data: Some(Data::Write { offset: 100, size: 4 }), cut: None }));
        let mut cut = [0; 88];
        put32(&mut cut, 0, (1 << 6) | (1 << 3));
        put64(&mut cut, 8, 3);
        put64(&mut cut, 16, 7);
        assert_eq!(body(4, &cut), Ok(Body::File { at: 48, handle: 3, data: None, cut: Some(7) }));
        assert!(Request::read(&message(14, &[0, 2, 0, 0, 0, 0, 0, 0])).unwrap().changes);
    }

    #[test]
    fn requests_that_are_none() {
        assert_eq!(body(5, b""), Err(Errno::NOSYS)); // READLINK
        assert_eq!(body(4711, b""), Err(Errno::NOSYS));
        assert_eq!(body(8, &[0; 20]), Err(Errno::PERM)); // MKNOD of a device
        for bad in [&b""[..], b"\0", b"no end", b"a/b\0"] {
            assert_eq!(body(1, bad), Err(Errno::IO), "{bad:?}");
        }
        assert_eq!(body(1, &[&[b'x'; 256][..], b"\0"].concat()), Err(Errno::NAMETOOLONG));
        assert_eq!(body(12, b"\x01\0\0\0\0\0\0\0one\0"), Err(Errno::IO));
        let mut write = [0; 44];
        put32(&mut write, 16, 5);
        assert_eq!(body(16, &write), Err(Errno::IO));
        // however short: an error, no panic
        for op in 0..50 {
            for n in 0..100 {
                let _ = body(op, &vec![0xff; n]);
                let _ = Request::read(&message(op, &[1; 100])[..n]);
            }
        }
    }

    #[test]
    fn a_count_that_is_too_high() {
        let mut b = [0; 8 + 32];
        put32(&mut b, 0, u32::MAX);
        put64(&mut b, 8, 21);
        put64(&mut b, 16, 2);
        assert_eq!(body(42, &b), Ok(Body::Forget(vec![(21, 2), (0, 0)])));
    }

    fn listing(names: &[&str]) -> Vec<u8> {
        let mut b = vec![];
        for (i, n) in names.iter().enumerate() {
            let at = b.len();
            b.resize(at + ((DIRENT_NAME + n.len() + 7) & !7), 0);
            put64(&mut b[at..], 0, 100 + i as u64);
            put32(&mut b[at..], ENTRY + 16, n.len() as u32);
            b[at + DIRENT_NAME..][..n.len()].copy_from_slice(n.as_bytes());
        }
        b
    }

    #[test]
    fn a_listing() {
        let mut b = listing(&["one", ".uid-10102", "a longer name"]);
        let mut seen = vec![];
        let n = each_listed(&mut b, |name, e| {
            seen.push((name.to_vec(), e.node()));
            !name.starts_with(b".")
        });
        assert_eq!(seen, [(b"one".to_vec(), 100), (b".uid-10102".to_vec(), 101), (b"a longer name".to_vec(), 102)]);
        let mut left = vec![];
        each_listed(&mut b[..n], |name, e| {
            left.push((name.to_vec(), e.node()));
            true
        });
        assert_eq!(left, [(b"one".to_vec(), 100), (b"a longer name".to_vec(), 102)]);
        // cut, or with a name longer than there is
        let mut b = listing(&["one", "two"]);
        let whole = b.len();
        assert_eq!(each_listed(&mut b[..whole - 1], |_, _| true), whole / 2);
        put32(&mut b, ENTRY + 16, u32::MAX);
        assert_eq!(each_listed(&mut b, |_, _| true), 0);
    }

    #[test]
    fn answers() {
        let me = Me { uid: 1000, gid: 1001 };
        let mut b = directory_entry(9, 7, me).to_vec();
        assert!(Entry::first(&mut b[..ENTRY - 1]).is_none());
        put64(&mut b, 16, u64::MAX);
        let (mut e, _) = Entry::first(&mut b).unwrap();
        assert!(e.is_usual() && e.node() == 9 && e.inode() == 9);
        e.translate(33, true, me);
        assert_eq!((get64(&b, 0), get64(&b, 16), get64(&b, 24), get32(&b, 40 + 52), get32(&b, 40 + 68)), (33, 1, 1, 1, 1000));
        assert!(translate_attributes(&mut [0; ATTR_OUT - 1], false, me).is_none() && opened_handle(&[0; 15]).is_none());
        let mut o = [0; OPEN_OUT];
        put32(&mut o, 8, PASSTHROUGH | KEEP_CACHE);
        put32(&mut o, 12, 12);
        translate_opened(&mut o, 4, true);
        assert_eq!((get64(&o, 0), get32(&o, 8), get32(&o, 12)), (4, DIRECT_IO, 0));
    }

    #[test]
    fn notices() {
        let gone = [&5u64.to_ne_bytes()[..], &[0; 8], b"g1\0"].concat();
        assert_eq!(notice(3, &gone), Some(Notice::Gone { directory: 5, name: b"g1"[..].into() }));
        assert!(notice(3, &gone[..18]).is_none() && notice(3, &gone[..16]).is_none() && notice(2, b"1234567").is_none() && notice(-7, &gone).is_none());
    }
}
