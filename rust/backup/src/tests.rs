//! A file that somebody made: what comes of it is AHL's or nothing. AHL_FUZZ=N: so many random ones (a few thousand without it).

use crate::rules::{own_link, place, Place};
use crate::tar::{Content, Entry, Kind, Reader, Time, Writer, BLOCK};
use crate::unpack::unpack;
use std::io::Cursor;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

const HOME: &[u8] = b"/h/ahl";

struct Random(u64);

impl Random {
    fn next(&mut self, n: usize) -> usize {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (self.0 >> 33) as usize % n.max(1)
    }
    fn of<T: Clone>(&mut self, all: &[T]) -> T {
        all[self.next(all.len())].clone()
    }
}

/// A directory of its own that goes with it; what is in `outside` has to stay as it is.
struct At(PathBuf);

impl At {
    fn new(name: &str) -> At {
        let at = std::env::temp_dir().join(format!("ahl-backup-{name}-{}", std::process::id()));
        std::fs::create_dir_all(at.join("outside")).unwrap();
        std::fs::write(at.join("outside/mine"), "mine").unwrap();
        At(at)
    }
    fn fresh(&self) -> PathBuf {
        let to = self.0.join("to");
        if to.exists() {
            crate::files::remove(&crate::files::top(&self.0).unwrap(), b"to").unwrap();
        }
        std::fs::create_dir(&to).unwrap();
        to
    }
    fn untouched(&self) -> bool {
        let names = |p: &Path| std::fs::read_dir(p).unwrap().count();
        let mine = self.0.join("outside/mine");
        names(&self.0) == 2 && names(&self.0.join("outside")) == 1 && std::fs::read(&mine).unwrap() == b"mine" && mine.metadata().unwrap().nlink() == 1
    }
}

impl Drop for At {
    fn drop(&mut self) {
        let _ = self.fresh();
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn entry(path: &str, kind: Kind) -> Entry {
    Entry { path: path.into(), mode: 0o755, time: Time { seconds: 5, nanos: 7 }, kind }
}
fn link(path: &str, to: &str) -> (Entry, Vec<u8>) {
    (entry(path, Kind::Symlink(to.into())), vec![])
}
fn second(path: &str, first: &str) -> (Entry, Vec<u8>) {
    (entry(path, Kind::Hardlink(first.into())), vec![])
}
fn dir(path: &str) -> (Entry, Vec<u8>) {
    (entry(path, Kind::Directory), vec![])
}
fn file(path: &str, data: &str) -> (Entry, Vec<u8>) {
    (entry(path, Kind::File(Content::whole(data.len() as u64))), data.into())
}

fn archive(entries: &[(Entry, Vec<u8>)]) -> Vec<u8> {
    let mut all = Vec::new();
    let mut w = Writer::new(Some(&mut all));
    for (e, data) in entries {
        w.entry(e).unwrap();
        w.data(data).unwrap();
        w.end_data().unwrap();
    }
    w.finish().unwrap();
    all
}

fn base() -> Vec<(Entry, Vec<u8>)> {
    vec![dir("broker"), dir("broker/misc"), file("broker/misc/key", "secret"), dir("reg"), file("reg/x", "x"), dir("apps"), dir("apps/a.b"), dir("apps/a.b/ce")]
}

fn take(at: &Path, all: &[u8]) -> Result<Vec<String>, String> {
    let parts = ["broker", "reg", "apps", "storage"].map(String::from);
    let has = |p: &&String| all.windows(p.len() + 1).any(|w| w == format!("{p}/").as_bytes());
    let parts: Vec<String> = parts.iter().filter(has).cloned().collect();
    unpack(Cursor::new(all), at, HOME, &parts).map(|l| l.iter().map(|n| String::from_utf8_lossy(n).into_owned()).collect()).map_err(|e| e.text)
}

#[test]
fn entries_there_and_back() {
    let odd = Entry {
        path: [&b"a/\xff\xfe"[..], &[b'n'; 300]].concat(),
        mode: 0o4755,
        time: Time { seconds: -2, nanos: 500_000_000 },
        kind: Kind::Symlink(vec![b't'; 200]),
    };
    let sparse = Content { size: 1 << 40, pieces: vec![(4096, 3), (1 << 39, 512)] };
    let hole = Content { size: 77, pieces: vec![] };
    let mut all = base();
    all.extend([
        (odd, vec![]),
        (entry("s", Kind::File(sparse)), vec![1; 515]),
        (entry("h", Kind::File(hole)), vec![]),
        second("apps/a.b/ce/y", "reg/x"),
        (entry("p", Kind::Fifo), vec![]),
    ]);
    let bytes = archive(&all);
    assert_eq!(bytes.len() % 10240, 0);
    let mut r = Reader::new(Cursor::new(&bytes));
    for (e, data) in &all {
        let got = r.entry().unwrap().unwrap();
        assert_eq!(&got, e);
        let mut d = vec![0; data.len()];
        r.data(&mut d).unwrap();
        assert_eq!(&d, data);
        assert!(r.data(&mut [0]).is_err());
    }
    assert!(r.entry().unwrap().is_none());
    // cut off anywhere it is damaged, before an entry too; it ends with two empty blocks
    let last = bytes.iter().rposition(|c| *c != 0).unwrap() + 1;
    let whole = last.next_multiple_of(BLOCK as usize) + 2 * BLOCK as usize;
    for n in (0..bytes.len()).step_by(256) {
        let mut r = Reader::new(Cursor::new(&bytes[..n]));
        let end = loop {
            match r.entry() {
                Ok(Some(_)) => {}
                end => break end,
            }
        };
        assert_eq!(end.is_err(), n < whole, "{n}");
    }
}

#[test]
fn what_ahl_does_not_write() {
    let at = At::new("rules");
    let outside = at.0.join("outside").to_str().unwrap().to_string();
    let with = |more: &[(Entry, Vec<u8>)]| {
        let to = at.fresh();
        let mut all = base();
        all.extend_from_slice(more);
        let said = take(&to, &archive(&all));
        assert!(at.untouched());
        (to, said)
    };
    // left out
    let (to, left) = with(&[
        link("apps/a.b/de", &outside),
        link("broker/evil", &outside),
        link("broker/app", "/AHL-HOME/storage"),
        second("broker/again", "broker/evil"),
        (entry("reg/pipe", Kind::Fifo), vec![]),
        file("reg/hello/oat/x86_64/base.odex", "code"),
        link("reg/oat/oat", &outside),
    ]);
    assert_eq!(left.unwrap(), ["apps/a.b/de", "broker/evil", "broker/app", "broker/again", "reg/pipe"]);
    assert!(!to.join("apps/a.b/de").is_symlink() && !to.join("reg/hello").exists() && !to.join("broker/app").is_symlink());
    // AHL's own, and an app's
    let (to, left) = with(&[link("broker/app", "/AHL-HOME/reg"), link("apps/a.b/ce/out", &outside), (entry("apps/a.b/ce/pipe", Kind::Fifo), vec![])]);
    assert!(left.unwrap().is_empty());
    assert_eq!(std::fs::read_link(to.join("broker/app")).unwrap(), Path::new("/h/ahl/reg"));
    // nothing is put through a link
    for name in ["apps/a.b/ce/out/x", "apps/a.b/ce/out"] {
        let (_, said) = with(&[link("apps/a.b/ce/out", &outside), file(name, "through")]);
        assert!(said.is_err(), "{name}");
    }
    let (_, said) = with(&[link("apps/a.b/ce/out", &outside), dir("apps/a.b/ce/out")]);
    assert!(said.is_err());
    let (_, left) = with(&[link("apps/a.b/ce/out", &outside), second("apps/a.b/ce/mine", "apps/a.b/ce/out/mine")]);
    assert_eq!(left.unwrap(), ["apps/a.b/ce/mine"]);
    // a second name of AHL's file in an app's directory becomes a file of its own, one in the same app's stays
    let (to, left) = with(&[second("apps/a.b/ce/key", "broker/misc/key"), second("apps/a.b/ce/key2", "apps/a.b/ce/key")]);
    assert_eq!(left.unwrap(), ["apps/a.b/ce/key"]);
    let links = |p: &str| to.join(p).metadata().unwrap().nlink();
    assert_eq!((links("broker/misc/key"), links("apps/a.b/ce/key"), std::fs::read(to.join("apps/a.b/ce/key")).unwrap()), (1, 2, b"secret".to_vec()));
    // no program of another user's rights
    let (mut tool, data) = file("apps/a.b/ce/tool", "x");
    tool.mode = 0o6755;
    let (to, _) = with(&[(tool, data)]);
    assert_eq!(to.join("apps/a.b/ce/tool").metadata().unwrap().permissions().mode() & 0o7777, 0o755);
}

#[test]
fn names_that_lead_elsewhere() {
    let at = At::new("names");
    for bad in ["../outside/x", "/etc/x", "broker/../../outside/x", "broker//x", "broker/./x", "broker/..", "./broker/x", ""] {
        let to = at.fresh();
        let mut all = base();
        all.push(file(bad, "x"));
        assert!(take(&to, &archive(&all)).is_err(), "{bad}");
        assert!(at.untouched());
        all.pop();
        all.push(second("apps/a.b/ce/l", bad));
        assert!(take(&at.fresh(), &archive(&all)).is_err(), "a link to {bad}");
        assert!(at.untouched());
    }
}

/// One header of ALL is changed, its sum made right again, so that the change is read.
fn change(r: &mut Random, all: &mut Vec<u8>) {
    let block = r.next(all.len() / 512) * 512;
    match r.next(12) {
        0 => all.truncate(r.next(all.len())),
        1 => drop(all.drain(block..block + 512)),
        2 => {
            let from = r.next(all.len() / 512) * 512;
            let b = all[from..from + 512].to_vec();
            all.splice(block..block, b);
        }
        _ => {
            let field = r.of(&[(0, 100), (100, 8), (124, 12), (136, 12), (156, 1), (157, 100), (257, 8), (345, 155), (0, 512)]);
            let values: [&[u8]; 14] = [
                b"0",
                b"1",
                b"2",
                b"5",
                b"6",
                b"x",
                b"g",
                b"../../outside/mine\0",
                b"broker/misc/key\0",
                b"77777777777\0",
                b"\x80\0\0\0\0\0\0\xff",
                b"/",
                b"\0\0\0\0",
                b"9999999999",
            ];
            let at = block + field.0 + if r.next(2) == 0 { 0 } else { r.next(field.1) };
            let value = if r.next(3) == 0 { vec![r.next(256) as u8] } else { r.of(&values).to_vec() };
            for (i, c) in value.iter().enumerate().take(block + 512 - at) {
                all[at + i] = *c;
            }
        }
    }
    if let Some(b) = all.get_mut(block..block + 512) {
        b[148..156].fill(b' ');
        let sum: u32 = b.iter().map(|c| u32::from(*c)).sum();
        b[148..156].copy_from_slice(format!("{sum:06o}\0 ").as_bytes());
    }
}

fn many(few: usize) -> usize {
    std::env::var("AHL_FUZZ").ok().and_then(|n| n.parse().ok()).unwrap_or(few)
}

/// Whatever is in the file: nothing outside changes, and what is unpacked has only links and modes of AHL's.
#[test]
fn random_files() {
    let at = At::new("random");
    let mut r = Random(std::env::var("AHL_SEED").ok().and_then(|n| n.parse().ok()).unwrap_or(1));
    let paths = [
        "broker/x",
        "broker/app",
        "broker/misc/key",
        "reg/x",
        "reg/y",
        "apps/a.b/ce",
        "apps/a.b/ce/l",
        "apps/a.b/ce/l/x",
        "apps/a.b/ce/m",
        "apps/c.d",
        "apps/c.d/de/l",
        "storage/0",
        "storage/0/l",
    ];
    let targets = ["../../../../outside", "/AHL-HOME/reg", "/h/ahl/reg", "..", "l", "broker/misc/key"];
    let mut taken = 0;
    for _ in 0..many(1000) {
        let mut all = base();
        for _ in 0..r.next(10) {
            let (p, t) = (r.of(&paths), r.of(&targets));
            let mut e = match r.next(8) {
                0 => dir(p),
                1 | 2 => link(p, t),
                3 | 4 => second(p, r.of(&paths)),
                5 => (entry(p, Kind::File(Content { size: 9000, pieces: vec![(10, 5), (5000, 1)] })), vec![7; 6]),
                6 => (entry(p, Kind::Fifo), vec![]),
                _ => file(p, "data"),
            };
            e.0.mode = r.of(&[0, 0o600, 0o777, 0o4755, 0o7777]);
            all.push(e);
        }
        let mut bytes = archive(&all);
        for _ in 0..r.next(4) {
            if bytes.len() > 1024 {
                change(&mut r, &mut bytes);
            }
        }
        let to = at.fresh();
        taken += usize::from(take(&to, &bytes).is_ok());
        assert!(at.untouched());
        look_at(&to, &to);
    }
    assert!(taken > many(1000) / 20, "{taken}: almost all are refused, which tests little");
}

fn look_at(top: &Path, dir: &Path) {
    let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700));
    for e in std::fs::read_dir(dir).unwrap() {
        let at = e.unwrap().path();
        let (m, path) = (at.symlink_metadata().unwrap(), at.strip_prefix(top).unwrap().as_os_str().as_bytes());
        if m.is_dir() {
            look_at(top, &at);
        } else if m.is_symlink() {
            let to = std::fs::read_link(&at).unwrap();
            assert!(place(path) == Place::App || own_link(path, to.as_os_str().as_bytes(), HOME), "{at:?} {to:?}");
        } else if m.is_file() {
            assert_eq!(m.mode() & 0o6000, 0, "{at:?}");
            assert!(m.nlink() == 1 || path.starts_with(b"apps/"), "{at:?}");
        } else {
            assert!(place(path) == Place::App, "{at:?}");
        }
    }
}

/// Bytes that are no tar at all, and a reader that only counts.
#[test]
fn random_bytes() {
    let mut r = Random(3);
    let good = archive(&base());
    for _ in 0..many(1000) * 30 {
        let mut bytes = if r.next(3) == 0 { (0..r.next(3000)).map(|_| r.next(256) as u8).collect() } else { good.clone() };
        for _ in 0..r.next(6) {
            if bytes.len() > 1024 {
                change(&mut r, &mut bytes);
            }
        }
        let mut from = Reader::new(Cursor::new(&bytes));
        let mut n = 0;
        while let Ok(Some(e)) = from.entry() {
            assert!(!e.path.is_empty() && e.path[0] != b'/' && e.path.split(|c| *c == b'/').all(|n| n != b".."));
            n += 1;
            assert!(n <= bytes.len() / 512);
        }
    }
}
